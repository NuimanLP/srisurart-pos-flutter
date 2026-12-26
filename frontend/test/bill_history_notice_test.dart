// BillHistoryNotice: the reports and the returns search say that figures may be
// incomplete until the shop's bills are all here, then show the right ones.

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:intl/date_symbol_data_local.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/sync/bill_history_sync.dart';
import 'package:srisurart_pos/data/sync/sync_facade.dart';
import 'package:srisurart_pos/domain/models/auth_models.dart';
import 'package:srisurart_pos/presentation/blocs/auth_cubit.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/screens/reports_screen.dart';
import 'package:srisurart_pos/presentation/screens/returns_screen.dart';
import 'package:srisurart_pos/presentation/widgets/bill_history_notice.dart';
import 'package:srisurart_pos/presentation/widgets/closing_report.dart';
import 'package:srisurart_pos/presentation/widgets/device_role_banner.dart';
import 'package:srisurart_pos/presentation/widgets/sales_tax_report_section.dart';

import 'support/fake_history_server.dart';
import 'support/fake_sync_facade.dart';

class _BackOffice extends Cubit<AuthState> implements AuthCubit {
  _BackOffice() : super(
        const Authenticated(
          user: AuthUser(id: 'u', username: 'owner', role: 'owner'),
        ),
      );
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  late AppDatabase db;
  late FakeHistoryServer server;
  late BillHistorySync history;
  late bool answers;

  setUpAll(() => initializeDateFormatting('th'));
  setUp(() {
    db = AppDatabase(NativeDatabase.memory(), seedDemoData: false);
    server = FakeHistoryServer()..sell('one', DateTime.now(), price: 1234);
    answers = false;
    server.intercept = (_) async {
      while (!answers) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      return null;
    };
    history = BillHistorySync(db, server.api, pace: Duration.zero);
  });
  tearDown(() => db.close());

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> show(
    WidgetTester tester,
    Widget child, {
    bool api = true,
    SyncStatus status = SyncStatus.online,
  }) async {
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiRepositoryProvider(
        providers: [
          ...repositoryProviders(
            db,
            useApiRepositories: false,
            syncFacade: FakeSyncFacade(initialStatus: status),
          ),
          if (api) RepositoryProvider<BillHistorySync?>.value(value: history),
        ],
        child: BlocProvider<AuthCubit>(
          create: (_) => _BackOffice(),
          child: MaterialApp(home: Scaffold(body: child)),
        ),
      ),
    );
    await settle(tester);
  }

  for (final (name, screen, right) in [
    ('sales report', const ReportsScreen(), '฿1,234'),
    ('returns search', const ReturnsScreen(), 'RC-one'),
    ('closing report', const ClosingReport(), '฿1,234'),
  ]) {
    testWidgets('$name: warns, then shows the bills', (tester) async {
      await show(tester, screen);
      expect(find.text(billHistoryIncomplete), findsOneWidget);
      expect(find.text(right), findsNothing);

      answers = true;
      await settle(tester);
      expect(find.text(billHistoryIncomplete), findsNothing);
      expect(find.text(right), findsWidgets);
    });
  }

  testWidgets('VAT report: screen and file both say so', (tester) async {
    var rows = const <List<Object?>>[];
    final now = DateTime.now();
    server.sales.clear();
    server.sell('m', DateTime(now.year, now.month - 1, 15, 12), price: 1070);
    await show(
      tester,
      SingleChildScrollView(
        child: SalesTaxReportSection(onDownloadCsv: (r, _) async => rows = r),
      ),
    );
    bool fileSaysSo() => rows.any((r) => r.contains(billHistoryIncomplete));
    expect(find.text(billHistoryIncomplete), findsOneWidget);
    await tester.tap(find.text('ดาวน์โหลด CSV'));
    expect(rows, isNotEmpty);
    expect(fileSaysSo(), isTrue);

    answers = true;
    await settle(tester);
    expect(find.text(billHistoryIncomplete), findsNothing);
    expect(find.text('฿70.00'), findsWidgets);
    await tester.tap(find.text('ดาวน์โหลด CSV'));
    expect(fileSaysSo(), isFalse);
  });

  testWidgets('a failed pull keeps the warning', (tester) async {
    server.intercept = (_) async => throw http.ClientException('offline');
    await show(tester, const ReportsScreen());
    expect(find.text(billHistoryIncomplete), findsOneWidget);
  });

  testWidgets('the Drift build says nothing and asks nothing', (tester) async {
    await show(tester, const ReportsScreen(), api: false);
    expect(find.text(billHistoryIncomplete), findsNothing);
    expect(server.requests, isEmpty);
  });

  testWidgets('new bills leave a typed search and an open bill as they are', (
    tester,
  ) async {
    answers = true;
    await show(tester, const ReturnsScreen());
    final search = find.byType(TextField).first;
    await tester.enterText(search, 'one');
    await settle(tester);
    await tester.tap(find.text('RC-one'));
    await settle(tester);
    // The bill's line, with its quantity to give back.
    expect(find.textContaining('Pad'), findsWidgets);
    final line = find.textContaining('Pad').evaluate().first;

    server.sell('two one', DateTime.now());
    server.intercept = (req) async => req.url.path.endsWith('returns')
        ? http.Response('down', 502)
        : null;
    await history.run(); // now the notice is up, and its next run brings the bill
    server.intercept = null;
    await history.run();
    await settle(tester);
    expect(find.text('RC-two one'), findsOneWidget);
    expect(tester.widget<TextField>(search).controller!.text, 'one');
    expect(find.textContaining('Pad').evaluate().first, same(line));
  });

  testWidgets('a back-office device does not queue an offline void', (
    tester,
  ) async {
    server.sales.clear();
    server.sell('off', DateTime.now(), soldOffline: true);
    answers = true;
    await show(tester, const ReturnsScreen(), status: SyncStatus.degraded);
    await tester.tap(find.text('RC-off'));
    await settle(tester);
    await tester.tap(find.text('ยกเลิกบิลออฟไลน์'));
    await settle(tester);
    expect(find.text(notPosDeviceMessage), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    await tester.pump(const Duration(seconds: 10));
  });
}
