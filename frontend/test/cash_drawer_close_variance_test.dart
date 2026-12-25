// Closing the drawer with a difference (UX overhaul stage A, 2026-12-25): it is
// asked about before the close, and the banner afterwards says how much.

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:srisurart_pos/core/utils/dates.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/screens/cash_drawer_screen.dart';
import 'package:srisurart_pos/core/theme/app_colors.dart';

void main() {
  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  final dialog = find.byType(AlertDialog);
  final banner = find.byKey(const Key('drawer-closed-banner'));

  /// An open shift that should hold ฿1000; [counted] typed, close tapped.
  void closeTest(
    String name,
    String counted,
    Future<void> Function(WidgetTester tester, AppDatabase db) body,
  ) => testWidgets(name, (tester) async {
    tester.view.physicalSize = const Size(1210, 834);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    await tester.runAsync(() async {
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
      await tester.pumpWidget(
        MultiRepositoryProvider(
          providers: repositoryProviders(db, useApiRepositories: false),
          child: const MaterialApp(home: Scaffold(body: CashDrawerScreen())),
        ),
      );
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      await tester.tap(find.text('🔒 ปิดลิ้นชัก'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), counted);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('🔒 ยืนยันปิดลิ้นชัก'));
      await tester.tap(find.text('🔒 ยืนยันปิดลิ้นชัก'));
      await tester.pumpAndSettle();
      await body(tester, db);
      await db.close();
    });
  });

  Future<void> settle(WidgetTester tester) async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
  }

  Color bannerColor(WidgetTester tester, String text) => tester
      .widget<Text>(find.descendant(of: banner, matching: find.text(text)))
      .style!
      .color!;

  closeTest('a shortage is asked about, then shown in red', '900', (
    tester,
    db,
  ) async {
    expect(
      find.descendant(of: dialog, matching: find.textContaining('เงินขาด −฿100')),
      findsOneWidget,
    );
    await tester.tap(find.text('กลับไปนับใหม่'));
    await settle(tester);
    expect((await db.select(db.shifts).getSingle()).closedAt, isNull);
    expect(find.text('900'), findsOneWidget, reason: 'the count is kept');

    await tester.tap(find.text('🔒 ยืนยันปิดลิ้นชัก'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ปิดลิ้นชักเลย'));
    await settle(tester);
    final shift = await db.select(db.shifts).getSingle();
    expect(shift.closedAt, isNotNull);
    expect(shift.physicalCash, 900);
    expect(bannerColor(tester, 'เงินขาด −฿100'), AppColors.error);
  });

  closeTest('an overage is asked about and shown as a warning', '1050', (
    tester,
    db,
  ) async {
    expect(
      find.descendant(of: dialog, matching: find.textContaining('เงินเกิน +฿50')),
      findsOneWidget,
    );
    await tester.tap(find.text('ปิดลิ้นชักเลย'));
    await settle(tester);
    expect(bannerColor(tester, 'เงินเกิน +฿50'), AppColors.warning);
  });

  closeTest('an exact count closes without a question, in green', '1000', (
    tester,
    db,
  ) async {
    expect(dialog, findsNothing);
    await settle(tester);
    expect((await db.select(db.shifts).getSingle()).closedAt, isNotNull);
    expect(bannerColor(tester, '✓ ตรงยอด'), AppColors.successLight);
  });
}
