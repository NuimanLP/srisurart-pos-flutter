// CheckoutBillPane — the bill side of the sell screen: customer and mechanic,
// the lines, and pinned under them the discount, the total and the two
// buttons (park, pay). However long the bill is, only the lines scroll. While
// paying the lines are read-only and the buttons go: the payment step has its
// own. Owned by CheckoutScreen; values in, callbacks out.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/theme/app_tones.dart';
import '../../core/utils/money.dart';
import '../../data/db/database.dart';
import '../blocs/cart_cubit.dart';
import 'checkout_cart_line.dart';
import 'money_input_formatters.dart';
import 'sync_status_builder.dart';

/// A parked bill as shown in the list.
typedef ParkedBill = ({ParkedSaleRow row, String title, double total});

class CheckoutBillPane extends StatefulWidget {
  const CheckoutBillPane({
    super.key,
    required this.lines,
    required this.products,
    required this.paying,
    required this.submitting,
    required this.busy,
    this.checking = false,
    required this.customer,
    required this.onPickCustomer,
    required this.onClearCustomer,
    required this.mechanic,
    required this.onPickMechanic,
    required this.onClearMechanic,
    required this.parked,
    required this.onResume,
    required this.onDeleteParked,
    required this.notice,
    required this.editingPriceId,
    required this.onQty,
    required this.onEditPrice,
    required this.onCommitPrice,
    required this.onResetPrice,
    required this.subtotal,
    required this.discount,
    required this.discountField,
    required this.mechanicDelta,
    required this.total,
    required this.onQuote,
    required this.onClear,
    required this.onPark,
    required this.onPay,
  });

  final List<CartLine> lines;
  final List<ProductRow> products;

  /// The payment step is open.
  final bool paying;

  /// The sale is being saved: nothing can be pressed.
  final bool submitting;

  /// A park or resume is running: the bill cannot be cleared.
  final bool busy;

  /// The pay button was pressed and waits for the current prices.
  final bool checking;

  final CustomerRow? customer;
  final VoidCallback onPickCustomer;
  final VoidCallback onClearCustomer;
  final MechanicRow? mechanic;
  final VoidCallback onPickMechanic;
  final VoidCallback onClearMechanic;

  final List<ParkedBill> parked;
  final ValueChanged<ParkedSaleRow> onResume;
  final ValueChanged<ParkedSaleRow> onDeleteParked;

  /// A stock or price message, over the total.
  final Widget? notice;

  final String? editingPriceId;
  final void Function(CartLine, int qty) onQty;
  final ValueChanged<CartLine> onEditPrice;
  final void Function(CartLine, String price) onCommitPrice;
  final ValueChanged<CartLine> onResetPrice;

  final double subtotal;

  /// In baht, whatever way it was typed.
  final double discount;
  final Widget discountField;
  final double mechanicDelta;
  final double total;

  final VoidCallback onQuote;
  final VoidCallback onClear;
  final VoidCallback onPark;
  final VoidCallback onPay;

  @override
  State<CheckoutBillPane> createState() => _CheckoutBillPaneState();
}

class _CheckoutBillPaneState extends State<CheckoutBillPane> {
  final _changedLine = GlobalKey();
  String? _changedId;

  // Kept across the short and the tall layout: the on-screen keyboard opens
  // for the discount, and must not take the field away from it.
  final _discountKey = GlobalKey();

  @override
  void didUpdateWidget(CheckoutBillPane old) {
    super.didUpdateWidget(old);
    // A line added or changed (a scan, a card tap) is brought into view.
    final before = {for (final l in old.lines) l.productId: l.qty};
    final changed = widget.lines
        .where((l) => before[l.productId] != l.qty)
        .firstOrNull;
    if (changed == null) return;
    _changedId = changed.productId;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final line = _changedLine.currentContext;
      if (line == null) return;
      for (final policy in const [
        ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      ]) {
        Scrollable.ensureVisible(line, alignmentPolicy: policy);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final w = widget;
    final scheme = Theme.of(context).colorScheme;
    final empty = w.lines.isEmpty;
    return Material(
      color: scheme.surfaceContainer,
      child: LayoutBuilder(
        builder: (context, box) {
          // An on-screen keyboard or whole-screen zoom leaves room for little
          // more than the total and the buttons: the rest scrolls.
          final short = box.maxHeight < 360;
          final head = IgnorePointer(
            ignoring: w.submitting,
            child: _head(context),
          );
          final extras = [
            if (w.notice != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: w.notice,
              ),
            if (!empty) _sums(context),
          ];
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!short) ...[head, const Divider(height: 1)],
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (short) head,
                      if (empty) _emptyBill(context) else ..._lines(),
                      if (short) ...extras,
                    ],
                  ),
                ),
              ),
              const Divider(height: 1),
              if (!short) ...extras,
              _total(context),
              if (!w.paying) _buttons(context),
            ],
          );
        },
      ),
    );
  }

  // ── Customer, mechanic, parked bills, more ──
  Widget _head(BuildContext context) {
    final w = widget;
    final customer = w.customer;
    final mechanic = w.mechanic;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (customer != null)
            _party(
              context,
              icon: Icons.person,
              title: customer.nameTH,
              detail: '${customer.phone ?? ''} · ${customer.points} แต้ม',
              clearKey: const Key('customer-chip-clear'),
              onClear: w.onClearCustomer,
            ),
          if (mechanic != null)
            _party(
              context,
              icon: Icons.build,
              title: '${mechanic.nameTH ?? mechanic.name} (${mechanic.code})',
              detail: mechanic.shopName ?? mechanic.phone ?? '',
              clearKey: const Key('mechanic-chip-clear'),
              onClear: w.onClearMechanic,
            ),
          Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 8,
                  children: [
                    if (customer == null)
                      _pick('ลูกค้า', 'pick-customer', w.onPickCustomer),
                    if (mechanic == null)
                      _pick('ช่าง', 'pick-mechanic', w.onPickMechanic),
                    // An empty bill lists them itself.
                    if (w.parked.isNotEmpty && w.lines.isNotEmpty && !w.paying)
                      TextButton.icon(
                        key: const Key('parked-open'),
                        onPressed: _openParked,
                        icon: const Icon(Icons.pause_circle_outline, size: 20),
                        // agent ร่าง — owner approval
                        label: Text('พัก (${w.parked.length})'),
                      ),
                  ],
                ),
              ),
              if (w.lines.isNotEmpty && !w.paying) _more(context),
            ],
          ),
        ],
      ),
    );
  }

  Widget _pick(String label, String key, VoidCallback onPressed) =>
      OutlinedButton.icon(
        key: Key(key),
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 12),
        ),
        icon: const Icon(Icons.add, size: 20),
        label: Text(label, style: const TextStyle(fontSize: 15)),
      );

  Widget _party(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String detail,
    required Key clearKey,
    required VoidCallback onClear,
  }) => Row(
    children: [
      Icon(icon, size: 22, color: AppTones.of(context).muted),
      const SizedBox(width: 10),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 16,
                height: 1.3,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (detail.isNotEmpty)
              Text(
                detail,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.3,
                  color: AppTones.of(context).muted,
                ),
              ),
          ],
        ),
      ),
      IconButton(
        key: clearKey,
        icon: const Icon(Icons.close, size: 20),
        onPressed: onClear,
      ),
    ],
  );

  /// What a bill needs now and then, away from the pay button.
  Widget _more(BuildContext context) => SyncStatusBuilder(
    builder: (context, _, isDegraded) => PopupMenuButton<VoidCallback>(
      key: const Key('bill-more'),
      icon: const Icon(Icons.more_horiz),
      onSelected: (action) => action(),
      itemBuilder: (_) => [
        PopupMenuItem(
          key: const Key('bill-quote'),
          enabled: !isDegraded,
          value: widget.onQuote,
          child: const ListTile(
            leading: Icon(Icons.description_outlined),
            title: Text('ใบเสนอราคา'),
          ),
        ),
        PopupMenuItem(
          key: const Key('cart-clear-all'),
          enabled: !widget.submitting && !widget.busy,
          value: widget.onClear,
          child: ListTile(
            leading: const Icon(Icons.delete_sweep_outlined),
            title: const Text('ล้างรายการ'),
            iconColor: Theme.of(context).colorScheme.error,
            textColor: Theme.of(context).colorScheme.error,
          ),
        ),
      ],
    ),
  );

  // ── Parked bills ──
  Future<void> _openParked() async {
    final row = await showDialog<(ParkedSaleRow, bool)>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('บิลที่พัก (${widget.parked.length})'),
        contentPadding: const EdgeInsets.symmetric(vertical: 12),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              children: [
                for (final b in widget.parked)
                  _parkedRow(
                    ctx,
                    b,
                    onResume: () => Navigator.pop(ctx, (b.row, true)),
                    onDelete: () => Navigator.pop(ctx, (b.row, false)),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('ปิด'),
          ),
        ],
      ),
    );
    if (row == null) return;
    final (bill, resume) = row;
    resume ? widget.onResume(bill) : widget.onDeleteParked(bill);
  }

  Widget _parkedRow(
    BuildContext context,
    ParkedBill b, {
    required VoidCallback onResume,
    required VoidCallback onDelete,
  }) => ListTile(
    minTileHeight: 56,
    contentPadding: const EdgeInsets.only(left: 16, right: 4),
    leading: const Icon(Icons.receipt_long),
    title: Text(
      b.title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
    ),
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          baht(b.total),
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        const SizedBox(width: 8),
        IconButton(
          tooltip: 'ลบบิลที่พัก', // owner-ratified 2026-10-12
          icon: const Icon(Icons.close, size: 20),
          onPressed: onDelete,
        ),
      ],
    ),
    onTap: onResume,
  );

  // ── Lines ──
  List<Widget> _lines() {
    final w = widget;
    return [
      for (final l in w.lines)
        KeyedSubtree(
          key: l.productId == _changedId ? _changedLine : ValueKey(l.productId),
          child: CheckoutCartLine(
            item: l,
            product: w.products.where((p) => p.id == l.productId).firstOrNull,
            readOnly: w.paying,
            canEditPrice: w.mechanic != null,
            editingPrice: w.editingPriceId == l.productId,
            onQty: (qty) => w.onQty(l, qty),
            onEditPrice: () => w.onEditPrice(l),
            onCommitPrice: (v) => w.onCommitPrice(l, v),
            onResetPrice: () => w.onResetPrice(l),
          ),
        ),
    ];
  }

  Widget _emptyBill(BuildContext context) {
    final w = widget;
    final muted = AppTones.of(context).muted;
    return Column(
      children: [
        const SizedBox(height: 40),
        Icon(Icons.shopping_cart_outlined, size: 48, color: muted),
        const SizedBox(height: 12),
        const Text(
          'ยังไม่มีสินค้า',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 4),
        Text(
          'สแกนหรือเลือกสินค้าด้านซ้าย',
          style: TextStyle(fontSize: 14, color: muted),
        ),
        const SizedBox(height: 40),
        if (w.parked.isNotEmpty) ...[
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'บิลที่พัก (${w.parked.length})',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: muted,
                ),
              ),
            ),
          ),
          for (final b in w.parked)
            _parkedRow(
              context,
              b,
              onResume: () => w.onResume(b.row),
              onDelete: () => w.onDeleteParked(b.row),
            ),
        ],
      ],
    );
  }

  // ── Discount and what changes the total ──
  Widget _sums(BuildContext context) {
    final w = widget;
    final tones = AppTones.of(context);
    Widget row(String label, String amount, {Color? color, Key? key}) =>
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(fontSize: 15, color: color ?? tones.muted),
                ),
              ),
              Text(
                amount,
                key: key,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: color,
                ),
              ),
            ],
          ),
        );
    final delta = w.mechanicDelta;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (w.discount > 0) row('ยอดรวม', baht(w.subtotal)),
          if (!w.paying)
            KeyedSubtree(key: _discountKey, child: w.discountField)
          else if (w.discount > 0)
            row('ส่วนลด', '-${baht(w.discount)}'),
          if (w.mechanic != null && delta.abs() > 0.01)
            row(
              delta > 0 ? '↑ ช่างได้ส่วนต่าง' : '↓ เครดิตช่าง (ลดราคา)',
              '${delta > 0 ? '+' : ''}${baht(delta.abs())}',
              color: delta > 0 ? tones.success : tones.warning,
            ),
        ],
      ),
    );
  }

  Widget _total(BuildContext context) {
    final pieces = widget.lines.fold<int>(0, (n, l) => n + l.qty);
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 4, 16, widget.paying ? 12 : 4),
      child: Row(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'รวมทั้งสิ้น',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
              ),
              Text(
                // agent ร่าง — owner approval
                '${widget.lines.length} รายการ · $pieces ชิ้น',
                style: TextStyle(
                  fontSize: 13,
                  color: AppTones.of(context).muted,
                ),
              ),
            ],
          ),
          const SizedBox(width: 12),
          // The number the clerk reads out: shrinks instead of overflowing.
          Expanded(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Text(
                baht(widget.total),
                key: const Key('checkout-grand-total'),
                style: const TextStyle(
                  fontSize: 34,
                  height: 1.3,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── Park, pay ──
  Widget _buttons(BuildContext context) {
    final empty = widget.lines.isEmpty;
    final touch =
        defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.android;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(8),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      child: Row(
        children: [
          OutlinedButton(
            onPressed: empty ? null : widget.onPark,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(88, 64),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              shape: shape,
            ),
            child: const Text('พักบิล', style: TextStyle(fontSize: 16)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: FilledButton(
              key: const Key('checkout-pay'),
              onPressed: empty || widget.checking ? null : widget.onPay,
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(64),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                shape: shape,
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  children: [
                    if (widget.checking) ...[
                      const SizedBox.square(
                        dimension: 22,
                        child: CircularProgressIndicator(strokeWidth: 3),
                      ),
                      const SizedBox(width: 12),
                    ],
                    Text(
                      widget.checking
                          ? 'กำลังตรวจราคา…' // agent ร่าง — owner approval
                          : 'ชำระเงิน  ${baht(widget.total)}',
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    // The shortcut, where there is a keyboard to press it on.
                    if (!touch && !empty && !widget.checking) ...[
                      const SizedBox(width: 10),
                      const Text('F9', style: TextStyle(fontSize: 13)),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// ส่วนลด: ฿ or %, the amount, and in % mode what it comes to in baht.
class CheckoutDiscountField extends StatelessWidget {
  const CheckoutDiscountField({
    super.key,
    required this.controller,
    required this.isPercent,
    required this.discount,
    required this.onMode,
    required this.onChanged,
  });

  final TextEditingController controller;
  final bool isPercent;

  /// In baht.
  final double discount;
  final ValueChanged<bool> onMode;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final muted = AppTones.of(context).muted;
    return Row(
      children: [
        // Wraps instead of overflowing on a phone at large text.
        Expanded(
          child: Wrap(
            spacing: 8,
            children: [
              Text('ส่วนลด', style: TextStyle(fontSize: 15, color: muted)),
              if (isPercent)
                Text(
                  '= ${baht(discount)}',
                  key: const Key('discountPctBaht'),
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        SegmentedButton<bool>(
          key: const Key('discountModeToggle'),
          showSelectedIcon: false,
          // 48 px tall hit area (UX review R10); horizontally compact so it
          // fits a 320 px phone.
          style: const ButtonStyle(
            visualDensity: VisualDensity(horizontal: -2),
            tapTargetSize: MaterialTapTargetSize.padded,
          ),
          segments: const [
            ButtonSegment(
              value: false,
              label: Text('฿'),
              tooltip: 'ส่วนลดเป็นบาท',
            ),
            ButtonSegment(
              value: true,
              label: Text('%'),
              tooltip: 'ส่วนลดเป็นเปอร์เซ็นต์',
            ),
          ],
          selected: {isPercent},
          onSelectionChanged: (sel) => onMode(sel.first),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: 100,
          child: TextField(
            controller: controller,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: isPercent
                ? percentInputFormatters
                : moneyInputFormatters,
            textAlign: TextAlign.right,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
            decoration: InputDecoration(
              prefixText: isPercent ? null : '฿',
              suffixText: isPercent ? '%' : null,
              isDense: true,
              hintText: '0',
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
              ),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 10,
                vertical: 12,
              ),
            ),
            onChanged: onChanged,
          ),
        ),
      ],
    );
  }
}
