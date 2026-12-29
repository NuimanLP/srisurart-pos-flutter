// CheckoutProductPane — the sell screen's products side: one box for scanning
// and searching, the category chips, and the product cards. Owned by
// CheckoutScreen, which keeps every value here, so nothing is lost while the
// payment step covers the pane.

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/router/app_router.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tones.dart';
import '../../core/utils/product_image.dart';
import '../../data/db/database.dart';
import '../../data/repositories/favorites_repository.dart';
import '../../domain/search/product_search.dart';
import 'barcode_scan_button.dart';
import 'checkout_product_card.dart';
import 'instant_keyboard_inset.dart';
import 'page_controls.dart';

/// The category chip that filters nothing.
const allCategories = 'ทั้งหมด';

class CheckoutProductPane extends StatelessWidget {
  const CheckoutProductPane({
    super.key,
    required this.products,
    this.loading = false,
    required this.index,
    required this.search,
    required this.searchFocus,
    required this.onSearchSubmitted,
    required this.onCameraScan,
    required this.categories,
    required this.categoryColors,
    required this.category,
    required this.onCategory,
    required this.favorites,
    required this.onlyFavorites,
    required this.onOnlyFavorites,
    required this.onToggleFavorite,
    required this.imageUrls,
    required this.qtyInCart,
    required this.onAdd,
    this.notice,
  });

  final List<ProductRow> products;

  /// More [products] may be on their way.
  final bool loading;
  final ProductSearchIndex index;

  final TextEditingController search;
  final FocusNode searchFocus;

  /// Enter in the box, typed by hand (a scanner's code never gets here).
  final VoidCallback onSearchSubmitted;
  final ValueChanged<String> onCameraScan;

  /// Null until loaded: no chips.
  final List<String>? categories;
  final Map<String, String> categoryColors;
  final String category;
  final ValueChanged<String> onCategory;

  final Set<String> favorites;
  final bool onlyFavorites;
  final ValueChanged<bool> onOnlyFavorites;
  final ValueChanged<String> onToggleFavorite;

  final ProductImageUrls? imageUrls;
  final Map<String, int> qtyInCart;
  final ValueChanged<ProductRow> onAdd;

  /// Shown over the cards (phone: the bill, which has its own, is another tab).
  final Widget? notice;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: _searchBox(context),
          ),
          if (categories != null) _chips(context, categories!),
          ?notice,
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
    final scheme = Theme.of(context).colorScheme;
    return TextField(
      key: const Key('checkout-search'),
      controller: search,
      focusNode: searchFocus,
      autofocus: !isTouchPlatform,
      // Or closing a dialog would give it the focus, and the keyboard, back.
      onTapOutside: isTouchPlatform ? (_) => searchFocus.unfocus() : null,
      style: const TextStyle(fontSize: 18),
      decoration: InputDecoration(
        // agent ร่าง — owner approval
        hintText: 'สแกน หรือค้นหา ชื่อ / รหัส / รุ่นรถ',
        hintStyle: TextStyle(fontSize: 16, color: AppTones.of(context).muted),
        filled: true,
        fillColor: scheme.surfaceContainer,
        prefixIcon: const Icon(Icons.qr_code_scanner),
        suffixIcon: ListenableBuilder(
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
            ],
          ),
        ),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
      ),
      textInputAction: TextInputAction.search,
      // Keeps the focus on Enter: the screen decides where it goes next.
      onEditingComplete: () {},
      onSubmitted: (_) => onSearchSubmitted(),
    );
  }

  Widget _chips(BuildContext context, List<String> categories) {
    Widget chip(String name) => ChoiceChip(
      label: Text(name),
      avatar: name == allCategories
          ? null
          : CircleAvatar(backgroundColor: categoryColor(categoryColors[name])),
      showCheckmark: false,
      selected: category == name,
      onSelected: (_) => onCategory(name),
      labelStyle: TextStyle(
        fontSize: 15,
        color: category == name
            ? Theme.of(context).colorScheme.onSecondaryContainer
            : null,
      ),
      materialTapTargetSize: MaterialTapTargetSize.padded,
      visualDensity: VisualDensity.standard,
    );
    final row = SizedBox(
      height: 52,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        children: [
          chip(allCategories),
          const SizedBox(width: 8),
          // "Starred only"; combines with the selected category.
          ChoiceChip(
            key: const Key('pos-favorites-chip'),
            label: Icon(
              onlyFavorites ? Icons.star : Icons.star_border,
              size: 20,
              semanticLabel: 'สินค้าโปรด', // agent ร่าง — owner approval
              color: onlyFavorites
                  ? Theme.of(context).colorScheme.onSecondaryContainer
                  : null,
            ),
            showCheckmark: false,
            selected: onlyFavorites,
            onSelected: onOnlyFavorites,
            materialTapTargetSize: MaterialTapTargetSize.padded,
            visualDensity: VisualDensity.standard,
          ),
          for (final c in categories) ...[const SizedBox(width: 8), chip(c)],
        ],
      ),
    );
    return Row(
      children: [
        Expanded(child: row),
        // Not at the end of the scrolling row, where nobody would find it.
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: PageChip(
            key: const Key('checkout-vehicle-search'),
            onTap: () => context.go(AppRoutes.vehicleSearch),
            child: const Text('ค้นหารุ่น'),
          ),
        ),
      ],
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
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 200,
        mainAxisExtent: posCardExtent(MediaQuery.textScalerOf(context)),
        crossAxisSpacing: 10,
        mainAxisSpacing: 10,
      ),
      itemCount: shown.length,
      itemBuilder: (context, i) {
        final p = shown[i];
        return CheckoutProductCard(
          product: p,
          categoryColor: categoryColor(categoryColors[p.category]),
          qtyInCart: qtyInCart[p.id] ?? 0,
          isFavorite: favorites.contains(p.id),
          thumbUrl: imageUrls?.thumb(p.imageKey),
          previewUrl: imageUrls?.preview(p.imageKey),
          onAdd: () => onAdd(p),
          onToggleFavorite: () => onToggleFavorite(p.id),
        );
      },
    );
  }

  Widget _nothingFound(BuildContext context) {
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
            Text(
              onlyFavorites && !products.any((p) => favorites.contains(p.id))
                  // เจ้าของรับรอง 2026-10-08 (PR #672)
                  ? 'แตะ ☆ บนการ์ดสินค้าเพื่อเพิ่มเป็นสินค้าโปรด'
                  : 'ลองค้นหาด้วยคำอื่น หรือเปลี่ยนหมวดหมู่',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: muted),
            ),
          ],
        ),
      ),
    );
  }
}

/// A category's own colour ("#1E4A80"), or a navy when it has none.
Color categoryColor(String? hex) {
  var h = (hex ?? '').replaceFirst('#', '');
  if (h.length == 6) h = 'FF$h';
  final v = int.tryParse(h, radix: 16);
  return v == null ? AppColors.navyLight : Color(v);
}
