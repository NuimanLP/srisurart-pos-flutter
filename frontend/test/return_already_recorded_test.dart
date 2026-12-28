// A refund whose first press read an error but was recorded: pressing again opens
// that credit note, and only "ลูกค้าคืนเพิ่มอีก" makes a second one.

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:intl/date_symbol_data_local.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/api/api_returns_repository.dart';
import 'package:srisurart_pos/data/repositories/returns_repository.dart';
import 'package:srisurart_pos/data/sync/bill_history_sync.dart';
import 'package:srisurart_pos/data/sync/sync_facade.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/screens/returns_screen.dart';

import 'support/fake_history_server.dart';
import 'support/fake_sync_facade.dart';

void main() {
  late AppDatabase db;
  late FakeHistoryServer server;
  late BillHistorySync history;
  late bool loseAnswer;

  setUpAll(() => initializeDateFormatting('th'));
  setUp(() {
    db = AppDatabase(NativeDatabase.memory(), seedDemoData: false);
    server = FakeHistoryServer()..sell('one', DateTime.now(), qty: 2);
    history = BillHistorySync(
      db,
      server.api,
      pace: Duration.zero,
      goodFor: Duration.zero, // every run goes out
    );
    loseAnswer = true;
    // `POST /returns`: one id is one note, and no more than was sold.
    server.intercept = (req) async {
      if (req.method != 'POST') return null;
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      final qty = ((body['items'] as List).single as Map)['qty'] as int;
      Map<String, dynamic>? note() =>
          server.returns.where((r) => r['id'] == body['id']).firstOrNull;
      if (note() case final made?) {
        final same =
            made['refundMethod'] == body['refundMethod'] &&
            ((made['items'] as List).single as Map)['qty'] == qty;
        if (!same) {
          return FakeHistoryServer.json(409, {
            'status': 'error',
            'error': {'code': 'CLIENT_ID_REUSED', 'message': 'x'},
          });
        }
      } else {
        final back = server.returns.fold(
          0,
          (n, r) => n + ((r['items'] as List).single['qty'] as int),
        );
        if (back + qty > 2) {
          return FakeHistoryServer.json(409, {
            'status': 'error',
            'error': {'code': 'OVER_REFUND', 'message': 'x'},
          });
        }
        server.giveBack(body['id'] as String, 'one', DateTime.now(), qty: qty);
        note()!
          ..['cnNo'] = 'CN-${server.returns.length}'
          ..['refundMethod'] = body['refundMethod']
          ..['reason'] = body['reason'];
      }
      if (loseAnswer) {
        loseAnswer = false;
        return http.Response('', 502);
      }
      return FakeHistoryServer.json(201, {
        'status': 'success',
        'data': {...note()!, 'products': <Object>[], 'saleVoided': false},
      });
    };
  });
  tearDown(() => db.close());

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 25; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.ensureVisible(what);
    await tester.pump();
    await tester.tap(what);
    await settle(tester);
  }

  final dialog = find.text('รายการคืนนี้บันทึกแล้ว');
  final submit = find.textContaining('คืน 1 รายการ');
  final voidAll = find.text('ยกเลิกบิลทั้งบิล');

  Future<void> press(WidgetTester tester, Finder button) async {
    await tap(tester, button);
    await tap(tester, find.widgetWithText(FilledButton, 'ตกลง'));
  }

  Future<void> chooseOne(WidgetTester tester) async {
    await tap(tester, find.text('RC-one').first);
    await tap(tester, find.text('+'));
  }

  Future<void> show(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1600, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiRepositoryProvider(
        providers: [
          ...repositoryProviders(
            db,
            useApiRepositories: false,
            syncFacade: FakeSyncFacade(initialStatus: SyncStatus.online),
          ),
          RepositoryProvider<BillHistorySync?>.value(value: history),
          RepositoryProvider<ReturnsRepository>.value(
            value: ApiReturnsRepository(
              api: server.api,
              db: db,
              drift: ReturnsRepository(db),
            ),
          ),
        ],
        child: MaterialApp(
          // The test font is wider than the real one.
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(0.8)),
            child: child!,
          ),
          home: const Scaffold(body: ReturnsScreen()),
        ),
      ),
    );
    await settle(tester);
  }

  Future<void> pull(WidgetTester tester) async {
    history.run().ignore();
    await settle(tester);
    expect(await db.select(db.returns).get(), hasLength(1));
  }

  testWidgets('pressing again asks, and opens the first note', (tester) async {
    await show(tester);
    await chooseOne(tester);
    await press(tester, submit);
    expect(find.textContaining('เกิดข้อผิดพลาด:'), findsOneWidget);
    expect(server.returns, hasLength(1));
    await tester.pump(const Duration(seconds: 5)); // the error goes away
    await settle(tester);
    await pull(tester);

    await press(tester, submit);
    expect(dialog, findsOneWidget);
    expect(find.textContaining('CN-1'), findsOneWidget);
    expect(find.textContaining('฿107'), findsWidgets);
    expect(find.textContaining('เกิดข้อผิดพลาด:'), findsNothing);
    await tester.tapAt(const Offset(5, 5)); // outside: it stays
    await settle(tester);
    expect(dialog, findsOneWidget);

    await tap(tester, find.text('เปิดใบลดหนี้'));
    expect(find.text('พิมพ์ใบลดหนี้'), findsOneWidget);
    expect(find.textContaining('CN-1'), findsWidgets);
    await tap(tester, find.text('ปิด'));
    expect(submit, findsNothing); // the form is cleared
    expect(server.returns, hasLength(1));

    // The same refund filled in once more still asks.
    await chooseOne(tester);
    await press(tester, submit);
    expect(dialog, findsOneWidget);
    expect(server.returns, hasLength(1));
  });

  testWidgets('"ลูกค้าคืนเพิ่มอีก" makes exactly one more', (tester) async {
    await show(tester);
    await chooseOne(tester);
    await press(tester, submit);
    await pull(tester);
    await press(tester, submit);
    await tap(tester, find.text('ลูกค้าคืนเพิ่มอีก'));
    expect(find.text('พิมพ์ใบลดหนี้'), findsOneWidget);
    expect(find.textContaining('CN-2'), findsWidgets);
    expect(server.returns, hasLength(2));
    expect(await db.select(db.returns).get(), hasLength(2));
  });

  testWidgets('before the pull, pressing again opens the first note as before', (
    tester,
  ) async {
    await show(tester);
    await chooseOne(tester);
    await press(tester, submit);
    await press(tester, submit);
    expect(dialog, findsNothing);
    expect(find.text('พิมพ์ใบลดหนี้'), findsOneWidget);
    expect(find.textContaining('CN-1'), findsWidgets);
    expect(server.returns, hasLength(1));
  });

  // Before the pull the server is the one that knows the first note.
  for (final pulled in [false, true]) {
    for (final (what, change) in [
      ('the method', (WidgetTester t) => tap(t, find.text('โอน').first)),
      ('the goods', (WidgetTester t) => tap(t, find.text('+'))),
    ]) {
      testWidgets('$what changed after the error${pulled ? ', note pulled' : ''}: '
          'still asks, and makes no second note', (tester) async {
        await show(tester);
        await chooseOne(tester);
        await press(tester, submit);
        expect(server.returns, hasLength(1));
        if (pulled) await pull(tester);

        await change(tester);
        await press(tester, find.textContaining(RegExp(r'คืน \d รายการ')));
        expect(dialog, findsOneWidget);
        expect(find.textContaining('CN-1'), findsOneWidget);
        expect(server.returns, hasLength(1));

        // The note as it was made, not what was asked for now.
        await tap(tester, find.text('เปิดใบลดหนี้'));
        expect(find.text('พิมพ์ใบลดหนี้'), findsOneWidget);
        expect(find.textContaining('฿107'), findsWidgets);
        expect(server.returns, hasLength(1));
      });
    }
  }

  testWidgets('the method changed, and the customer gives back more', (
    tester,
  ) async {
    await show(tester);
    await chooseOne(tester);
    await press(tester, submit);
    await tap(tester, find.text('โอน').first);
    await press(tester, submit);
    await tap(tester, find.text('ลูกค้าคืนเพิ่มอีก'));
    expect(find.textContaining('CN-2'), findsWidgets);
    expect(server.returns.map((r) => r['refundMethod']), ['เงินสด', 'โอน']);
  });

  testWidgets('only the reason changed: the first note', (tester) async {
    await show(tester);
    await chooseOne(tester);
    await press(tester, submit);
    await tester.enterText(find.byType(TextField).last, 'ชำรุด');
    await settle(tester);
    await press(tester, submit);
    expect(find.text('พิมพ์ใบลดหนี้'), findsOneWidget);
    expect(find.textContaining('CN-1'), findsWidgets);
    expect(server.returns, hasLength(1));
  });

  testWidgets('the whole bill: the same, and there is nothing more to give back', (
    tester,
  ) async {
    await show(tester);
    await tap(tester, find.text('RC-one').first);
    await press(tester, voidAll);
    expect(server.returns, hasLength(1));
    await pull(tester);
    await press(tester, voidAll);
    expect(dialog, findsOneWidget);
    await tap(tester, find.text('ลูกค้าคืนเพิ่มอีก'));
    expect(find.textContaining('คืนเกินจำนวนที่ขาย'), findsOneWidget);
    expect(server.returns, hasLength(1));
  });
}
