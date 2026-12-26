// CheckoutCartLine — one line of the bill: Thai name and amount on top; the
// English name, part number, unit price and the quantity buttons under them.
// With a mechanic on the bill the unit price becomes a button (price override).
// Owned by CheckoutScreen; values in, callbacks out.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/theme/app_tones.dart';
import '../../core/utils/money.dart';
import '../../data/db/database.dart';
import '../blocs/cart_cubit.dart';
import 'instant_keyboard_inset.dart';
import 'money_input_formatters.dart';
import 'tap_target.dart';
import 'scan_keys.dart';

/// The name staff read first: Thai, or the English one when there is no Thai.
String thaiNameFirst(String? nameTH, String name) =>
    (nameTH ?? '').trim().isEmpty ? name : nameTH!;

/// The English name under the Thai one, or null when it is already on top. The
/// Thai name is often the kind of part only ("น้ำมันเครื่อง Castrol 1 ลิตร"): the
/// grade and the model are in the English one.
String? englishNameUnder(String? nameTH, String name) =>
    name.trim().isEmpty || thaiNameFirst(nameTH, name).trim() == name.trim()
    ? null
    : name;

/// Shown beside a ฿0 price: it can be sold, but is most likely not priced yet.
// agent ร่าง — owner approval
const noPriceYet = 'ยังไม่ตั้งราคา';

class CheckoutCartLine extends StatelessWidget {
  const CheckoutCartLine({
    super.key,
    required this.item,
    required this.product,
    required this.readOnly,
    required this.canEditPrice,
    required this.editingPrice,
    required this.onQty,
    required this.onEditPrice,
    required this.onCommitPrice,
    required this.onResetPrice,
  });

  final CartLine item;

  /// The live product row (its stock), when it still exists.
  final ProductRow? product;

  /// While paying: quantity and price are shown, not changed.
  final bool readOnly;

  /// A mechanic is on the bill.
  final bool canEditPrice;
  final bool editingPrice;

  final ValueChanged<int> onQty;
  final VoidCallback onEditPrice;
  final ValueChanged<String> onCommitPrice;
  final VoidCallback onResetPrice;

  @override
  Widget build(BuildContext context) {
    final muted = TextStyle(fontSize: 13, color: AppTones.of(context).muted);
    final priceControl = !readOnly && (canEditPrice || item.overridden);
    final english = englishNameUnder(item.nameTH, item.name);
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: Theme.of(context).dividerColor),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  thaiNameFirst(item.nameTH, item.name),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 16,
                    height: 1.3,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 120),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    baht(item.price * item.qty),
                    style: const TextStyle(
                      fontSize: 16,
                      height: 1.3,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (english != null)
            Text(
              english,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: muted,
            ),
          if (item.price == 0 && !item.overridden)
            Text(
              noPriceYet,
              style: muted.copyWith(
                fontWeight: FontWeight.w600,
                color: AppTones.of(context).warning,
              ),
            ),
          if (priceControl && item.partNo != null)
            Text(item.partNo!, style: muted),
          Row(
            children: [
              Expanded(
                child: priceControl
                    ? _price(context)
                    : Text(
                        [
                          ?item.partNo,
                          '${baht(item.price)}${item.overridden ? ' ✎' : ''}',
                        ].join(' · '),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: muted,
                      ),
              ),
              const SizedBox(width: 8),
              if (readOnly)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    '× ${item.qty}',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                )
              else
                _quantity(context),
            ],
          ),
        ],
      ),
    );
  }

  Widget _quantity(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // Its own Material, so the ripples are not painted over by the pill.
    return Material(
      color: scheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(8),
      clipBehavior: Clip.antiAlias,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // At qty 1 the minus removes the line (setQty → 0), so it shows a
          // bin instead of a minus.
          TapTarget(
            minSize: 48,
            onTap: () => onQty(item.qty - 1),
            child: Icon(
              item.qty <= 1 ? Icons.delete_outline : Icons.remove,
              size: 22,
              color: item.qty <= 1 ? scheme.error : null,
            ),
          ),
          // Tap the number to type a quantity (12 bolts = one entry, not 11
          // taps on +).
          Tooltip(
            message: 'แตะเพื่อพิมพ์จำนวน', // owner-ratified 2026-10-12
            child: TapTarget(
              key: Key('cart-qty-${item.productId}'),
              minSize: 48,
              onTap: () => _promptQty(context),
              child: Text(
                '${item.qty}',
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 18,
                  decoration: TextDecoration.underline,
                  decorationStyle: TextDecorationStyle.dotted,
                ),
              ),
            ),
          ),
          TapTarget(
            minSize: 48,
            onTap: () => onQty(item.qty + 1),
            child: const Icon(Icons.add, size: 22),
          ),
        ],
      ),
    );
  }

  /// Type a line's quantity. The typed number goes through the same callback
  /// as the +/- buttons (stock check; 0 removes the line).
  Future<void> _promptQty(BuildContext context) async {
    final qty = await showDialog<int>(
      context: context,
      builder: (_) => ScanThrough(
        child: _QtyDialog(item: item, product: product),
      ),
    );
    if (qty != null && qty != item.qty) onQty(qty);
  }

  Widget _price(BuildContext context) {
    final tones = AppTones.of(context);
    if (editingPrice) {
      return Align(
        alignment: Alignment.centerLeft,
        child: SizedBox(
          width: 120,
          child: _PriceField(price: item.price, onCommit: onCommitPrice),
        ),
      );
    }
    final scheme = Theme.of(context).colorScheme;
    // Wrap, not Row: the pieces drop under each other in a narrow pane.
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      children: [
        OutlinedButton(
          key: Key('cart-price-${item.productId}'),
          onPressed: canEditPrice ? onEditPrice : null,
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            foregroundColor: scheme.onSurface,
            disabledForegroundColor: tones.muted,
            side: BorderSide(
              color: item.overridden ? scheme.primary : scheme.outline,
              width: item.overridden ? 2 : 1,
            ),
          ),
          child: Text(
            '${baht(item.price)}${item.overridden ? ' ✎' : ''}',
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
          ),
        ),
        if (item.overridden) ...[
          Text(
            'ปกติ ${baht(item.originalPrice)}',
            style: TextStyle(
              fontSize: 13,
              decoration: TextDecoration.lineThrough,
              color: tones.muted,
            ),
          ),
          TapTarget(
            key: Key('cart-price-reset-${item.productId}'),
            minSize: 48,
            onTap: onResetPrice,
            child: const Icon(Icons.refresh, size: 20),
          ),
        ],
      ],
    );
  }
}

class _PriceField extends StatefulWidget {
  const _PriceField({required this.price, required this.onCommit});

  final double price;
  final ValueChanged<String> onCommit;

  @override
  State<_PriceField> createState() => _PriceFieldState();
}

class _PriceFieldState extends State<_PriceField> {
  late final _ctrl = TextEditingController(text: widget.price.toString());
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    // Not autofocus: that gives way to a field that already has the focus,
    // such as the search box.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(
    controller: _ctrl,
    focusNode: _focus,
    keyboardType: const TextInputType.numberWithOptions(decimal: true),
    inputFormatters: moneyInputFormatters,
    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
    decoration: const InputDecoration(
      isDense: true,
      border: OutlineInputBorder(),
      contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 12),
    ),
    onSubmitted: widget.onCommit,
    onTapOutside: (_) => widget.onCommit(_ctrl.text),
  );
}

/// The qty-entry dialog behind a tap on a cart line's number. Pops the typed
/// quantity (null on cancel / blank).
class _QtyDialog extends StatefulWidget {
  const _QtyDialog({required this.item, required this.product});

  final CartLine item;
  final ProductRow? product;

  @override
  State<_QtyDialog> createState() => _QtyDialogState();
}

class _QtyDialogState extends State<_QtyDialog> {
  // The whole current qty starts selected, so typing replaces it — mobile
  // does not select on focus ("1" then typing 12 would read 112).
  late final _ctrl = TextEditingController(text: '${widget.item.qty}')
    ..selection = TextSelection(
      baseOffset: 0,
      extentOffset: '${widget.item.qty}'.length,
    );

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() => Navigator.pop(context, int.tryParse(_ctrl.text.trim()));

  @override
  Widget build(BuildContext context) {
    final product = widget.product;
    // iPad keyboard: scroll the field into view above it.
    return InstantKeyboardInset(
      child: AlertDialog(
        scrollable: true,
        title: Text(
          thaiNameFirst(widget.item.nameTH, widget.item.name),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        content: TextField(
          key: const Key('cart-qty-input'),
          controller: _ctrl,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [
            FilteringTextInputFormatter.digitsOnly,
            LengthLimitingTextInputFormatter(5),
          ],
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w800),
          decoration: InputDecoration(
            labelText: 'จำนวน', // owner-ratified 2026-10-12
            helperText: product == null ? null : 'คงเหลือ ${product.stock}',
            border: const OutlineInputBorder(),
          ),
          onSubmitted: (_) => _submit(),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('ยกเลิก'),
          ),
          FilledButton(onPressed: _submit, child: const Text('ตกลง')),
        ],
      ),
    );
  }
}
