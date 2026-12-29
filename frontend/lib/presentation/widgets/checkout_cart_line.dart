// CheckoutCartLine — one line of the bill: Thai name and amount on top, under it
// the English name (else the cars it fits) and the part number; then the
// quantity buttons, the unit price and ✕. With a mechanic on the bill the unit
// price is a button (price override).
// Owned by CheckoutScreen; values in, callbacks out.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/theme/app_tones.dart';
import '../../core/theme/app_type.dart';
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
    final muted = AppType.second.copyWith(color: AppTones.of(context).muted);
    final priceControl = !readOnly && (canEditPrice || item.overridden);
    final second =
        englishNameUnder(item.nameTH, item.name) ?? product?.compat ?? '';
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 18),
      padding: EdgeInsets.fromLTRB(0, 12, 0, readOnly ? 12 : 10),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: Theme.of(context).dividerColor),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      thaiNameFirst(item.nameTH, item.name),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppType.name,
                    ),
                    // Wrap: a part number that fits a line is not broken at
                    // its hyphen.
                    Wrap(
                      spacing: 10,
                      children: [
                        for (final text in [second, item.partNo ?? ''])
                          if (text.isNotEmpty)
                            Text(
                              text,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: muted,
                            ),
                      ],
                    ),
                    if (item.price == 0 && !item.overridden)
                      Text(
                        noPriceYet,
                        style: muted.copyWith(
                          fontWeight: FontWeight.w600,
                          color: AppTones.of(context).warning,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 130),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    baht(item.price * item.qty),
                    style: AppType.amount,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: readOnly ? 2 : 8),
          Row(
            children: [
              if (!readOnly) ...[_quantity(context), const SizedBox(width: 12)],
              Expanded(
                child: priceControl
                    ? _price(context)
                    : _each(
                        after: readOnly ? '  × ${item.qty}' : '',
                        style: TextStyle(
                          fontSize: 16,
                          color: AppTones.of(context).muted,
                        ),
                      ),
              ),
              if (!readOnly)
                IconButton(
                  key: Key('cart-remove-${item.productId}'),
                  tooltip: 'เอาออกจากบิล', // agent ร่าง — owner approval
                  icon: const Icon(Icons.close),
                  color: AppTones.of(context).muted,
                  onPressed: () => onQty(0),
                ),
            ],
          ),
        ],
      ),
    );
  }

  /// The unit price, with a pencil when it was changed: an icon, because the
  /// app's own fonts have no ✎ and it would be an empty box offline.
  Widget _each({String after = '', required TextStyle style}) => Text.rich(
    TextSpan(
      // owner 2026-12-29 (target-sell.png)
      text: 'ชิ้นละ ${baht(item.price)}',
      children: [
        if (item.overridden)
          const WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Padding(
              padding: EdgeInsets.only(left: 4),
              child: Icon(Icons.edit, size: 15),
            ),
          ),
        if (after.isNotEmpty) TextSpan(text: after),
      ],
    ),
    style: style,
  );

  Widget _quantity(BuildContext context) {
    // Its own Material, so the ripples show.
    return Material(
      color: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(
          color: Theme.of(context).colorScheme.outlineVariant,
          width: 1.5,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 0 removes the line, as ✕ does.
          TapTarget(
            minSize: 48,
            onTap: () => onQty(item.qty - 1),
            child: const Icon(Icons.remove, size: 24),
          ),
          // Tap the number to type a quantity (12 bolts = one entry, not 11
          // taps on +).
          Tooltip(
            message: 'แตะเพื่อพิมพ์จำนวน', // owner-ratified 2026-10-12
            child: TapTarget(
              key: Key('cart-qty-${item.productId}'),
              minSize: 48,
              onTap: () => _promptQty(context),
              child: Text('${item.qty}', style: AppType.amount),
            ),
          ),
          TapTarget(
            minSize: 48,
            onTap: () => onQty(item.qty + 1),
            child: const Icon(Icons.add, size: 24),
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
            disabledForegroundColor: tones.muted,
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: _each(
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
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
