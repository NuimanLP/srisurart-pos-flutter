// Sell-screen product card (owner 2026-12-29, contract §5): the stock block, a
// picture only when the product has one, a tap on it opens `_p.webp` and never
// adds to the cart, sold out adds nothing, and no overflow at 390 / 1280 px in
// light and dark. Harness mirrors checkout_favorites_test.dart (API read
// repositories; without [useFakeNetworkImages] flutter_test answers every
// picture with an error, which is what a lost picture is).

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:srisurart_pos/core/network/api_client.dart';
import 'package:srisurart_pos/core/theme/app_theme.dart';
import 'package:srisurart_pos/core/utils/money.dart';
import 'package:srisurart_pos/core/utils/product_image.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/favorites_repository.dart';
import 'package:srisurart_pos/data/repositories/products_repository.dart';
import 'package:srisurart_pos/data/services/tenant_cache_guard.dart';
import 'package:srisurart_pos/presentation/blocs/cart_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/pending_quote_cubit.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/screens/checkout_screen.dart';
import 'package:srisurart_pos/presentation/widgets/checkout_cart_line.dart';
import 'package:srisurart_pos/presentation/widgets/checkout_product_card.dart';
import 'package:srisurart_pos/presentation/widgets/low_stock_alert.dart';

import 'support/fake_network_images.dart';
import 'support/real_fonts.dart';

const _tenant = '0199c3a0-1111-7abc-8def-0123456789ab';
const _key = 'aaaaaaaabbbbbbbbccccccccdddddddd';
const _base = 'https://shop.test';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    // The once-per-session low-stock banner lists the sold-out product by
    // name; it is not what these tests measure.
    lowStockShownThisSession = true;
  });

  final placeholder = find.byKey(const Key('product-image-placeholder'));

  /// Pumps the sell screen. [withImage]: the first product gets [_key] and
  /// the shop's tenant is known (as after an API-build login).
  Future<void> run(
    WidgetTester tester,
    Size size,
    Future<void> Function(AppDatabase db, CartCubit cart, ProductRow first) body, {
    bool withImage = true,
    bool soldOut = false,
    bool dark = false,
    String? longName,
    ProductsRepository Function(AppDatabase db)? products,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final cart = CartCubit();
    final pq = PendingQuoteCubit();
    addTearDown(cart.close);
    addTearDown(pq.close);
    await tester.runAsync(() async {
      final first = (await ProductsRepository(db).getAll()).first;
      await (db.update(db.products)..where((t) => t.id.equals(first.id))).write(
        ProductsCompanion(
          imageKey: Value(withImage ? _key : null),
          stock: soldOut ? const Value(0) : const Value.absent(),
          name: longName == null ? const Value.absent() : Value('Premium $longName'),
          nameTH: longName == null ? const Value.absent() : Value(longName),
        ),
      );
      if (withImage) {
        await db.into(db.appMeta).insert(AppMetaCompanion.insert(
              key: TenantCacheGuard.tenantKey,
              value: _tenant,
            ));
      }
      final row = await (db.select(db.products)
            ..where((t) => t.id.equals(first.id)))
          .getSingle();
      await tester.pumpWidget(
        MultiRepositoryProvider(
          providers: repositoryProviders(db, apiClient: ApiClient(baseUrl: _base)),
          child: MultiBlocProvider(
            providers: [
              if (products != null)
                RepositoryProvider<ProductsRepository>.value(value: products(db)),
              BlocProvider<PendingQuoteCubit>.value(value: pq),
              BlocProvider<CartCubit>.value(value: cart),
            ],
            child: MaterialApp(
              theme: dark ? AppTheme.dark : AppTheme.light,
              home: const Scaffold(body: CheckoutScreen()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      await body(db, cart, row);
      expect(tester.takeException(), isNull);
    });
  }

  String? networkUrl(WidgetTester tester, Finder within) {
    final images = find.descendant(of: within, matching: find.byType(Image));
    if (images.evaluate().isEmpty) return null;
    var provider = tester.widget<Image>(images.first).image;
    if (provider is ResizeImage) provider = provider.imageProvider;
    return (provider as NetworkImage).url;
  }

  for (final size in const [Size(390, 844), Size(1280, 800)]) {
    for (final dark in const [false, true]) {
      final tag = '${size.width.toInt()}px ${dark ? 'dark' : 'light'}';
      testWidgets('no overflow: picture + long names + sold-out veil ($tag)', (
        tester,
      ) async {
        await run(
          tester,
          size,
          dark: dark,
          soldOut: true,
          longName: 'ผ้าเบรกหน้า เกรดพรีเมียม สำหรับรถกระบะ ทุกรุ่น ทุกปี ' * 3,
          (db, cart, first) async {
            final card = tester.getRect(
              find.byKey(Key('pos-card-${first.id}')),
            );
            expect(card.height, posCardExtent(TextScaler.noScaling));
            expect(
              find.descendant(
                of: find.byKey(Key('pos-card-${first.id}')),
                matching: find.text('หมด'),
              ),
              findsOneWidget,
            );
            // Overflow would have been reported as an exception (checked by run).
          },
        );
      });
    }
  }

  testWidgets('the thumbnail URL is /img/<tenant>/<key>_t.webp; preview shows _p.webp and adds nothing',
      (tester) async {
    useFakeNetworkImages();
    addTearDown(imageCache.clear);
    await run(tester, const Size(1280, 800), (db, cart, first) async {
      final cardImage = find.byKey(Key('pos-card-${first.id}'));
      expect(networkUrl(tester, cardImage), '$_base/img/$_tenant/${_key}_t.webp');

      final preview = find.byKey(Key('pos-image-preview-${first.id}'));
      final star = find.byKey(Key('fav-star-${first.id}'));
      expect(tester.getSize(star), const Size(48, 48));
      expect(tester.getRect(star).overlaps(tester.getRect(preview)), isFalse);
      final pr = tester.getRect(preview);
      expect(pr.width, greaterThanOrEqualTo(48));
      expect(pr.height, greaterThanOrEqualTo(48));
      expect(tester.getRect(cardImage).contains(pr.center), isTrue);

      await tester.tap(preview);
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      expect(cart.state, isEmpty);
      final dialog = find.byType(Dialog);
      expect(dialog, findsOneWidget);
      expect(networkUrl(tester, find.byKey(const Key('pos-image-preview'))),
          '$_base/img/$_tenant/${_key}_p.webp');
      // The card decodes at its size; the zoomable preview at the file's own.
      Image imageIn(Finder f) =>
          tester.widget<Image>(find.descendant(of: f, matching: find.byType(Image)).first);
      expect(imageIn(cardImage).image, isA<ResizeImage>());
      expect(imageIn(find.byKey(const Key('pos-image-preview'))).image, isA<NetworkImage>());
      expect(find.descendant(of: dialog, matching: find.text(first.name)),
          findsOneWidget);
      expect(find.descendant(of: dialog, matching: find.text(first.partNo)),
          findsOneWidget);
      expect(find.descendant(of: dialog, matching: find.byType(InteractiveViewer)),
          findsOneWidget);
      await tester.tap(find.text('ปิด'));
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      expect(dialog, findsNothing);
      expect(cart.state, isEmpty);

      // The card body still adds to the cart.
      await tester.tap(find.text(first.nameTH).first);
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      expect(cart.state.map((l) => l.productId), [first.id]);
    });
    stopFakeNetworkImages();
  });

  testWidgets('tenant id not known when the screen opens: tried again after the product load',
      (tester) async {
    late _LateTenantProducts repo;
    await run(
      tester,
      const Size(1280, 800),
      products: (db) => repo = _LateTenantProducts(db),
      (db, cart, first) async {
        // The first answer (screen open) was "no tenant"; the one after the
        // product load had it.
        expect(repo.calls, 2);
        final cardImage = find.byKey(Key('pos-card-${first.id}'));
        expect(networkUrl(tester, cardImage), '$_base/img/$_tenant/${_key}_t.webp');
      },
    );
  });

  // Two oils with one Thai name differ only in the English one (test copy with
  // 386 products, 2026-12-26).
  testWidgets('card and bill line show the English name under the Thai one, and a missing price', (
    tester,
  ) async {
    await tester.runAsync(loadRealFonts);
    ProductRow row(String id, String name, String nameTH, double price) => ProductRow(
      id: id,
      partNo: id,
      name: name,
      nameTH: nameTH,
      category: 'น้ำมัน',
      brand: 'Valvoline',
      price: price,
      cost: 0,
      stock: 5,
      minStock: 1,
    );
    Future<void> pump(ProductRow p) => tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: Column(
            children: [
              SizedBox(
                width: 320,
                height: posCardExtent(TextScaler.noScaling),
                child: CheckoutProductCard(
                  product: p,
                  qtyInCart: 0,
                  isFavorite: false,
                  thumbUrl: null,
                  previewUrl: null,
                  onAdd: () {},
                  onToggleFavorite: () {},
                ),
              ),
              CheckoutCartLine(
                item: CartLine(
                  productId: p.id,
                  partNo: p.partNo,
                  name: p.name,
                  nameTH: p.nameTH,
                  price: p.price,
                  originalPrice: p.price,
                  cost: p.cost,
                  qty: 1,
                ),
                product: p,
                readOnly: false,
                canEditPrice: false,
                editingPrice: false,
                onQty: (_) {},
                onEditPrice: () {},
                onCommitPrice: (_) {},
                onResetPrice: () {},
              ),
            ],
          ),
        ),
      ),
    );

    await pump(row('A', 'Valvoline SynPower 5W-30 1 L', 'น้ำมันเครื่อง Valvoline', 385));
    expect(find.textContaining('SynPower 5W-30', findRichText: true), findsNWidgets(2));
    expect(find.textContaining(noPriceYet, findRichText: true), findsNothing);

    // No Thai name: the English one is on top and not repeated.
    await pump(row('B', 'PINK-', '', 0));
    expect(find.textContaining('PINK-', findRichText: true), findsNWidgets(2));
    expect(find.textContaining(noPriceYet, findRichText: true), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a lost picture leaves no hole, and no error', (tester) async {
    await run(tester, const Size(1280, 800), (db, cart, first) async {
      // flutter_test's HttpClient answers every request with an error.
      final cardImage = find.byKey(Key('pos-card-${first.id}'));
      expect(find.descendant(of: cardImage, matching: find.byType(Image)), findsOneWidget);
      expect(find.byKey(Key('pos-image-preview-${first.id}')), findsNothing);
      expect(find.descendant(of: cardImage, matching: placeholder), findsNothing);
    });
  });

  testWidgets('no image (or the Drift build): nothing in its place, no request, no preview button',
      (tester) async {
    await run(tester, const Size(390, 844), withImage: false, (db, cart, first) async {
      final cardImage = find.byKey(Key('pos-card-${first.id}'));
      expect(find.descendant(of: cardImage, matching: placeholder), findsNothing);
      expect(find.descendant(of: cardImage, matching: find.byType(Image)), findsNothing);
      expect(find.byKey(Key('pos-image-preview-${first.id}')), findsNothing);
    });
  });

  testWidgets('sold-out picture card: star still toggles, card adds nothing',
      (tester) async {
    await run(tester, const Size(390, 844), soldOut: true, (db, cart, first) async {
      final star = find.byKey(Key('fav-star-${first.id}'));
      final sr = tester.getRect(star);
      expect(sr.width, greaterThanOrEqualTo(40));
      expect(tester.getRect(find.byKey(Key('pos-card-${first.id}'))).contains(sr.center),
          isTrue);
      await tester.tap(star);
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      expect(await FavoritesRepository(db).getFavorites(), {first.id});
      expect(cart.state, isEmpty);
      await tester.tap(find.text(first.nameTH).first, warnIfMissed: false);
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      expect(cart.state, isEmpty);
    });
  });

  testWidgets('a long price is made smaller, never cut, on the narrowest card '
      'at the largest text', (tester) async {
    await tester.runAsync(loadRealFonts);
    const price = 128500.75;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.25)),
          child: Center(
            child: SizedBox(
              width: 130,
              height: posCardExtent(const TextScaler.linear(1.25)),
              child: CheckoutProductCard(
                product: const ProductRow(
                  id: 'p1',
                  partNo: 'PN-1',
                  name: 'Engine',
                  nameTH: 'เครื่องยนต์',
                  category: 'เครื่องยนต์',
                  brand: '',
                  price: price,
                  cost: 1,
                  stock: 3,
                  minStock: 0,
                ),
                qtyInCart: 0,
                isFavorite: false,
                thumbUrl: null,
                previewUrl: null,
                onAdd: () {},
                onToggleFavorite: () {},
              ),
            ),
          ),
        ),
      ),
    );
    final text = find.textContaining(baht(price));
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(of: text, matching: find.byType(RichText)),
    );
    expect(paragraph.didExceedMaxLines, isFalse);
    final card = tester.getRect(find.byType(CheckoutProductCard));
    expect(tester.getRect(text).right, lessThanOrEqualTo(card.right - 10));
    expect(tester.getRect(text).left, greaterThan(card.left));
  });
}

/// No tenant id on the first ask (as when app_meta has none yet), then one.
class _LateTenantProducts extends ProductsRepository {
  _LateTenantProducts(super.db);

  int calls = 0;

  @override
  Future<ProductImageUrls?> getImageUrls() async =>
      ++calls == 1 ? null : const ProductImageUrls(baseUrl: _base, tenantId: _tenant);
}
