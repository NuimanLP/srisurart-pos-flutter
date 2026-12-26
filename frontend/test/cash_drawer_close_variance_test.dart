// Closing the drawer with a difference (UX overhaul stage A, 2026-12-25): it is
// asked about before the close, and the banner afterwards says how much.

import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:srisurart_pos/core/network/api_client.dart';
import 'package:srisurart_pos/core/utils/dates.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/api/api_shifts_repository.dart';
import 'package:srisurart_pos/data/repositories/mechanics_repository.dart';
import 'package:srisurart_pos/data/repositories/shifts_repository.dart';
import 'package:srisurart_pos/domain/models/aggregates.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/screens/cash_drawer_screen.dart';
import 'package:srisurart_pos/core/theme/app_tones.dart';

/// Reads fail while [fail] is set.
class _FailingReread extends ShiftsRepository {
  _FailingReread(super.db);
  bool fail = false;
  bool failed = false;

  @override
  Future<ShiftWithEntries?> getCashDrawer() {
    if (!fail) return super.getCashDrawer();
    failed = true;
    return Future.error(StateError('read failed'));
  }
}

void main() {
  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  final dialog = find.byType(AlertDialog);
  final banner = find.byKey(const Key('drawer-closed-banner'));

  Future<void> settle(WidgetTester tester) async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
  }

  /// An open shift that should hold ฿1000; [counted] typed, close tapped.
  /// [beforeClose] runs after the screen loaded, before the tap.
  void closeTest(
    String name,
    String counted,
    Future<void> Function(WidgetTester tester, AppDatabase db) body, {
    ShiftsRepository Function(AppDatabase db)? shifts,
    Future<void> Function(AppDatabase db)? beforeClose,
  }) => testWidgets(name, (tester) async {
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
          providers: [
            ...repositoryProviders(db, useApiRepositories: false),
            if (shifts != null)
              RepositoryProvider<ShiftsRepository>.value(value: shifts(db)),
          ],
          child: const MaterialApp(home: Scaffold(body: CashDrawerScreen())),
        ),
      );
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      await tester.tap(find.text('ปิดลิ้นชัก'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), counted);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('ยืนยันปิดลิ้นชัก'));
      await beforeClose?.call(db);
      await tester.tap(find.text('ยืนยันปิดลิ้นชัก'));
      await settle(tester);
      await body(tester, db);
      await db.close();
    });
  });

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

    await tester.tap(find.text('ยืนยันปิดลิ้นชัก'));
    await settle(tester);
    await tester.tap(find.text('ปิดลิ้นชักเลย'));
    await settle(tester);
    final shift = await db.select(db.shifts).getSingle();
    expect(shift.closedAt, isNotNull);
    expect(shift.physicalCash, 900);
    expect(bannerColor(tester, 'เงินขาด −฿100'), AppTones.light.danger);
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
    expect(bannerColor(tester, 'เงินเกิน +฿50'), AppTones.light.warning);
  });

  closeTest('an exact count closes without a question, in green', '1000', (
    tester,
    db,
  ) async {
    expect(dialog, findsNothing);
    await settle(tester);
    expect((await db.select(db.shifts).getSingle()).closedAt, isNotNull);
    expect(bannerColor(tester, 'ตรงยอด'), AppTones.light.success);
    // An icon, not a glyph that needs a fallback font.
    expect(
      find.descendant(of: banner, matching: find.textContaining('✓')),
      findsNothing,
    );
    expect(
      find.descendant(of: banner, matching: find.byIcon(Icons.check_circle)),
      findsOneWidget,
    );
  });

  Future<void> cashIn200(AppDatabase db) => db
      .into(db.drawerEntries)
      .insert(
        DrawerEntriesCompanion.insert(
          id: 'late-in',
          shiftId: 'sh-today',
          type: 'in',
          amount: 200,
          createdAt: DateTime.now(),
        ),
      );

  closeTest(
    'money that moved after the screen loaded counts in the question',
    '1000', // exact against the ฿1000 on screen, ฿200 short in fact
    (tester, db) async {
      expect(
        find.descendant(
          of: dialog,
          matching: find.textContaining('ควรมี ฿1,200'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('กลับไปนับใหม่'));
      await settle(tester);
      expect(find.text('เงินขาด −฿200'), findsOneWidget, reason: 'screen too');
      expect((await db.select(db.shifts).getSingle()).closedAt, isNull);
    },
    beforeClose: cashIn200,
  );

  _FailingReread? failing;
  closeTest(
    'a failed re-read falls back to the amount on screen and still closes',
    '900',
    (tester, db) async {
      expect(failing!.failed, isTrue);
      expect(
        find.descendant(of: dialog, matching: find.textContaining('ควรมี ฿1,000')),
        findsOneWidget,
      );
      failing!.fail = false;
      await tester.tap(find.text('ปิดลิ้นชักเลย'));
      await settle(tester);
      expect((await db.select(db.shifts).getSingle()).closedAt, isNotNull);
    },
    shifts: (db) => failing = _FailingReread(db),
    beforeClose: (_) async => failing!.fail = true,
  );

  var closes = 0;
  closeTest(
    'API build: nothing is sent until the shortage is confirmed',
    '900',
    (tester, db) async {
      expect(dialog, findsOneWidget);
      expect(closes, 0);
      await tester.tap(find.text('ปิดลิ้นชักเลย'));
      await settle(tester);
      expect(closes, 1);
      expect(bannerColor(tester, 'เงินขาด −฿100'), AppTones.light.danger);
    },
    shifts: (db) => ApiShiftsRepository(
      api: ApiClient(
        httpClient: MockClient((req) async {
          closes++;
          expect(req.url.path, '/api/v1/shifts/close');
          expect((jsonDecode(req.body) as Map)['physicalCash'], '900.00');
          final shift = await db.select(db.shifts).getSingle();
          return http.Response(
            jsonEncode({
              'status': 'success',
              'data': {
                'id': shift.id,
                'dateStr': shift.dateStr,
                'startingCash': '1000.00',
                'openedAt': shift.openedAt.toUtc().toIso8601String(),
                'closedAt': DateTime.now().toUtc().toIso8601String(),
                'physicalCash': '900.00',
                'isActive': true,
                'autoArchived': false,
                'archivedAt': null,
                'deviceId': 'dev-1',
                'entries': <Object>[],
              },
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      ),
      db: db,
      drift: ShiftsRepository(db),
      mechanics: MechanicsRepository(db),
    ),
  );
}
