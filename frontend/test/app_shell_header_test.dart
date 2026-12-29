// Who is signed in, and the dark-mode switch.
//
// - New look (owner 2026-12-29): a wide window has no top bar. The state at the
//   foot of the rail, tapped, says the shop's name and who is signed in: the
//   display name, else the username; in the Drift build, with nobody signed in,
//   the settings' cashier name.
// - The dark-mode toggle is in ตั้งค่า → 🎨 ธีม (owner 2026-11-30).
//
// Harness as app_shell_rail_test.dart: the real SrisurartApp, Drift DB,
// requireLogin: false.

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:srisurart_pos/app.dart';
import 'package:srisurart_pos/core/network/api_client.dart';
import 'package:srisurart_pos/core/router/app_router.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/auth_repository.dart';
import 'package:srisurart_pos/data/storage/token_storage.dart';
import 'package:srisurart_pos/domain/models/auth_models.dart';
import 'package:srisurart_pos/presentation/blocs/auth_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/cart_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/pending_quote_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/ui_zoom_cubit.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/widgets/app_shell.dart';
import 'package:srisurart_pos/presentation/widgets/font_scale_controller.dart';
import 'package:srisurart_pos/presentation/widgets/theme_controller.dart';

class _NoStorage implements TokenStorage {
  @override
  Future<void> clearAll() async {}
  @override
  Future<void> clearAuthTokens() async {}
  @override
  Future<String?> getAccessToken() async => null;
  @override
  Future<String?> getDeviceToken() async => null;
  @override
  Future<String?> getRefreshToken() async => null;
  @override
  Future<AuthUser?> getUser() async => null;
  @override
  Future<void> setAccessToken(String? token) async {}
  @override
  Future<void> setDeviceToken(String? token) async {}
  @override
  Future<void> setRefreshToken(String? token) async {}
  @override
  Future<void> setUser(AuthUser? user) async {}
}

/// Signed in as [user], or nobody when it is null.
class _Repo extends AuthRepository {
  _Repo(this.user)
    : super(
        apiClient: ApiClient(tokenStorage: _NoStorage()),
        tokenStorage: _NoStorage(),
      );

  final AuthUser? user;

  @override
  Future<String?> getDeviceToken() async => null;
  @override
  Future<String?> getDeviceRole() async => 'pos';
  @override
  Future<String?> sessionDeviceRole() async => 'pos';
  @override
  Future<String?> sessionDeviceId() async => null;
  @override
  Future<AuthUser?> getCurrentUser() async => user;
  @override
  Future<bool> isAuthenticated() async => user != null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeDateFormatting('th', null);
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  late AppDatabase db;
  late AuthCubit auth;
  late ThemeModeCubit themeCubit;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> pumpApp(WidgetTester tester, AuthUser? user) async {
    tester.view.physicalSize = const Size(1180, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    db = AppDatabase(NativeDatabase.memory());
    final repo = _Repo(user);
    auth = AuthCubit(authRepository: repo);
    themeCubit = ThemeModeCubit();
    await auth.init();
    await tester.pumpWidget(
      MultiRepositoryProvider(
        providers: repositoryProviders(
          db,
          authRepository: repo,
          useApi: false,
          useApiRepositories: false,
        ),
        child: MultiBlocProvider(
          providers: [
            BlocProvider<ThemeModeCubit>.value(value: themeCubit),
            BlocProvider<FontScaleCubit>(create: (_) => FontScaleCubit()),
            BlocProvider<UiZoomCubit>(create: (_) => UiZoomCubit()),
            BlocProvider<PendingQuoteCubit>(create: (_) => PendingQuoteCubit()),
            BlocProvider<CartCubit>(create: (_) => CartCubit()),
            BlocProvider<AuthCubit>.value(value: auth),
          ],
          child: SrisurartApp(requireLogin: false, themeOverride: ThemeData()),
        ),
      ),
    );
    await settle(tester);
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    await auth.close();
    await themeCubit.close();
    await db.close();
  }

  /// Opens the state's dialog and looks in it.
  Future<Finder> inState(WidgetTester tester, String text) async {
    expect(find.byKey(const Key('app-shell-top-bar')), findsNothing);
    await tester.tap(find.byType(SyncStatusIndicator));
    await settle(tester);
    return find.descendant(
      of: find.byType(AlertDialog),
      matching: find.text(text),
    );
  }

  group('who is signed in', () {
    testWidgets('the display name replaces "Cashier"', (tester) async {
      await tester.runAsync(() async {
        await pumpApp(
          tester,
          const AuthUser(
            id: 'u-1',
            username: 'noi01',
            role: 'cashier',
            displayName: 'Noi Test',
          ),
        );
        expect(auth.state, isA<Authenticated>());
        expect(await inState(tester, 'Noi Test'), findsOneWidget);
        expect(find.text('ศรีสุราษฎร์เจริญยนต์'), findsOneWidget);
        expect(find.text('Cashier'), findsNothing);
        expect(find.text('แคชเชียร์'), findsNothing);
        await finish(tester);
      });
    });

    testWidgets('no display name: the username', (tester) async {
      await tester.runAsync(() async {
        await pumpApp(
          tester,
          const AuthUser(id: 'u-2', username: 'owner01', role: 'owner'),
        );
        expect(await inState(tester, 'owner01'), findsOneWidget);
        await finish(tester);
      });
    });

    testWidgets('nobody signed in (Drift build): the label as before', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await pumpApp(tester, null);
        expect(auth.state, isNot(isA<Authenticated>()));
        // The seeded settings' cashier name.
        expect(await inState(tester, 'แคชเชียร์'), findsOneWidget);
        await finish(tester);
      });
    });
  });

  group('dark mode', () {
    testWidgets('not in the shell; the state is in the rail', (tester) async {
      await tester.runAsync(() async {
        await pumpApp(tester, null);
        expect(find.byIcon(Icons.dark_mode), findsNothing);
        expect(find.byIcon(Icons.light_mode), findsNothing);
        expect(find.byTooltip('โหมดมืด'), findsNothing);
        expect(
          find.descendant(
            of: find.byKey(const Key('app-shell-rail')),
            matching: find.byType(SyncStatusIndicator),
          ),
          findsOneWidget,
        );
        await finish(tester);
      });
    });

    testWidgets('ตั้งค่า → 🎨 ธีม switches dark and back', (tester) async {
      await tester.runAsync(() async {
        await pumpApp(tester, null);
        GoRouter.of(
          tester.element(find.byType(AppShell)),
        ).go(AppRoutes.settings);
        await settle(tester);
        await tester.tap(find.text('ธีม'));
        await settle(tester);
        expect(themeCubit.state, ThemeMode.light);

        await tester.tap(find.text('โหมดมืด'));
        await settle(tester);
        expect(themeCubit.state, ThemeMode.dark);
        final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
        expect(app.themeMode, ThemeMode.dark);

        await tester.tap(find.text('โหมดสว่าง'));
        await settle(tester);
        expect(themeCubit.state, ThemeMode.light);
        await finish(tester);
      });
    });
  });
}
