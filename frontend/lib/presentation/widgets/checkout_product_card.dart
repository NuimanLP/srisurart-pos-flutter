// CheckoutProductCard — one product on the sell screen (owner sample
// 2026-10-10): the picture on top with the ⭐, the category and the preview
// button on it; under it the Thai name, the English one, the part number, what
// is left and the price. A tap anywhere else adds the product. Owned by
// CheckoutScreen.

import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tones.dart';
import '../../core/utils/money.dart';
import '../../data/db/database.dart';
import 'checkout_cart_line.dart'
    show englishNameUnder, noPriceYet, thaiNameFirst;
import 'low_stock_alert.dart' show StockLevel, stockLevel;
import 'product_image.dart';

/// The picture block's height; exposed for the layout tests.
const posCardImageHeight = 96.0;

/// The card's height at text scale [scale]. The text block under the picture
/// is about 122 px in Sarabun at 1.0: one line of Thai name and two of English.
double posCardExtent(TextScaler scale) =>
    posCardImageHeight + 24 + scale.scale(108);

class CheckoutProductCard extends StatelessWidget {
  const CheckoutProductCard({
    super.key,
    required this.product,
    required this.categoryColor,
    required this.qtyInCart,
    required this.isFavorite,
    required this.thumbUrl,
    required this.previewUrl,
    required this.onAdd,
    required this.onToggleFavorite,
  });

  final ProductRow product;
  final Color categoryColor;
  final int qtyInCart;
  final bool isFavorite;
  final String? thumbUrl;
  final String? previewUrl;
  final VoidCallback onAdd;
  final VoidCallback onToggleFavorite;

  @override
  Widget build(BuildContext context) {
    final p = product;
    final scheme = Theme.of(context).colorScheme;
    final outOfStock = stockLevel(p) == StockLevel.out;
    // A dark disc behind an overlay icon keeps it readable on any picture.
    final overlayDisc = Colors.black.withValues(alpha: 0.5);
    return Material(
      color: scheme.surfaceContainer,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: outOfStock ? null : onAdd,
        child: Stack(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  key: Key('pos-card-image-${p.id}'),
                  height: posCardImageHeight,
                  child: ProductImage(url: thumbUrl),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
                    child: _text(context),
                  ),
                ),
              ],
            ),
            // Category — top left of the picture, clear of the star.
            Positioned(
              top: 6,
              left: 6,
              right: 46,
              child: Align(
                alignment: Alignment.centerLeft,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainer,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // The colour is a dot, never the badge: some are orange.
                      CircleAvatar(radius: 4, backgroundColor: categoryColor),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          p.category,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            // Already in the cart: how many — bottom left of the picture,
            // clear of the preview button.
            if (qtyInCart > 0)
              Positioned(
                left: 6,
                top: posCardImageHeight - 32,
                child: Container(
                  key: Key('pos-card-in-cart-${p.id}'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.shopping_cart,
                        size: 15,
                        color: scheme.onPrimary,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '$qtyInCart',
                        style: TextStyle(
                          color: scheme.onPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            // Out of stock: a veil over the picture only, so the name and the
            // price can still be read out to the customer.
            if (outOfStock)
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                height: posCardImageHeight,
                child: ColoredBox(
                  color: scheme.surface.withValues(alpha: 0.65),
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.error,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: const Text(
                        'สินค้าหมด',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            // Favorite star — its own 48 px tap target (never the card's
            // add-to-cart); drawn after the veil so a sold-out item can be
            // starred.
            Positioned(
              top: 0,
              right: 0,
              child: _overlayButton(
                key: Key('fav-star-${p.id}'),
                icon: isFavorite ? Icons.star : Icons.star_border,
                color: isFavorite ? AppColors.warningTextOnDark : Colors.white,
                disc: overlayDisc,
                onTap: onToggleFavorite,
              ),
            ),
            // Preview, only when there is a picture.
            if (previewUrl != null)
              Positioned(
                top: posCardImageHeight - 48,
                right: 0,
                child: Tooltip(
                  message: 'ดูรูป', // agent ร่าง
                  child: _overlayButton(
                    key: Key('pos-image-preview-${p.id}'),
                    icon: Icons.zoom_in,
                    color: Colors.white,
                    disc: overlayDisc,
                    onTap: () => _showImagePreview(context, p, previewUrl!),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _text(BuildContext context) {
    final p = product;
    final tones = AppTones.of(context);
    final english = englishNameUnder(p.nameTH, p.name);
    final (String stock, Color stockColor) = switch (stockLevel(p)) {
      StockLevel.out => ('หมด', tones.danger),
      StockLevel.low => ('คงเหลือ ${p.stock} · สต็อกต่ำ', tones.warning),
      StockLevel.ok => ('คงเหลือ ${p.stock}', tones.muted),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                thaiNameFirst(p.nameTH, p.name),
                maxLines: english == null ? 2 : 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 15,
                  height: 1.3,
                ),
              ),
              // Two lines: the grade and the size are at its end.
              if (english != null)
                Text(
                  english,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.3,
                    color: tones.muted,
                  ),
                ),
            ],
          ),
        ),
        Text(
          p.partNo,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 13, height: 1.3, color: tones.muted),
        ),
        Text(
          stock,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 13,
            height: 1.3,
            fontWeight: FontWeight.w500,
            color: stockColor,
          ),
        ),
        // Smaller rather than cut: part of a price is a wrong price.
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text.rich(
            TextSpan(
              text: baht(p.price),
              children: [
                if (p.price == 0)
                  TextSpan(
                    text: '  $noPriceYet',
                    style: TextStyle(fontSize: 13, color: tones.warning),
                  ),
              ],
            ),
            maxLines: 1,
            style: const TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 20,
              height: 1.3,
            ),
          ),
        ),
      ],
    );
  }

  Widget _overlayButton({
    required Key key,
    required IconData icon,
    required Color color,
    required Color disc,
    required VoidCallback onTap,
  }) => SizedBox(
    width: 48,
    height: 48,
    child: InkResponse(
      key: key,
      radius: 24,
      onTap: onTap,
      child: Center(
        child: DecoratedBox(
          decoration: BoxDecoration(color: disc, shape: BoxShape.circle),
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Icon(icon, size: 20, color: color),
          ),
        ),
      ),
    ),
  );
}

/// The picture large (`_p.webp`), zoomable, with the name and part number.
/// Never adds to the cart.
void _showImagePreview(BuildContext context, ProductRow p, String url) {
  final muted = AppTones.of(context).muted;
  showDialog<void>(
    context: context,
    builder: (ctx) => Dialog(
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: AspectRatio(
                aspectRatio: 1,
                child: InteractiveViewer(
                  maxScale: 4,
                  child: ProductImage(
                    key: const Key('pos-image-preview'),
                    url: url,
                    fit: BoxFit.contain,
                    iconSize: 64,
                    fullResolution: true,
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Text(
                thaiNameFirst(p.nameTH, p.name),
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 18,
                ),
              ),
            ),
            if (englishNameUnder(p.nameTH, p.name) case final english?)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(english, style: TextStyle(color: muted)),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(p.partNo, style: TextStyle(color: muted)),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('ปิด'), // agent ร่าง
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
