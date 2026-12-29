// The connection state in the shell, worst case: offline, with unsent bills and
// an item for the owner. A phone's bar shows an icon and the count, a rail a
// word and the count (new look, owner 2026-12-29); the banner words it.

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:srisurart_pos/core/theme/app_theme.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/settings_repository.dart';
import 'package:srisurart_pos/data/sync/sync_facade.dart';
import 'package:srisurart_pos/presentation/widgets/app_shell.dart';
import 'package:srisurart_pos/presentation/widgets/theme_controller.dart';

import '../support/fake_sync_facade.dart';

void main() {
  setUpAll(() => initializeDateFormatting('th'));
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> pumpShell(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final facade = FakeSyncFacade(
      initialStatus: SyncStatus.degraded,
      initialOutboxRemaining: 12,
      initialNeedsOwner: [
        OutboxOpView(
          opId: 'op_1',
          type: 'sale.create',
          status: OutboxOpStatus.rejected,
          attempts: 3,
          payload: const {'docNo': 'RC01'},
          docNo: 'RC01',
          createdAt: DateTime(2026, 10, 11),
        ),
      ],
    );
    final router = GoRouter(
      routes: [
        ShellRoute(
          builder: (_, _, child) => AppShell(child: child),
          routes: [GoRoute(path: '/', builder: (_, _) => const SizedBox())],
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.runAsync(() async {
      await tester.pumpWidget(
        MultiRepositoryProvider(
          providers: [
            RepositoryProvider<SettingsRepository>.value(
              value: SettingsRepository(db),
            ),
            RepositoryProvider<SyncFacade>.value(value: facade),
          ],
          child: BlocProvider(
            create: (_) => ThemeModeCubit(),
            child: MaterialApp.router(
              theme: AppTheme.light,
              routerConfig: router,
            ),
          ),
        ),
      );
      for (var i = 0; i < 8; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump(const Duration(milliseconds: 50));
      }
    });
  }

  Future<void> unmount(WidgetTester tester) => tester.runAsync(() async {
    await tester.pumpWidget(const SizedBox());
    for (var i = 0; i < 5; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await tester.pump(const Duration(milliseconds: 50));
    }
  });

  testWidgets('390 px phone: offline + unsent + owner item, no overflow', (
    tester,
  ) async {
    await pumpShell(tester, const Size(390, 844));
    expect(tester.takeException(), isNull);
    // The count stays visible; the words are for a screen reader and the tap.
    final state = find.byKey(const Key('sync-state'));
    expect(
      find.descendant(of: state, matching: find.text('12')),
      findsOneWidget,
    );
    expect(
      find.bySemanticsLabel('ออฟไลน์ (ขายสำรอง) · ค้าง 12'),
      findsOneWidget,
    );
    // The banner below the bar still states the offline mode in words, and the
    // one under it the item that waits for the owner.
    expect(find.textContaining('ออฟไลน์ (ขายสำรอง) —'), findsOneWidget);
    expect(find.textContaining('รอเจ้าของร้านตรวจสอบ (1 รายการ)'), findsOne);
    await unmount(tester);
  });

  for (final size in const [Size(820, 1180), Size(1366, 768)]) {
    testWidgets('$size: the state at the foot of the rail, the owner item on '
        'ร้านวันนี้', (tester) async {
      await pumpShell(tester, size);
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('app-shell-top-bar')), findsNothing);
      final rail = find.byKey(const Key('app-shell-rail'));
      for (final text in ['ออฟไลน์', 'ค้าง 12']) {
        expect(
          find.descendant(of: rail, matching: find.text(text)),
          findsOneWidget,
        );
      }
      expect(
        find.descendant(
          of: find.descendant(of: rail, matching: find.byType(Badge)),
          matching: find.text('1'),
        ),
        findsOneWidget,
      );
      await unmount(tester);
    });
  }
}
