// App entry point. Opens the real on-device SQLite DB and wires it into the
// flutter_bloc RepositoryProvider tree.

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:google_fonts/google_fonts.dart';

import 'app.dart';
import 'core/network/api_client.dart';
import 'core/network/pos_trust.dart';
import 'data/db/database.dart';
import 'data/repositories/auth_repository.dart';
import 'data/repositories/api_payment_accounts_repository.dart';
import 'data/repositories/api_settings_repository.dart';
import 'data/repositories/offline_pin_repository.dart';
import 'data/repositories/owner_import_repository.dart';
import 'data/repositories/payment_accounts_repository.dart';
import 'data/repositories/review_items_repository.dart';
import 'data/repositories/settings_repository.dart';
import 'data/services/doc_counter_seeder.dart';
import 'presentation/blocs/auth_cubit.dart';
import 'presentation/blocs/cart_cubit.dart';
import 'presentation/blocs/doc_counter_seeding.dart';
import 'presentation/blocs/owner_import_resume.dart';
import 'presentation/blocs/pending_quote_cubit.dart';
import 'presentation/blocs/review_count_cubit.dart';
import 'presentation/blocs/settings_pull.dart';
import 'presentation/repositories/repository_providers.dart';
import 'presentation/widgets/font_scale_controller.dart';
import 'presentation/widgets/theme_controller.dart';
import 'presentation/blocs/ui_zoom_cubit.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Before any HTTP client exists: native builds trust the shop server's private CA.
  await installPosTrust();
  // #271: Sarabun is a bundled asset font (see app_theme.dart) — nothing in
  // the app should ever fetch a font over the network. Belt-and-braces safety
  // net; the offline PWA shell can't reach fonts.gstatic.com (flutter#163554).
  GoogleFonts.config.allowRuntimeFetching = false;
  final db = AppDatabase.open();
  // Read before runApp so the first frame is already at the stored zoom.
  final uiZoom = await UiZoomCubit.readStored();
  runApp(
    MultiRepositoryProvider(
      providers: repositoryProviders(db),
      child: MultiBlocProvider(
        providers: [
          BlocProvider<ThemeModeCubit>(create: (_) => ThemeModeCubit()),
          BlocProvider<FontScaleCubit>(create: (_) => FontScaleCubit()),
          BlocProvider<UiZoomCubit>(
            create: (_) => UiZoomCubit(initial: uiZoom),
          ),
          BlocProvider<PendingQuoteCubit>(create: (_) => PendingQuoteCubit()),
          BlocProvider<CartCubit>(create: (_) => CartCubit()),
          BlocProvider<ReviewCountCubit>(
            create: (ctx) =>
                ReviewCountCubit(ctx.read<ReviewItemsRepository>()),
          ),
          BlocProvider<AuthCubit>(
            create: (ctx) {
              final cubit = AuthCubit(
                authRepository: ctx.read<AuthRepository>(),
                offlinePinRepository: ctx.read<OfflinePinRepository>(),
              );
              // #188: seed the document-number counter on app open and login.
              // Only the API build has a server to seed from.
              if (const bool.fromEnvironment('USE_API_WRITES')) {
                seedDocCountersOnSignIn(cubit, ctx.read<DocCounterSeeder>());
                // An owner import whose refresh did not finish (app closed, link lost).
                resumeImportOnSignIn(cubit, ctx.read<OwnerImportRepository>());
              }
              // #460: the tenant's settings replace the Drift seed's.
              final settings = ctx.read<SettingsRepository>();
              if (settings is ApiSettingsRepository) {
                pullSettingsOnSignIn(cubit, settings);
              }
              final accounts = ctx.read<PaymentAccountsRepository>();
              if (accounts is ApiPaymentAccountsRepository) {
                pullPaymentAccountsOnSignIn(cubit, accounts);
              }
              final history = billHistoryOf(ctx);
              if (history != null) pullBillHistoryOnSignIn(cubit, history);
              cubit.init();
              // The refresh path clears the tokens and calls this; without the
              // wiring the app kept a signed-in state that every request 401'd
              // against. #54 AC3.
              ctx.read<ApiClient>().onSessionExpired = cubit.sessionExpired;
              return cubit;
            },
          ),
        ],
        child: const SrisurartApp(),
      ),
    ),
  );
}
