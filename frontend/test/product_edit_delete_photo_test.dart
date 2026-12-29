// แก้ไขสินค้า (API build, owner): ลบ and the picture editor's own upload
// never run at once (PR #838 review). A picture PUT racing the product DELETE
// would 404 silently, or leave the deleted product an orphan picture.
//
// - While the editor shrinks / uploads a picked photo, ลบ is disabled.
// - While ลบ runs (its confirm answered, the delete in flight), picking a
//   photo is disabled.
// - Removing the picture is blocked the same way, while ลบ runs and while
//   บันทึก saves.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:srisurart_pos/core/network/api_client.dart';
import 'package:srisurart_pos/core/utils/product_photo.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/api_products_repository.dart';
import 'package:srisurart_pos/data/repositories/products_repository.dart';
import 'package:srisurart_pos/data/services/tenant_cache_guard.dart';
import 'package:srisurart_pos/data/sync/sync_facade.dart';
import 'package:srisurart_pos/presentation/blocs/auth_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/cart_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/pending_quote_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/ui_zoom_cubit.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/screens/products_screen.dart';
import 'package:srisurart_pos/presentation/widgets/product_image_editor.dart';
import 'package:srisurart_pos/presentation/widgets/ui_zoom.dart';

import 'support/fake_sync_facade.dart';
import 'support/product_image_test_auth.dart';

const _tenant = '0199c3a0-1111-7abc-8def-0123456789ab';
const _key = 'aaaaaaaabbbbbbbbccccccccdddddddd';

/// The API repository with the list read from Drift (no pull), and the
/// picture PUT / the delete each held by a gate.
class _GatedApiProducts extends ApiProductsRepository {
  _GatedApiProducts(super.db, super.apiClient);

  Completer<void>? imageGate;
  Completer<void>? deleteGate;
  Completer<void>? updateGate;
  int imagePuts = 0;
  int deletes = 0;

  @override
  Future<List<ProductRow>> getAll() => db.select(db.products).get();

  @override
  Future<void> setImage(String productId, Uint8List jpeg) async {
    imagePuts++;
    if (imageGate != null) await imageGate!.future;
  }

  @override
  Future<bool> update(String id, ProductsCompanion patch) async {
    if (updateGate != null) await updateGate!.future;
    return true; // no PATCH: the save itself is not under test
  }

  @override
  Future<BulkDeleteResult> deleteMany(List<String> ids) async {
    deletes++;
    if (deleteGate != null) await deleteGate!.future;
    return BulkDeleteResult(ids, const {});
  }
}

void main() {
  setUpAll(() async {
    await initializeDateFormatting('th', null);
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  final photo = Uint8List.fromList(
    img.encodeJpg(img.Image(width: 64, height: 48)),
  );
  setUp(() => productPhotoPicker = () async => photo);
  tearDown(() {
    productPhotoPicker = pickProductPhotoBytes;
    productPhotoShrinker = shrinkProductPhoto;
  });

  final pick = find.byKey(const Key('product-image-pick'));
  final delete = find.byKey(const Key('product-delete'));

  Future<void> settle(WidgetTester tester, [bool Function()? done]) async {
    for (var i = 0; i < 60 && !(done?.call() ?? false); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await tester.pump();
    }
  }

  /// The form's category Row overflows a few px in the test font
  /// (pre-existing, see ipad_stock_entry_test.dart).
  void allowCategoryOverflow(WidgetTester tester) {
    final e = tester.takeException();
    if (e == null) return;
    expect(e.toString(), contains('A RenderFlex overflowed by'));
  }

  bool enabled(WidgetTester tester, Finder f) =>
      tester.widget<ButtonStyleButton>(f).onPressed != null;

  /// แก้ไขสินค้า of one product, as the owner on the API build.
  Future<void> run(
    WidgetTester tester,
    Future<void> Function(AppDatabase db, _GatedApiProducts repo) body, {
    String? imageKey,
  }) async {
    tester.view.physicalSize = const Size(1180, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory(), seedDemoData: false);
    await tester.runAsync(() async {
      await db
          .into(db.appMeta)
          .insert(
            AppMetaCompanion.insert(
              key: TenantCacheGuard.tenantKey,
              value: _tenant,
            ),
          );
      final client = ApiClient(
        baseUrl: 'https://shop.test',
        httpClient: MockClient(
          (_) async => http.Response(
            jsonEncode({'status': 'success', 'data': <Object>[]}),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          ),
        ),
      );
      final repo = _GatedApiProducts(db, client);
      final cat = (await ProductsRepository(db).getCategories()).first;
      await ProductsRepository(db).add(
        ProductsCompanion.insert(
          id: '',
          partNo: 'PIC-DEL',
          name: 'Test PIC-DEL',
          nameTH: 'ทดสอบ',
          category: cat,
          brand: '',
          price: 100,
          cost: 10,
          stock: 1,
          minStock: 1,
          imageKey: Value(imageKey),
        ),
      );
      final cubit = AuthCubit(authRepository: SignedInAs('owner'));
      await cubit.init();
      await tester.pumpWidget(
        MultiRepositoryProvider(
          providers: [
            ...repositoryProviders(db, useApiRepositories: false),
            RepositoryProvider<ProductsRepository>.value(value: repo),
            RepositoryProvider<SyncFacade>.value(
              value: FakeSyncFacade(initialStatus: SyncStatus.online),
            ),
          ],
          child: MultiBlocProvider(
            providers: [
              BlocProvider<AuthCubit>.value(value: cubit),
              BlocProvider<UiZoomCubit>(create: (_) => UiZoomCubit()),
              BlocProvider<PendingQuoteCubit>(
                create: (_) => PendingQuoteCubit(),
              ),
              BlocProvider<CartCubit>(create: (_) => CartCubit()),
            ],
            child: MaterialApp(
              builder: (context, child) => UiZoom(zoom: 1.0, child: child!),
              home: const Scaffold(body: ProductsScreen()),
            ),
          ),
        ),
      );
      await settle(tester);
      await tester.tap(find.text('Test PIC-DEL'));
      await settle(tester);
      allowCategoryOverflow(tester);
      expect(find.text('แก้ไขสินค้า'), findsOneWidget);
      expect(pick, findsOneWidget);
      expect(enabled(tester, delete), isTrue);
      await body(db, repo);
      allowCategoryOverflow(tester);
      await cubit.close();
      await db.close();
    });
  }

  testWidgets('a picture uploading: ลบ is disabled until it ends', (
    tester,
  ) async {
    await run(tester, (db, repo) async {
      repo.imageGate = Completer<void>();
      await tester.tap(pick);
      await settle(tester, () => repo.imagePuts > 0);
      expect(repo.imagePuts, 1, reason: 'the PUT is in flight');
      await tester.pump();
      expect(enabled(tester, delete), isFalse);
      // A tap anyway starts no delete.
      await tester.tap(delete, warnIfMissed: false);
      await settle(tester);
      expect(find.text('ลบสินค้า'), findsNothing);
      expect(repo.deletes, 0);

      repo.imageGate!.complete();
      await settle(tester, () => enabled(tester, delete));
      expect(enabled(tester, delete), isTrue);
    });
  });

  testWidgets('ลบ running: picking a photo is disabled', (tester) async {
    await run(tester, (db, repo) async {
      repo.deleteGate = Completer<void>();
      expect(enabled(tester, pick), isTrue);
      await tester.ensureVisible(delete);
      await tester.tap(delete);
      await settle(tester);
      await tester.tap(find.text('ตกลง'));
      await settle(tester, () => repo.deletes > 0);
      expect(repo.deletes, 1, reason: 'the delete is in flight');
      await tester.pump();
      expect(find.text('แก้ไขสินค้า'), findsOneWidget);
      expect(enabled(tester, pick), isFalse);
      await tester.tap(pick, warnIfMissed: false);
      await settle(tester);
      expect(repo.imagePuts, 0);

      repo.deleteGate!.complete();
      await settle(tester, () => find.byType(Dialog).evaluate().isEmpty);
      expect(find.byType(Dialog), findsNothing);
    });
  });

  testWidgets('removing the picture is blocked while ลบ runs and while '
      'บันทึก saves', (tester) async {
    final remove = find.byKey(const Key('product-image-remove'));
    await run(tester, imageKey: _key, (db, repo) async {
      expect(remove, findsOneWidget);
      expect(enabled(tester, remove), isTrue);

      // บันทึก in flight.
      repo.updateGate = Completer<void>();
      await tester.enterText(
        find
            .descendant(
              of: find.byType(Dialog),
              matching: find.byType(EditableText),
            )
            .at(3),
        'NGK',
      );
      final save = find.byKey(const Key('product-save'));
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pump();
      expect(enabled(tester, remove), isFalse, reason: 'while saving');
      repo.updateGate!.complete();
      await settle(tester, () => find.byType(Dialog).evaluate().isEmpty);
      expect(find.byType(Dialog), findsNothing);

      // Open it again; ลบ in flight.
      await tester.tap(find.text('Test PIC-DEL'));
      await settle(tester);
      allowCategoryOverflow(tester);
      expect(enabled(tester, remove), isTrue);
      repo.deleteGate = Completer<void>();
      await tester.ensureVisible(delete);
      await tester.tap(delete);
      await settle(tester);
      await tester.tap(find.text('ตกลง'));
      await settle(tester, () => repo.deletes > 0);
      await tester.pump();
      expect(enabled(tester, remove), isFalse, reason: 'while deleting');
      await tester.tap(remove, warnIfMissed: false);
      await settle(tester);
      expect(find.text('ลบรูปสินค้า?'), findsNothing);
      repo.deleteGate!.complete();
      await settle(tester, () => find.byType(Dialog).evaluate().isEmpty);
    });
  });
}
