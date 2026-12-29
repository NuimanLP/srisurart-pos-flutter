// BillHistoryNotice: the reports and the returns search say that figures may be
// incomplete until the shop's bills are all here, then show the right ones.

import 'dart:async';

import 'package:drift/drift.dart' show Value;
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
import 'package:srisurart_pos/presentation/screens/customers_screen.dart';
import 'package:srisurart_pos/presentation/screens/mechanics_screen.dart';
import 'package:srisurart_pos/presentation/screens/products_screen.dart';
import 'package:srisurart_pos/presentation/screens/reports_screen.dart';
import 'package:srisurart_pos/presentation/screens/returns_screen.dart';
import 'package:srisurart_pos/presentation/widgets/list_page.dart';
import 'package:srisurart_pos/presentation/widgets/bill_history_notice.dart';
import 'package:srisurart_pos/presentation/widgets/closing_report.dart';
import 'package:srisurart_pos/presentation/widgets/device_role_banner.dart';
import 'package:srisurart_pos/presentation/widgets/sales_tax_report_section.dart';

import 'support/fake_history_server.dart';
import 'support/fake_sync_facade.dart';
import 'support/stock_tasks.dart';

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
    history = BillHistorySync(
      db,
      server.api,
      pace: Duration.zero,
      goodFor: Duration.zero, // every run goes out
    );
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
    Size size = const Size(1600, 1200),
  }) async {
    tester.view.physicalSize = size;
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
    expect(find.textContaining('ผ้าเบรก'), findsWidgets);
    final line = find
        .descendant(of: find.byType(SidePane), matching: find.text('ผ้าเบรก'))
        .evaluate()
        .single;

    server.sell('two one', DateTime.now());
    server.intercept = (req) async => req.url.path.endsWith('returns')
        ? http.Response('down', 502)
        : null;
    unawaited(history.run()); // now the notice is up, and its next run brings the bill
    await settle(tester);
    expect(find.text(billHistoryIncomplete), findsOneWidget);
    server.intercept = null;
    unawaited(history.run());
    await settle(tester);
    expect(find.text('RC-two one'), findsOneWidget);
    expect(tester.widget<TextField>(search).controller!.text, 'one');
    expect(line.mounted, isTrue); // the open bill was not built anew
    expect(find.text('ผ้าเบรก').evaluate(), contains(same(line)));
  });

  testWidgets('another period, or coming back to the app, brings new bills', (
    tester,
  ) async {
    answers = true;
    await show(tester, const ReportsScreen());
    expect(find.text('฿1,234'), findsWidgets);

    server.sell('while open', DateTime.now(), price: 1000);
    await tester.tap(find.text('เดือนนี้'));
    await settle(tester);
    expect(find.text('฿2,234'), findsWidgets);

    server.sell('while asleep', DateTime.now(), price: 1000);
    for (final s in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await settle(tester);
    expect(find.text('฿3,234'), findsWidgets);
  });

  testWidgets('VAT report: another month brings new bills', (tester) async {
    answers = true;
    await show(
      tester,
      SingleChildScrollView(
        child: SalesTaxReportSection(onDownloadCsv: (_, _) async {}),
      ),
    );
    server.sell('while open', DateTime.now(), price: 1070);
    await tester.tap(find.byTooltip('เดือนถัดไป'));
    await settle(tester);
    expect(find.textContaining('2 บิล'), findsWidgets);
  });

  testWidgets('a failed run is tried again while the notice is on screen', (
    tester,
  ) async {
    server.intercept = (_) async => http.Response('', 429);
    await show(tester, const ReportsScreen());
    final asked = server.requests.length;
    await tester.pump(BillHistoryNotice.retryAfter);
    await settle(tester);
    expect(server.requests.length, greaterThan(asked)); // and it fails again

    server.intercept = null;
    await tester.pump(BillHistoryNotice.retryAfter);
    await settle(tester);
    expect(find.text(billHistoryIncomplete), findsNothing);
    expect(find.text('฿1,234'), findsWidgets);

    // Up to date: nothing more is asked.
    server.requests.clear();
    await tester.pump(BillHistoryNotice.retryAfter * 3);
    expect(server.requests, isEmpty);
  });

  testWidgets('no notice on screen: no more tries', (tester) async {
    server.intercept = (_) async => http.Response('', 429);
    await show(tester, const ReportsScreen());
    await show(tester, const SizedBox());
    server.requests.clear();
    await tester.pump(BillHistoryNotice.retryAfter * 3);
    expect(server.requests, isEmpty);
  });

  // Rows that this screen's bills belong to.
  Future<void> seedPeople() async {
    await db.batch((b) {
      b.insertAll(db.customers, [
        for (var i = 0; i < 100; i++)
          CustomersCompanion.insert(
            id: 'c$i',
            code: 'C$i',
            name: 'Buyer $i',
            nameTH: 'ลูกค้า $i',
            createdAt: '2026-01-01',
          ),
      ]);
      b.insert(
        db.mechanics,
        MechanicsCompanion.insert(
          id: 'm1',
          code: 'M1',
          name: 'Chang',
          nameTH: const Value('ช่างหนึ่ง'),
          createdAt: '2026-01-01',
          creditLimit: const Value(5000),
          creditBalance: const Value(1234),
        ),
      );
    });
  }

  double scrolled(WidgetTester tester, Finder inside) => tester
      .state<ScrollableState>(
        find
            .ancestor(
              of: inside,
              matching: find.byWidgetPredicate(
                (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
              ),
            )
            .first,
      )
      .position
      .pixels;

  testWidgets('customers: new bills change the count, not search or scroll', (
    tester,
  ) async {
    await seedPeople();
    server.sales.clear();
    for (var i = 0; i < 77; i++) {
      server.sell('b$i', DateTime.now())['customerId'] = 'c30';
    }
    await show(tester, const CustomersScreen());
    expect(find.text(customerBillsIncomplete), findsOneWidget);
    expect(find.text(billHistoryIncomplete), findsNothing);
    await tester.enterText(find.byType(TextField).first, 'buyer');
    await settle(tester);
    await tester.drag(find.text('ลูกค้า 5'), const Offset(0, -1100));
    await settle(tester);
    expect(find.text('ลูกค้า 30'), findsOneWidget);
    expect(find.text('77'), findsNothing);
    final at = scrolled(tester, find.text('ลูกค้า 30'));
    expect(at, greaterThan(0));

    answers = true;
    await settle(tester);
    expect(find.text(customerBillsIncomplete), findsNothing);
    expect(find.text('77'), findsOneWidget);
    expect(scrolled(tester, find.text('ลูกค้า 30')), at);
    expect(find.text('buyer'), findsOneWidget);
  });

  for (final (name, size) in const [
    ('panel', Size(1600, 1200)),
    ('page', Size(820, 1180)),
  ]) {
    testWidgets('mechanics, $name: new bills reach the open account and leave a '
        'payment that is being typed', (tester) async {
      await seedPeople();
      server.sales.clear();
      server.sell('credit', DateTime.now(), price: 1234)
        ..['mechanicId'] = 'm1'
        ..['paymentMethod'] = 'เครดิตช่าง';
      await show(tester, const MechanicsScreen(), size: size);
      await tester.tap(find.textContaining('ช่างหนึ่ง', findRichText: true).first);
      await settle(tester);
      await settle(tester);
      expect(find.text(mechanicBillsIncomplete), findsOneWidget);
      expect(find.text(billHistoryIncomplete), findsNothing);
      expect(find.textContaining('(0 ขาย'), findsOneWidget);
      await tester.tap(find.text('รับชำระ'));
      await settle(tester);
      final amount = find
          .descendant(
            of: find.byType(Dialog),
            matching: find.byType(TextField),
          )
          .first;
      await tester.enterText(amount, '321');

      answers = true;
      await settle(tester);
      expect(find.text(mechanicBillsIncomplete), findsNothing);
      expect(find.textContaining('(1 ขาย'), findsOneWidget);
      expect(find.textContaining('RC-credit'), findsOneWidget);
      expect(tester.widget<TextField>(amount).controller!.text, '321');
    });
  }

  testWidgets('stock report tab: warns, then shows the bills', (tester) async {
    await show(tester, const ProductsScreen());
    await tapStockTask(tester, find.text('รายงานสต็อก'));
    await settle(tester);
    await settle(tester);
    await tester.tap(find.text('กำไรเดือนนี้'));
    await settle(tester);
    expect(find.text(billHistoryIncomplete), findsOneWidget);
    expect(find.text('฿1,234'), findsNothing);

    answers = true;
    await settle(tester);
    expect(find.text(billHistoryIncomplete), findsNothing);
    expect(find.text('฿1,234'), findsWidgets);
    expect(find.text('กำไร % เดือนนี้'), findsOneWidget); // the same sub-tab
  });

  testWidgets('from mechanic to mechanic asks once; the closing report and the '
      'VAT report always ask', (tester) async {
    await seedPeople();
    answers = true;
    history = BillHistorySync(db, server.api, pace: Duration.zero);
    Future<bool> asks(Future<void> Function() act) async {
      server.requests.clear();
      await act();
      await settle(tester);
      return server.requests.isNotEmpty;
    }

    expect(await asks(() => show(tester, const MechanicsScreen())), isTrue);
    expect(
      await asks(
        () => tester.tap(
          find.textContaining('ช่างหนึ่ง', findRichText: true).first,
        ),
      ),
      isFalse,
    );
    expect(await asks(() => show(tester, const CustomersScreen())), isFalse);
    expect(await asks(() => show(tester, const ClosingReport())), isTrue);
    expect(
      await asks(
        () => show(
          tester,
          SingleChildScrollView(
            child: SalesTaxReportSection(onDownloadCsv: (_, _) async {}),
          ),
        ),
      ),
      isTrue,
    );
    expect(await asks(() => tester.tap(find.byTooltip('เดือนก่อน'))), isTrue);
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
