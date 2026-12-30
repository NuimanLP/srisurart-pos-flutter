// CheckoutProductPane — the sell screen's products side: one box for scanning
// and searching, the category chips, and the product cards. Owned by
// CheckoutScreen, which keeps every value here, so nothing is lost while the
// payment step covers the pane.

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/router/app_router.dart';
import '../../core/theme/app_tones.dart';
import '../../core/utils/product_image.dart';
import '../../data/db/database.dart';
import '../../data/repositories/favorites_repository.dart';
import '../../domain/search/product_search.dart';
import 'barcode_scan_button.dart';
import 'category_label.dart';
import 'checkout_product_card.dart';
import 'icon_in_text.dart';
import 'instant_keyboard_inset.dart';
import 'not_loaded.dart';
import 'page_controls.dart';
import 'search_field.dart';

/// The category chip that filters nothing.
const allCategories = 'ทั้งหมด';

class CheckoutProductPane extends StatelessWidget {
  const CheckoutProductPane({
    super.key,
    required this.products,
    this.loading = false,
    this.onRetry,
    required this.index,
    required this.search,
    required this.searchFocus,
    required this.onSearchSubmitted,
    required this.onCameraScan,
    required this.categories,
    required this.category,
    required this.onCategory,
    required this.favorites,
    required this.onlyFavorites,
    required this.onOnlyFavorites,
    required this.onToggleFavorite,
    required this.imageUrls,
    required this.qtyInCart,
    required this.onAdd,
    this.notices = const [],
  });

  final List<ProductRow> products;

  /// More [products] may be on their way.
  final bool loading;

  /// Set while [products] is not the server's whole list: asks for it again.
  final VoidCallback? onRetry;
  final ProductSearchIndex index;

  final TextEditingController search;
  final FocusNode searchFocus;

  /// Enter in the box, typed by hand (a scanner's code never gets here).
  final VoidCallback onSearchSubmitted;
  final ValueChanged<String> onCameraScan;

  /// Null until loaded: no chips.
  final List<String>? categories;
  final String category;
  final ValueChanged<String> onCategory;

  final Set<String> favorites;
  final bool onlyFavorites;
  final ValueChanged<bool> onOnlyFavorites;
  final ValueChanged<String> onToggleFavorite;

  final ProductImageUrls? imageUrls;
  final Map<String, int> qtyInCart;
  final ValueChanged<ProductRow> onAdd;

  /// Shown over the cards: a message (phone: the bill, which has its own, is
  /// another tab), the low-stock line.
  final List<Widget> notices;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 12, 0),
            child: _searchBox(context),
          ),
          if (categories != null) _chips(context, categories!),
          ...notices,
          Expanded(
            // Rebuilt by the text alone: typing does not rebuild the screen.
            child: ListenableBuilder(
              listenable: search,
              builder: (context, _) => _cards(context),
            ),
          ),
        ],
      ),
    );
  }

  Widget _searchBox(BuildContext context) {
    return TextField(
      key: const Key('checkout-search'),
      controller: search,
      focusNode: searchFocus,
      autofocus: !isTouchPlatform,
      // Or closing a dialog would give it the focus, and the keyboard, back.
      onTapOutside: isTouchPlatform ? (_) => searchFocus.unfocus() : null,
      style: const TextStyle(fontSize: 19),
      decoration: searchDecoration(
        context,
        big: true,
        hint: 'สแกน หรือพิมพ์ชื่อ รหัส รุ่นรถ', // owner 2026-12-29
        icon: Icons.qr_code_scanner,
        suffix: ListenableBuilder(
          listenable: search,
          builder: (context, _) => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (search.text.isNotEmpty)
                IconButton(
                  tooltip: 'ล้างคำค้น', // agent ร่าง — owner approval
                  icon: const Icon(Icons.close),
                  onPressed: search.clear,
                ),
              BarcodeScanButton(onScanned: onCameraScan),
              const SizedBox(width: 6),
            ],
          ),
        ),
      ),
      textInputAction: TextInputAction.search,
      // Keeps the focus on Enter: the screen decides where it goes next.
      onEditingComplete: () {},
      onSubmitted: (_) => onSearchSubmitted(),
    );
  }

  Widget _chips(BuildContext context, List<String> categories) {
    final chips = [
      PageChip(
        selected: category == allCategories,
        onTap: () => onCategory(allCategories),
        child: const Text(allCategories),
      ),
      // "Starred only"; combines with the selected category.
      PageChip(
        key: const Key('pos-favorites-chip'),
        selected: onlyFavorites,
        onTap: () => onOnlyFavorites(!onlyFavorites),
        child: const Text('สินค้าโปรด'),
      ),
      for (final c in categories)
        PageChip(
          selected: category == c,
          onTap: () => onCategory(c),
          child: CategoryLabel(c, categories),
        ),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(spacing: 8, children: chips),
            ),
          ),
          const SizedBox(width: 8),
          // Not at the end of the scrolling row, where nobody would find it.
          PageChip(
            key: const Key('checkout-vehicle-search'),
            onTap: () => context.go(AppRoutes.vehicleSearch),
            child: const Text('ค้นหารุ่น'),
          ),
        ],
      ),
    );
  }

  Widget _cards(BuildContext context) {
    final shown = favoritesFirst(
      [
        for (final p in index.search(search.text))
          if (category == allCategories || p.category == category) p,
      ],
      favorites,
      onlyFavorites: onlyFavorites,
    );
    if (shown.isEmpty) {
      return loading
          ? const Center(child: CircularProgressIndicator())
          : _nothingFound(context);
    }
    return LayoutBuilder(
      builder: (context, box) => GridView.builder(
        padding: const EdgeInsets.fromLTRB(14, 0, 12, 14),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          // One on a phone and an iPad on end, two on an iPad on its side.
          crossAxisCount: (box.maxWidth ~/ 300).clamp(1, 3),
          mainAxisExtent: posCardExtent(MediaQuery.textScalerOf(context)),
          crossAxisSpacing: 8,
          mainAxisSpacing: 8,
        ),
        itemCount: shown.length,
        itemBuilder: (context, i) {
          final p = shown[i];
          return CheckoutProductCard(
            product: p,
            qtyInCart: qtyInCart[p.id] ?? 0,
            isFavorite: favorites.contains(p.id),
            thumbUrl: imageUrls?.thumb(p.imageKey),
            previewUrl: imageUrls?.preview(p.imageKey),
            onAdd: () => onAdd(p),
            onToggleFavorite: () => onToggleFavorite(p.id),
          );
        },
      ),
    );
  }

  Widget _nothingFound(BuildContext context) {
    if (onRetry case final retry? when products.isEmpty || !onlyFavorites) {
      return NotLoaded.products(none: products.isEmpty, onRetry: retry);
    }
    final muted = AppTones.of(context).muted;
    // Scrolls rather than overflows over an on-screen keyboard.
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.search_off_rounded, size: 56, color: muted),
            const SizedBox(height: 12),
            const Text(
              'ไม่พบสินค้า',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            Text.rich(
              iconInText(
                onlyFavorites && !products.any((p) => favorites.contains(p.id))
                    // เจ้าของรับรอง 2026-10-08 (PR #672)
                    ? 'แตะ ☆ บนการ์ดสินค้าเพื่อเพิ่มเป็นสินค้าโปรด'
                    : 'ลองค้นหาด้วยคำอื่น หรือเปลี่ยนหมวดหมู่',
                '☆',
                Icons.star_border,
                size: 18,
                color: muted,
              ),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: muted),
            ),
          ],
        ),
      ),
    );
  }
}
