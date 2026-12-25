// PaymentStep — the second step of a sale: how the customer pays, how much was
// received, the change, and one button that says what it will record.
//
// Values in, callbacks out: no repository, no cart. The caller keeps the
// method, the cash text and the accounts, and still owns every sale rule
// (over-limit consent, device role, idempotency). What is decided here is only
// what can be read off the values: too little cash, or credit with no mechanic,
// leaves the confirm button disabled with the reason written on it.
//
// A physical keyboard types into the cash amount too (digits, numpad, ".",
// Backspace). Enter never confirms, and a barcode scanner, which is a keyboard
// that types very fast, does not change the amount: its code goes to
// [PaymentStep.onScan], or without one a notice says it was not counted. F9
// presses the confirm button.
//
// The confirm button is pinned under a scrolling body, so it is always on
// screen; at the iPad sizes nothing needs scrolling at all.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../core/theme/app_tones.dart';
import '../../core/utils/money.dart';
import '../../data/db/database.dart';
import 'qr_payment_panel.dart';
import 'scan_keys.dart';

/// Cash that no customer hands over: the change would be ฿1,000 or more, so at
/// least one whole note of the largest kind (฿1,000) was not needed. Exact
/// money, the quick amounts and rounding up to any note all stay under it.
bool isImplausibleCash(double cash, double total) => cash - total >= 1000;

/// The payment methods. [label] is the text shown and also the exact value
/// stored in `SaleInput.paymentMethod` — do not reword.
enum PaymentMethod {
  cash('เงินสด', Icons.payments_outlined),
  qr('โอน/QR', Icons.qr_code),
  credit('เครดิตช่าง', Icons.credit_score);

  const PaymentMethod(this.label, this.icon);
  final String label;
  final IconData icon;

  /// The method stored as [label]; an unknown or missing value is cash, as in
  /// a parked bill without one.
  static PaymentMethod fromLabel(String? label) =>
      values.where((m) => m.label == label).firstOrNull ?? cash;
}

/// Change for [cashText] against [total], to the satang: negative = still
/// short. Use this for the sale guard too, so the button and the guard can
/// never disagree over a rounding crumb.
double cashChange(double total, String cashText) =>
    round2((double.tryParse(cashText) ?? 0) - total);

/// Amounts a customer is likely to hand over above [total]: the next ฿100, the
/// next ฿500 and the next ฿1,000 (the exact amount has its own button).
List<int> quickCashAmounts(double total) => {
  (total / 100).ceil() * 100,
  (total / 500).ceil() * 500,
  (total / 1000).ceil() * 1000,
}.where((v) => v > total).toList()..sort();

/// [v] as cash text: "205", "205.50".
String cashAmountText(num v) {
  final r = round2(v);
  return r == r.truncateToDouble() ? '${r.toInt()}' : r.toStringAsFixed(2);
}

/// The keypad's backspace key.
const cashKeyBackspace = '⌫';

final _cashText = RegExp(r'^\d{1,7}(\.\d{0,2})?$');

/// [text] after pressing [key] (a digit, "." or [cashKeyBackspace]). A press
/// that would not leave an amount with at most 2 decimals is ignored.
String pressCashKey(String text, String key) {
  if (key == cashKeyBackspace) {
    return text.isEmpty ? text : text.substring(0, text.length - 1);
  }
  final next = key == '.' && text.isEmpty
      ? '0.'
      : text == '0' && key != '.'
      ? key
      : text + key;
  return _cashText.hasMatch(next) ? next : text;
}

class PaymentStep extends StatefulWidget {
  const PaymentStep({
    super.key,
    required this.total,
    required this.method,
    required this.onMethodChanged,
    required this.cashText,
    required this.onCashChanged,
    required this.onConfirm,
    required this.onBack,
    this.mechanic,
    this.accounts = const [],
    this.selectedAccount,
    this.onAccountSelected,
    this.submitting = false,
    this.onScan,
  });

  /// What the customer pays, after discount.
  final double total;

  final PaymentMethod method;
  final ValueChanged<PaymentMethod> onMethodChanged;

  /// Cash received as typed: "", "300", "205.5".
  final String cashText;
  final ValueChanged<String> onCashChanged;

  /// The bill's mechanic. Null: credit is shown but cannot be chosen.
  final MechanicRow? mechanic;

  /// QR accounts and the one the bill records. None set up is allowed: the
  /// sale is then recorded as a transfer with no account.
  final List<PaymentAccountRow> accounts;
  final PaymentAccountRow? selectedAccount;
  final ValueChanged<PaymentAccountRow>? onAccountSelected;

  /// Records the sale. Null disables the button. An over-limit credit bill
  /// still calls it: asking for consent is the caller's job. The step ignores
  /// further presses until the future completes, so it must complete when the
  /// sale is saved, cancelled or refused.
  final Future<void> Function()? onConfirm;

  /// Back to the cart. Nothing is lost: the caller holds the values.
  final VoidCallback onBack;

  /// The sale is being saved: nothing can be pressed.
  final bool submitting;

  /// A barcode was scanned, with any method chosen, also while [submitting].
  /// The caller must add the item or say why not.
  final ValueChanged<String>? onScan;

  @override
  State<PaymentStep> createState() => _PaymentStepState();
}

class _PaymentStepState extends State<PaymentStep> {
  /// The cash text as of the last press. Presses build on this, not on
  /// `widget.cashText`, which only catches up at the next frame.
  late String _text = widget.cashText;

  /// The amount shown came from a banknote button (or was there when the step
  /// opened): the next digit starts a new amount instead of making ฿300 ฿3,005.
  bool _replaceOnKey = true;

  /// [PaymentStep.onConfirm] has not completed yet.
  bool _confirming = false;

  bool get _locked => widget.submitting || _confirming;

  /// The confirm button can be pressed.
  bool get _ready =>
      !widget.submitting &&
      widget.onConfirm != null &&
      switch (widget.method) {
        PaymentMethod.cash => cashChange(widget.total, widget.cashText) >= 0,
        PaymentMethod.qr => true,
        PaymentMethod.credit => widget.mechanic != null,
      };

  final _focus = FocusNode(debugLabel: 'PaymentStep');

  @override
  void initState() {
    super.initState();
    // Not autofocus: that gives way to a field that already has the focus,
    // such as the checkout's scan box.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void didUpdateWidget(PaymentStep old) {
    super.didUpdateWidget(old);
    if (_text != widget.cashText) {
      _text = widget.cashText;
      _replaceOnKey = true;
    }
  }

  @override
  void dispose() {
    _burst.reset();
    _focus.dispose();
    super.dispose();
  }

  void _setText(String text) {
    if (text == _text) return;
    _text = text;
    widget.onCashChanged(text);
  }

  void _quick(num v) {
    _hideScanNotice();
    _replaceOnKey = true;
    _setText(cashAmountText(v));
  }

  void _tapKey(String key) {
    _hideScanNotice();
    _press(key);
  }

  void _press(String key) {
    final from = _replaceOnKey ? '' : _text;
    _replaceOnKey = false;
    _setText(pressCashKey(from, key));
  }

  Future<void> _submit() async {
    // Also skipped when a key was pressed in this same frame: the button then
    // still shows the amount before it.
    if (_confirming || _text != widget.cashText) return;
    setState(() => _confirming = true);
    try {
      await widget.onConfirm!();
    } finally {
      if (mounted) setState(() => _confirming = false);
    }
  }

  // ── Physical keyboard ──
  //
  // A scan puts the amount back to what it was before its first character.
  // What [ScanBurst] lets through as an amount is on screen, and only a press
  // of the confirm button records it.

  String _textBefore = '';
  bool _replaceBefore = true;

  late final _burst = ScanBurst(
    onStart: () {
      _hideScanNotice();
      _textBefore = _text;
      _replaceBefore = _replaceOnKey;
    },
    onDetected: () {
      _setText(_textBefore);
      _replaceOnKey = _replaceBefore;
      if (widget.onScan == null) setState(() => _scanNotice = true);
    },
    onCode: (code) => widget.onScan?.call(code),
  );

  /// Shown until the next key that counts.
  bool _scanNotice = false;

  void _hideScanNotice() {
    _burst.reset();
    if (_scanNotice) setState(() => _scanNotice = false);
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    final down = event is KeyDownEvent;
    // Swallowed here, below the app's shortcuts, so that Enter does not press
    // a focused button either. Tab still moves the focus, unless it ends a scan.
    if (isScanTerminator(key)) {
      final scan = down && _burst.terminator(event.timeStamp);
      return scan || key != LogicalKeyboardKey.tab
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.f9) {
      if (down && _ready) _submit();
      return KeyEventResult.handled;
    }
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final cash = widget.method == PaymentMethod.cash;
    if (key == LogicalKeyboardKey.backspace) {
      if (!cash) return KeyEventResult.ignored;
      if (!_locked) _tapKey(cashKeyBackspace);
      return KeyEventResult.handled;
    }
    final char = typedCharacter(event);
    if (char == null) return KeyEventResult.ignored;
    // On its own a space presses the focused button; inside a scan it does not.
    if (char == ' ' && !_burst.isRunning(event.timeStamp)) {
      return KeyEventResult.ignored;
    }
    if (down &&
        !_burst.char(char, event.timeStamp, ScanInto.number) &&
        cash &&
        !_locked &&
        RegExp(r'^[\d.]$').hasMatch(char)) {
      _press(char);
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: _focus,
      onKeyEvent: _onKeyEvent,
      // A touch anywhere here takes the keyboard back from another field.
      child: Listener(
        onPointerDown: (_) => _focus.requestFocus(),
        child: _body(context),
      ),
    );
  }

  Widget _body(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        // Whole-screen zoom leaves about 320 px of height.
        final compact = box.maxHeight < 520;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _header(context, compact),
            Expanded(
              child: IgnorePointer(
                ignoring: _locked,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _methods(context),
                      const SizedBox(height: 12),
                      switch (widget.method) {
                        PaymentMethod.cash => _cash(context),
                        PaymentMethod.qr => QrPaymentPanel(
                          accounts: widget.accounts,
                          selected: widget.selectedAccount,
                          total: widget.total,
                          onSelect: (a) => widget.onAccountSelected?.call(a),
                        ),
                        PaymentMethod.credit => _credit(context),
                      },
                    ],
                  ),
                ),
              ),
            ),
            _confirm(context, compact),
          ],
        );
      },
    );
  }

  Widget _header(BuildContext context, bool compact) => Padding(
    padding: const EdgeInsets.fromLTRB(8, 8, 16, 8),
    child: Row(
      children: [
        TextButton.icon(
          key: const Key('payment-back'),
          onPressed: _locked ? null : widget.onBack,
          icon: const Icon(Icons.arrow_back),
          label: const Text('กลับ'), // agent ร่าง — owner approval
        ),
        const SizedBox(width: 8),
        Expanded(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerRight,
            child: Row(
              children: [
                Text(
                  'ยอดชำระ', // agent ร่าง — owner approval
                  style: TextStyle(
                    fontSize: 16,
                    color: AppTones.of(context).muted,
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  baht(widget.total),
                  key: const Key('payment-total'),
                  style: TextStyle(
                    fontSize: compact ? 28 : 44,
                    height: 1.2,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );

  // ── Method ──
  Widget _methods(BuildContext context) => Row(
    children: [
      for (final m in PaymentMethod.values) ...[
        if (m.index > 0) const SizedBox(width: 8),
        Expanded(child: _methodButton(context, m)),
      ],
    ],
  );

  Widget _methodButton(BuildContext context, PaymentMethod m) {
    final scheme = Theme.of(context).colorScheme;
    final active = widget.method == m;
    final enabled = m != PaymentMethod.credit || widget.mechanic != null;
    // Navy, not orange: orange is the confirm button.
    final fg = active
        ? scheme.onPrimary
        : enabled
        ? scheme.onSurface
        : AppTones.of(context).muted;
    return Semantics(
      button: true,
      selected: active,
      enabled: enabled,
      child: Material(
        key: ValueKey('pay-method-${m.name}'),
        color: active ? scheme.primary : scheme.surfaceContainer,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: active ? scheme.primary : scheme.outline),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: enabled ? () => widget.onMethodChanged(m) : null,
          child: ConstrainedBox(
            // Room for the third line, so choosing a mechanic moves nothing.
            constraints: const BoxConstraints(minHeight: 72),
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    m == PaymentMethod.credit && _overLimit
                        ? Icons.warning_amber_rounded
                        : m.icon,
                    size: 22,
                    color: fg,
                  ),
                  Text(
                    m.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: fg,
                    ),
                  ),
                  if (!enabled)
                    Text(
                      _pickMechanic,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 13, color: fg),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  static const _pickMechanic = 'เลือกช่างก่อน'; // agent ร่าง — owner approval

  // ── Cash ──
  Widget _cash(BuildContext context) {
    const gap = SizedBox(width: 8, height: 8);
    const rows = [
      ['7', '8', '9'],
      ['4', '5', '6'],
      ['1', '2', '3'],
      ['.', '0', cashKeyBackspace],
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _readout(context),
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              flex: 2,
              child: Column(
                children: [
                  _PadKey(
                    key: const Key('cash-exact'),
                    // agent ร่าง — owner approval
                    label: 'พอดี ${baht(widget.total)}',
                    fontSize: 18,
                    onTap: () => _quick(widget.total),
                  ),
                  for (final v in quickCashAmounts(widget.total)) ...[
                    gap,
                    _PadKey(
                      key: ValueKey('cash-note-$v'),
                      label: baht(v),
                      fontSize: 20,
                      onTap: () => _quick(v),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              flex: 5,
              child: Column(
                children: [
                  for (final (i, row) in rows.indexed) ...[
                    if (i > 0) gap,
                    Row(
                      children: [
                        for (final (j, k) in row.indexed) ...[
                          if (j > 0) gap,
                          Expanded(
                            child: _PadKey(
                              key: ValueKey('cash-key-$k'),
                              label: k,
                              icon: k == cashKeyBackspace
                                  ? Icons.backspace_outlined
                                  : null,
                              onTap: () => _tapKey(k),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
      ],
    );
  }

  Widget _readout(BuildContext context) {
    final tones = AppTones.of(context);
    final scheme = Theme.of(context).colorScheme;
    final empty = widget.cashText.isEmpty;
    final change = cashChange(widget.total, widget.cashText);
    final short = change < 0;
    // Nothing entered yet is not a mistake, so it is not red.
    final tone = !short
        ? tones.success
        : empty
        ? tones.muted
        : tones.danger;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.outline),
      ),
      child: Column(
        children: [
          _amountRow(
            'รับเงิน',
            // In place of the label, so the keypad below does not move.
            notice: _scanNotice
                ? 'สแกนบาร์โค้ด ไม่นับเป็นเงิน' // agent ร่าง — owner approval
                : null,
            _grouped(widget.cashText),
            key: const Key('cash-received'),
            color: empty ? tones.muted : scheme.onSurface,
            size: 28,
          ),
          _amountRow(
            short ? 'ยังขาด' : 'เงินทอน',
            baht(change.abs()),
            key: Key(short ? 'cash-short' : 'cash-change'),
            color: tone,
            size: 44,
          ),
        ],
      ),
    );
  }

  Widget _amountRow(
    String label,
    String amount, {
    required Key key,
    required Color color,
    required double size,
    String? notice,
  }) => Row(
    children: [
      Text(
        notice ?? label,
        style: TextStyle(
          fontSize: notice == null ? 18 : 14,
          fontWeight: FontWeight.w600,
          color: notice == null ? color : AppTones.of(context).danger,
        ),
      ),
      const SizedBox(width: 12),
      Expanded(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerRight,
          child: Text(
            amount,
            key: key,
            style: TextStyle(
              fontSize: size,
              height: 1.25,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ),
      ),
    ],
  );

  /// The typed text with thousands separators, exactly as far as it was typed
  /// ("1000." stays "฿1,000.").
  static String _grouped(String text) {
    if (text.isEmpty) return '฿0';
    final dot = text.indexOf('.');
    final whole = dot < 0 ? text : text.substring(0, dot);
    return '฿${NumberFormat('#,##0').format(int.tryParse(whole) ?? 0)}'
        '${dot < 0 ? '' : text.substring(dot)}';
  }

  // ── Credit ──
  double get _balanceAfter =>
      (widget.mechanic?.creditBalance ?? 0) + widget.total;

  bool get _overLimit =>
      widget.mechanic != null && _balanceAfter > widget.mechanic!.creditLimit;

  Widget _credit(BuildContext context) {
    final m = widget.mechanic;
    if (m == null) return const SizedBox.shrink();
    final tones = AppTones.of(context);
    final scheme = Theme.of(context).colorScheme;
    Widget row(String l, String r) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(child: Text(l, style: const TextStyle(fontSize: 16))),
          Text(r, style: const TextStyle(fontSize: 18)),
        ],
      ),
    );
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            m.nameTH ?? m.name,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          row('ยอดค้างเดิม', baht(m.creditBalance)),
          row('+ บิลนี้', baht(widget.total)),
          const Divider(),
          _amountRow(
            'ยอดค้างหลังบิลนี้',
            baht(_balanceAfter),
            key: const Key('credit-after'),
            color: _overLimit ? tones.danger : tones.warning,
            size: 32,
          ),
          const SizedBox(height: 4),
          Text(
            'วงเงิน ${baht(m.creditLimit)}',
            style: TextStyle(fontSize: 16, color: tones.muted),
          ),
          if (_overLimit)
            Text(
              '⚠ เกินวงเงินเครดิต!',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: tones.danger,
              ),
            ),
        ],
      ),
    );
  }

  // ── Confirm ──
  Widget _confirm(BuildContext context, bool compact) {
    final total = baht(widget.total);
    final change = cashChange(widget.total, widget.cashText);
    // agent ร่าง — owner approval (the new strings below)
    final label = switch (widget.method) {
      _ when widget.submitting => 'กำลังบันทึก…',
      PaymentMethod.cash when change < 0 => 'ยังขาด ${baht(-change)}',
      PaymentMethod.cash when change > 0 =>
        'รับเงินสด $total · ทอน ${baht(change)}',
      PaymentMethod.cash => 'รับเงินสด $total',
      PaymentMethod.qr => 'ได้รับเงินโอนแล้ว $total',
      PaymentMethod.credit when widget.mechanic == null => _pickMechanic,
      PaymentMethod.credit => 'ลงเครดิตช่าง $total',
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: FilledButton(
        key: const Key('payment-confirm'),
        onPressed: _ready ? _submit : null,
        style: FilledButton.styleFrom(
          minimumSize: Size.fromHeight(compact ? 52 : 72),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            label,
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
          ),
        ),
      ),
    );
  }
}

/// One key of the pad, or one banknote button.
class _PadKey extends StatelessWidget {
  const _PadKey({
    super.key,
    required this.label,
    required this.onTap,
    this.icon,
    this.fontSize = 26,
  });

  final String label;
  final IconData? icon;
  final double fontSize;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainer,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: scheme.outline),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          height: 64,
          width: double.infinity,
          child: Center(
            child: icon != null
                // agent ร่าง — owner approval (screen readers only)
                ? Icon(icon, size: 28, semanticLabel: 'ลบตัวเลข')
                : Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        label,
                        style: TextStyle(
                          fontSize: fontSize,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
