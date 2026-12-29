// A scanner is a keyboard. On the cash drawer page the opening-cash box took
// the focus by itself and Enter opened the shift, so one scan opened it with
// the barcode as the float (8850999321017 → ฿8,850,999,321,017).

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:srisurart_pos/core/utils/dates.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/screens/cash_drawer_screen.dart';

import 'support/scan_keys.dart';

const _codes = ['8850999321017', '04465-0K240'];
const _notice = 'นี่คือบาร์โค้ด ไม่ใช่จำนวนเงิน';
const _noteHint = 'หมายเหตุ เช่น จ่ายซัพ / เติมทอน / ค่าน้ำมัน';

void main() {
  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> run(
    WidgetTester tester,
    Future<void> Function(AppDatabase db) body, {
    bool openShift = false,
  }) async {
    tester.view.physicalSize = const Size(1210, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    await tester.runAsync(() async {
      if (openShift) {
        await db
            .into(db.shifts)
            .insert(
              ShiftsCompanion.insert(
                id: 'sh-today',
                dateStr: todayKey(),
                startingCash: 1000,
                openedAt: DateTime.now(),
                isActive: const Value(true),
              ),
            );
      }
      await tester.pumpWidget(
        MultiRepositoryProvider(
          providers: repositoryProviders(db, useApiRepositories: false),
          child: const MaterialApp(home: Scaffold(body: CashDrawerScreen())),
        ),
      );
      await settle(tester);
      await body(db);
      await tester.pumpWidget(const SizedBox());
      await db.close();
    });
  }

  Finder box(String hint) => find.byWidgetPredicate(
    (w) =>
        w is TextField &&
        [w.decoration?.hintText, w.decoration?.labelText].contains(hint),
  );
  String textOf(WidgetTester tester, Finder f) =>
      tester.widget<TextField>(f).controller!.text;
  Future<List<ShiftRow>> shifts(AppDatabase db) => db.select(db.shifts).get();

  testWidgets('the opening-cash box does not take the focus by itself', (
    tester,
  ) async {
    await run(tester, (db) async {
      final field = tester.state<EditableTextState>(find.byType(EditableText));
      expect(field.widget.focusNode.hasFocus, isFalse);
    });
  });

  for (final code in _codes) {
    testWidgets('scan $code in the opening-cash box: opens nothing, keeps the '
        'amount, says it was a barcode', (tester) async {
      await run(tester, (db) async {
        for (final typed in ['', '1000']) {
          await tester.enterText(box('0'), typed);
          await settle(tester);
          await typeKeys(tester, code, 8);
          await settle(tester);
          expect(await shifts(db), isEmpty);
          expect(find.byType(AlertDialog), findsNothing);
          expect(textOf(tester, box('0')), typed);
          expect(find.text(_notice), findsOneWidget);
        }
      });
    });

    testWidgets('scan $code as a cash-in: nothing is saved', (tester) async {
      await run(tester, openShift: true, (db) async {
        await tester.tap(find.text('เงินเข้า'));
        await settle(tester);
        await tester.enterText(box('จำนวนเงิน'), '50');
        await settle(tester);
        await typeKeys(tester, code, 8);
        await settle(tester);
        expect(await db.select(db.drawerEntries).get(), isEmpty);
        expect(textOf(tester, box('จำนวนเงิน')), '50');
        expect(find.text(_notice), findsOneWidget);
      });
    });

    testWidgets('scan $code in the note: nothing is saved, the note is kept', (
      tester,
    ) async {
      await run(tester, openShift: true, (db) async {
        await tester.enterText(box('จำนวนเงิน'), '50');
        await tester.enterText(box(_noteHint), 'ค่าน้ำ');
        await settle(tester);
        await typeKeys(tester, code, 8);
        await settle(tester);
        expect(await db.select(db.drawerEntries).get(), isEmpty);
        expect(textOf(tester, box(_noteHint)), 'ค่าน้ำ');
        expect(find.text('นี่คือบาร์โค้ด ไม่ใช่หมายเหตุ'), findsOneWidget);
      });
    });

    testWidgets('scan $code in the counted-cash box: the count is unchanged', (
      tester,
    ) async {
      await run(tester, openShift: true, (db) async {
        await tester.tap(find.text('ปิดลิ้นชัก'));
        await settle(tester);
        await tester.enterText(box('0'), '400');
        await settle(tester);
        await typeKeys(tester, code, 8);
        await settle(tester);
        expect(textOf(tester, box('0')), '400');
        expect(find.text('เงินขาด −฿600'), findsOneWidget);
        expect((await shifts(db)).single.closedAt, isNull);
      });
    });
  }

  testWidgets('an amount typed by hand, then Enter, opens the shift', (
    tester,
  ) async {
    await run(tester, (db) async {
      await tester.enterText(box('0'), '');
      await typeKeys(tester, '5000', 90);
      await settle(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect((await shifts(db)).single.startingCash, 5000);
    });
  });

  testWidgets('a cash-in typed by hand, then Enter, is saved', (tester) async {
    await run(tester, openShift: true, (db) async {
      await tester.tap(find.text('เงินเข้า'));
      await settle(tester);
      await tester.enterText(box('จำนวนเงิน'), '');
      await typeKeys(tester, '1500', 90);
      await settle(tester);
      expect((await db.select(db.drawerEntries).get()).single.amount, 1500);
    });
  });

  testWidgets('a note typed by hand, then Enter, saves the entry', (
    tester,
  ) async {
    await run(tester, openShift: true, (db) async {
      await tester.enterText(box('จำนวนเงิน'), '50');
      await tester.enterText(box(_noteHint), '');
      await typeKeys(tester, 'fuel', 90);
      await settle(tester);
      final saved = (await db.select(db.drawerEntries).get()).single;
      expect((saved.amount, saved.note), (50, 'fuel'));
    });
  });

  testWidgets('a very large float asks once; Enter does not confirm it', (
    tester,
  ) async {
    await run(tester, (db) async {
      await tester.enterText(box('0'), '');
      await typeKeys(tester, '50000', 90);
      await tester.tap(find.text('เปิดร้าน'), warnIfMissed: false);
      await settle(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(await shifts(db), isEmpty);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await typeKeys(tester, _codes.first, 8, intoField: false);
      await settle(tester);
      expect(await shifts(db), isEmpty);

      if (find.byType(AlertDialog).evaluate().isNotEmpty) {
        await tester.tap(find.text('แก้ไข'));
        await settle(tester);
      }
      expect(textOf(tester, box('0')), '50000');
      await tester.tap(find.text('เปิดร้าน'));
      await settle(tester);
      await tester.tap(find.text('ยืนยัน'));
      await settle(tester);
      expect((await shifts(db)).single.startingCash, 50000);
    });
  });

  test('which floats ask', () {
    for (final v in [0.0, 500.0, 5000.0, 9999.0]) {
      expect(isImplausibleFloat(v), isFalse, reason: '$v');
    }
    for (final v in [10000.0, 50000.0, 8850999321017.0]) {
      expect(isImplausibleFloat(v), isTrue, reason: '$v');
    }
  });
}
