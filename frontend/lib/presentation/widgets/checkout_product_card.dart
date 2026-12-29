// CheckoutProductCard — one product on the sell screen (owner 2026-12-29,
// docs/report/new-look-2026-12-29): how many are left on the left, then its
// picture when it has one, the name, the English name or the cars it fits, the
// part number and the price; the ⭐ in the top right corner. A tap anywhere else
// adds the product. Owned by CheckoutScreen.

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../../core/theme/app_tones.dart';
import '../../core/theme/app_type.dart';
import '../../core/utils/money.dart';
import '../../data/db/database.dart';
import 'checkout_cart_line.dart'
    show englishNameUnder, noPriceYet, thaiNameFirst;
import 'low_stock_alert.dart' show StockLevel, stockLevel;
import 'product_image.dart';
import 'stock_block.dart';

/// The card's height at text scale [scale].
double posCardExtent(TextScaler scale) => 16 + scale.scale(76);

class CheckoutProductCard extends StatelessWidget {
  const CheckoutProductCard({
    super.key,
    required this.product,
    required this.qtyInCart,
    required this.isFavorite,
    required this.thumbUrl,
    required this.previewUrl,
    required this.onAdd,
    required this.onToggleFavorite,
  });

  final ProductRow product;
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
    final muted = AppTones.of(context).muted;
    return Material(
      key: Key('pos-card-${p.id}'),
      color: scheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: qtyInCart > 0
            ? BorderSide(color: scheme.primary, width: 2.5)
            : BorderSide.none,
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: stockLevel(p) == StockLevel.out ? null : onAdd,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 11, 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Column(
                    children: [
                      Expanded(child: StockBlock(p)),
                      if (qtyInCart > 0) _inBill(context),
                    ],
                  ),
                  const SizedBox(width: 10),
                  if (thumbUrl != null) _picture(context),
                  Expanded(child: _text(context)),
                ],
              ),
            ),
            // 48 px to touch, whatever the size of the star.
            Positioned(
              top: 0,
              right: 0,
              width: 48,
              height: 48,
              child: InkResponse(
                key: Key('fav-star-${p.id}'),
                radius: 24,
                onTap: onToggleFavorite,
                child: Align(
                  alignment: const Alignment(0.45, -0.45),
                  child: Icon(
                    isFavorite ? Icons.star : Icons.star_border,
                    size: 20,
                    // Quiet when off, but there to be found.
                    color: isFavorite ? scheme.primary : muted,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Under the number left, where it moves nothing of the text.
  Widget _inBill(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: Key('pos-card-in-cart-${product.id}'),
      width: MediaQuery.textScalerOf(context).scale(58),
      margin: const EdgeInsets.only(top: 3),
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
      decoration: BoxDecoration(
        color: scheme.primary,
        borderRadius: BorderRadius.circular(5),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          'ในบิล $qtyInCart', // owner 2026-12-29 (SPEC.md)
          style: TextStyle(
            color: scheme.onPrimary,
            fontSize: 13,
            height: 1.3,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }

  /// White while it loads and gone when it fails: never an empty frame.
  Widget _picture(BuildContext context) {
    const size = 76.0;
    return Image.network(
      thumbUrl!,
      key: ValueKey(thumbUrl),
      width: size,
      height: size,
      fit: BoxFit.cover,
      // Decode at the displayed size (Android/iOS; the web ignores it).
      cacheWidth: kIsWeb
          ? null
          : (size * MediaQuery.devicePixelRatioOf(context)).round(),
      gaplessPlayback: true,
      frameBuilder: (context, child, frame, sync) => Padding(
        padding: const EdgeInsets.only(right: 10),
        child: Center(
          child: Tooltip(
            message: 'ดูรูป', // agent ร่าง
            child: GestureDetector(
              key: Key('pos-image-preview-${product.id}'),
              behavior: HitTestBehavior.opaque,
              onTap: () => _showImagePreview(context, product, previewUrl!),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(7),
                child: child,
              ),
            ),
          ),
        ),
      ),
      errorBuilder: (_, _, _) => const SizedBox.shrink(),
    );
  }

  Widget _text(BuildContext context) {
    final p = product;
    final tones = AppTones.of(context);
    // Out of stock: quieter, still readable to the customer.
    final ink = stockLevel(p) == StockLevel.out ? tones.muted : null;
    final name = thaiNameFirst(p.nameTH, p.name);
    final second = englishNameUnder(p.nameTH, p.name) ?? p.compat ?? '';
    const starRoom = 24.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, box) {
              // A name longer than its line takes the second one too: the
              // whole name says more than half of it and the line under it.
              final painter = TextPainter(
                text: TextSpan(
                  text: name,
                  style: DefaultTextStyle.of(context).style.merge(AppType.name),
                ),
                textDirection: TextDirection.ltr,
                textScaler: MediaQuery.textScalerOf(context),
                maxLines: 1,
              )..layout(maxWidth: box.maxWidth - starRoom);
              final long = painter.didExceedMaxLines;
              painter.dispose();
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: starRoom),
                    child: Text(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppType.name.copyWith(color: ink),
                    ),
                  ),
                  if (!long && second.isNotEmpty)
                    Text(
                      second,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppType.second.copyWith(color: tones.muted),
                    ),
                ],
              );
            },
          ),
        ),
        LayoutBuilder(
          builder: (context, box) => Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              // Smaller rather than cut, both: part of a part number or of a
              // price is a wrong one.
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    p.partNo,
                    style: AppType.partNo.copyWith(color: ink),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: box.maxWidth * 0.6),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text.rich(
                    TextSpan(
                      text: p.price == 0 ? '$noPriceYet  ' : '',
                      style: TextStyle(fontSize: 13, color: tones.warning),
                      children: [
                        TextSpan(
                          text: baht(p.price),
                          style: TextStyle(
                            fontSize: 21,
                            height: 1.2,
                            fontWeight: FontWeight.w700,
                            color:
                                ink ?? Theme.of(context).colorScheme.onSurface,
                          ),
                        ),
                      ],
                    ),
                    maxLines: 1,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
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
