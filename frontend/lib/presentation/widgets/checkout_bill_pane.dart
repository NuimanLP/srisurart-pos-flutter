// CheckoutBillPane — the bill side of the sell screen: a navy head with who it
// is for, the lines, and pinned under them the discount, the total and the two
// buttons (park, pay). However long the bill is, only the lines scroll. While
// paying the lines are read-only and the buttons go: the payment step has its
// own. Owned by CheckoutScreen; values in, callbacks out.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tones.dart';
import '../../core/theme/app_type.dart';
import '../../core/utils/money.dart';
import '../../data/db/database.dart';
import '../blocs/cart_cubit.dart';
import 'checkout_cart_line.dart';
import 'hue_icon.dart';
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

  /// ใส่ส่วนลด was pressed for this bill.
  bool _discountOpen = false;

  @override
  void didUpdateWidget(CheckoutBillPane old) {
    super.didUpdateWidget(old);
    if (widget.lines.isEmpty || widget.paying) {
      _discountOpen = false;
    } else if (old.discount > 0) {
      // Cleared to type another one: the field must not go away.
      _discountOpen = true;
    }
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
      color: scheme.surface,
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
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
                child: w.notice,
              ),
            if (!empty) _sums(context),
          ];
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!short) head,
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
              Container(height: 2, color: scheme.primary),
              const SizedBox(height: 8),
              if (!short) ...extras,
              _total(context),
              if (!w.paying) _buttons(context),
            ],
          );
        },
      ),
    );
  }

  // ── Customer, mechanic, more ──
  Widget _head(BuildContext context) {
    final w = widget;
    final customer = w.customer;
    final mechanic = w.mechanic;
    final more = w.lines.isNotEmpty && !w.paying;
    final addCustomer = (
      'pick-customer',
      Icons.person_search,
      'เพิ่มลูกค้า', // agent ร่าง — owner approval
      w.onPickCustomer,
    );
    final addMechanic = (
      'pick-mechanic',
      Icons.build,
      'เพิ่มช่าง', // agent ร่าง — owner approval
      w.onPickMechanic,
    );
    return Material(
      color: Theme.of(context).brightness == Brightness.dark
          ? AppColors.navyDeep
          : AppColors.navy,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(18, 11, more ? 6 : 18, 11),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 8,
                    children: [
                      if (mechanic != null)
                        _party(
                          changeKey: 'mechanic-change',
                          label: [
                            'ช่าง ${mechanic.code}',
                            ?(mechanic.shopName ?? mechanic.phone),
                          ],
                          name: mechanic.nameTH ?? mechanic.name,
                          changes: [
                            (
                              'mechanic-other',
                              Icons.build,
                              'เลือกช่างคนอื่น', // agent ร่าง — owner approval
                              w.onPickMechanic,
                            ),
                            (
                              'mechanic-chip-clear',
                              Icons.person_remove_outlined,
                              'เอาช่างออก', // agent ร่าง — owner approval
                              w.onClearMechanic,
                            ),
                            if (customer == null) addCustomer,
                          ],
                        ),
                      if (customer != null)
                        _party(
                          changeKey: 'customer-change',
                          label: [
                            'ลูกค้า',
                            ?customer.phone,
                            '${customer.points} แต้ม',
                          ],
                          name: customer.nameTH,
                          changes: [
                            (
                              'customer-other',
                              Icons.person_search,
                              'เลือกลูกค้าคนอื่น', // agent ร่าง — owner approval
                              w.onPickCustomer,
                            ),
                            (
                              'customer-chip-clear',
                              Icons.person_remove_outlined,
                              'เอาลูกค้าออก', // agent ร่าง — owner approval
                              w.onClearCustomer,
                            ),
                            if (mechanic == null) addMechanic,
                          ],
                        ),
                      if (customer == null && mechanic == null)
                        Row(
                          spacing: 10,
                          children: [
                            _pick('ลูกค้า', 'pick-customer', w.onPickCustomer),
                            _pick('ช่าง', 'pick-mechanic', w.onPickMechanic),
                          ],
                        ),
                    ],
                  ),
                ),
                if (more) _more(context),
              ],
            ),
          ),
          // In sight, not in the menu: goods of a customer who comes back. An
          // empty bill lists them itself.
          if (more && w.parked.isNotEmpty)
            InkWell(
              key: const Key('parked-open'),
              onTap: _openParked,
              child: Container(
                constraints: const BoxConstraints(minHeight: 48),
                padding: const EdgeInsets.symmetric(horizontal: 18),
                decoration: const BoxDecoration(
                  border: Border(top: BorderSide(color: AppColors.navyLight)),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'บิลที่พัก (${w.parked.length})',
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                          color: AppColors.white,
                        ),
                      ),
                    ),
                    const Icon(Icons.chevron_right, color: AppColors.white),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  static const _headLine = BorderSide(color: AppColors.steelBlue, width: 1.5);

  Widget _pick(String label, String key, VoidCallback onPressed) => Flexible(
    child: OutlinedButton.icon(
      key: Key(key),
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        backgroundColor: Colors.transparent,
        foregroundColor: AppColors.white,
        side: _headLine,
        padding: const EdgeInsets.symmetric(horizontal: 14),
      ),
      icon: const Icon(Icons.add, size: 20),
      label: Text(
        label,
        maxLines: 1,
        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
      ),
    ),
  );

  Widget _party({
    required String changeKey,
    required List<String> label,
    required String name,
    required List<(String key, IconData icon, String text, VoidCallback action)>
    changes,
  }) => Row(
    spacing: 10,
    children: [
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label.where((s) => s.isNotEmpty).join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 14,
                height: 1.35,
                color: AppColors.gray300,
              ),
            ),
            Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 19,
                height: 1.35,
                fontWeight: FontWeight.w700,
                color: AppColors.white,
              ),
            ),
          ],
        ),
      ),
      PopupMenuButton<VoidCallback>(
        key: Key(changeKey),
        tooltip: '',
        onSelected: (action) => action(),
        itemBuilder: (_) => [
          for (final (key, icon, text, action) in changes)
            PopupMenuItem(
              key: Key(key),
              value: action,
              child: ListTile(
                leading: HueIcon(icon, AppColors.people),
                title: Text(text),
              ),
            ),
        ],
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            border: const Border.fromBorderSide(_headLine),
            borderRadius: BorderRadius.circular(8),
          ),
          child: const Text(
            'เปลี่ยน', // owner 2026-12-29 (target-sell.png)
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: AppColors.white,
            ),
          ),
        ),
      ),
    ],
  );

  /// What a bill needs now and then, away from the pay button.
  Widget _more(BuildContext context) => SyncStatusBuilder(
    builder: (context, _, isDegraded) => PopupMenuButton<VoidCallback>(
      key: const Key('bill-more'),
      icon: const Icon(Icons.more_horiz, color: AppColors.white),
      onSelected: (action) => action(),
      itemBuilder: (_) => [
        PopupMenuItem(
          key: const Key('bill-quote'),
          enabled: !isDegraded,
          value: widget.onQuote,
          child: const ListTile(
            leading: HueIcon(Icons.description_outlined, AppColors.papers),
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
    contentPadding: const EdgeInsets.only(left: 18, right: 4),
    title: Text(
      b.title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: AppType.name,
    ),
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(baht(b.total), style: AppType.amount),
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
        const Text(
          'ยังไม่มีสินค้า',
          style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 4),
        Text(
          'สแกนหรือเลือกสินค้าด้านซ้าย',
          style: AppType.second.copyWith(color: muted),
        ),
        const SizedBox(height: 40),
        if (w.parked.isNotEmpty) ...[
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 4),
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
                  style: TextStyle(fontSize: 17, color: color),
                ),
              ),
              Text(
                amount,
                key: key,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                  color: color,
                ),
              ),
            ],
          ),
        );
    final delta = w.mechanicDelta;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (w.discount > 0) row('ยอดรวม', baht(w.subtotal)),
          if (!w.paying && (_discountOpen || w.discount > 0))
            KeyedSubtree(key: _discountKey, child: w.discountField)
          else if (!w.paying)
            Row(
              children: [
                const Expanded(
                  child: Text('ส่วนลด', style: TextStyle(fontSize: 17)),
                ),
                TextButton(
                  key: const Key('discount-open'),
                  onPressed: () => setState(() => _discountOpen = true),
                  style: TextButton.styleFrom(
                    foregroundColor:
                        Theme.of(context).brightness == Brightness.dark
                        ? null
                        : AppColors.navyLight,
                    padding: const EdgeInsets.only(left: 24),
                    textStyle: const TextStyle(
                      fontFamily: 'Sarabun',
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  // owner 2026-12-29 (target-sell.png)
                  child: const Text('ใส่ส่วนลด'),
                ),
              ],
            )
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
      padding: EdgeInsets.fromLTRB(18, 0, 18, widget.paying ? 12 : 4),
      child: Row(
        children: [
          Text(
            'รวม $pieces ชิ้น', // owner 2026-12-29 (target-sell.png)
            style: const TextStyle(fontSize: 17),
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
                  fontSize: 42,
                  height: 1.2,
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
    // The pay button's height on the owner's picture.
    const height = 76.0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 4, 18, 18),
      child: Row(
        children: [
          OutlinedButton(
            onPressed: empty ? null : widget.onPark,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(104, height),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            child: const Text(
              'พักบิล',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: FilledButton(
              key: const Key('checkout-pay'),
              onPressed: empty || widget.checking ? null : widget.onPay,
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(height),
                padding: const EdgeInsets.symmetric(horizontal: 12),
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
                          : 'ชำระเงิน ${baht(widget.total)}',
                      style: const TextStyle(
                        fontSize: 25,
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

/// ส่วนลด: ฿ or %, the amount, and in % mode what it comes to in baht. Opened
/// empty (ใส่ส่วนลด), it takes the focus.
class CheckoutDiscountField extends StatefulWidget {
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
  State<CheckoutDiscountField> createState() => _CheckoutDiscountFieldState();
}

class _CheckoutDiscountFieldState extends State<CheckoutDiscountField> {
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    // Not autofocus: that gives way to a field that already has the focus,
    // such as the search box.
    if (widget.controller.text.isNotEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final CheckoutDiscountField(
      :controller,
      :isPercent,
      :discount,
      :onMode,
      :onChanged,
    ) = widget;
    return Row(
      children: [
        // Wraps instead of overflowing on a phone at large text.
        Expanded(
          child: Wrap(
            spacing: 8,
            children: [
              const Text('ส่วนลด', style: TextStyle(fontSize: 17)),
              if (isPercent)
                Text(
                  '= ${baht(discount)}',
                  key: const Key('discountPctBaht'),
                  style: const TextStyle(
                    fontSize: 17,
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
            focusNode: _focus,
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
