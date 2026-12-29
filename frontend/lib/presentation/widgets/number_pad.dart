// NumberPad — one number asked with big keys: the amount on top, the pad, the
// step's one orange button and at most one quiet way out. For a till in one
// hand; a keyboard types into it too, but a barcode scanner (also a keyboard)
// never leaves its digits in the amount.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/theme/app_tones.dart';
import '../../core/theme/app_type.dart';
import 'app_button.dart';
import 'scan_guard.dart';

class NumberPad extends StatefulWidget {
  const NumberPad({
    super.key,
    required this.title,
    required this.onDone,
    this.initial,
    this.money = false,
    this.count,
    this.note,
    this.error,
    this.doneLabel = 'ต่อไป',
    this.busy = false,
    this.locked = false,
    this.quietLabel,
    this.onQuiet,
    this.onScan,
  });

  final String title;
  final num? initial;

  /// ฿ in front and two decimals; else whole pieces.
  final bool money;

  /// "1 จาก 2", beside the title.
  final String? count;

  /// Under the amount.
  final String? note;
  final String? error;
  final String doneLabel;
  final bool busy;

  /// The amount cannot change any more, only be sent again.
  final bool locked;
  final String? quietLabel;
  final VoidCallback? onQuiet;
  final ValueChanged<String>? onScan;
  final ValueChanged<num> onDone;

  @override
  State<NumberPad> createState() => _NumberPadState();
}

class _NumberPadState extends State<NumberPad> {
  late String _text = switch (widget.initial) {
    null => '',
    final n when n == n.roundToDouble() => '${n.toInt()}',
    final n => '$n',
  };

  /// [_text] still is the value it opened with: the first key replaces it.
  late bool _untouched = _text.isNotEmpty;
  final _burst = ScanBurst();
  String _beforeBurst = '';

  num? get _value => num.tryParse(_text);

  void _key(String key) {
    if (widget.locked || widget.busy) return;
    final start = _untouched ? '' : _text;
    final next = switch (key) {
      '⌫' =>
        _untouched || _text.isEmpty ? '' : _text.substring(0, _text.length - 1),
      '.' when start.contains('.') => start,
      '.' => start.isEmpty ? '0.' : '$start.',
      _ when start == '0' => key,
      _ => '$start$key',
    };
    // ฿9,999,999.99 and 99,999 pieces: a longer one is a slip.
    final fits = widget.money
        ? RegExp(r'^\d{0,7}(\.\d{0,2})?$')
        : RegExp(r'^\d{0,5}$');
    if (!fits.hasMatch(next)) return;
    setState(() {
      _text = next;
      _untouched = false;
    });
  }

  void _done() {
    final value = _value;
    if (value != null && !widget.busy) widget.onDone(value);
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final before = _text;
    final scanned = _burst.add(event);
    if (scanned != null) {
      setState(() => _text = _beforeBurst);
      widget.onScan?.call(scanned);
      return KeyEventResult.handled;
    }
    if (_burst.justStarted) _beforeBurst = before;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      _done();
    } else if (key == LogicalKeyboardKey.backspace) {
      _key('⌫');
    } else if (event.character case final c?
        when RegExp(r'^\d$').hasMatch(c) || (c == '.' && widget.money)) {
      _key(c);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final tones = AppTones.of(context);
    final ink = Theme.of(context).colorScheme.onSurface;
    final whole = _text.split('.').first;
    // Thousands as they are typed; the part after the point stays as typed.
    final grouped = whole.replaceAllMapped(
      RegExp(r'\B(?=(\d{3})+$)'),
      (_) => ',',
    );
    final shown = '$grouped${_text.substring(whole.length)}';
    Widget key(String label) => Expanded(
      child: Padding(
        padding: const EdgeInsets.all(5),
        child: SizedBox.expand(
          child: Material(
            color: Theme.of(context).colorScheme.surface,
            borderRadius: BorderRadius.circular(10),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              key: Key('pad-$label'),
              canRequestFocus: false,
              onTap: () => _key(label),
              child: Center(
                child: label == '⌫'
                    ? const Icon(
                        Icons.backspace_outlined,
                        size: 28,
                        semanticLabel: 'ลบ',
                      )
                    : Text(
                        label,
                        style: const TextStyle(
                          fontSize: 30,
                          height: 1.2,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
              ),
            ),
          ),
        ),
      ),
    );
    Widget row(List<String> labels) =>
        Expanded(child: Row(children: [for (final l in labels) key(l)]));

    return Focus(
      autofocus: true,
      onKeyEvent: _onKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  widget.title,
                  style: const TextStyle(
                    fontSize: 26,
                    height: 1.35,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (widget.count case final count?)
                Text(count, style: AppType.second.copyWith(color: tones.muted)),
            ],
          ),
          Flexible(
            flex: 0,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Text(
                widget.money
                    ? '฿${shown.isEmpty ? '0' : shown}'
                    : shown.isEmpty
                    ? '0'
                    : shown,
                key: const Key('pad-amount'),
                style: TextStyle(
                  fontSize: 64,
                  height: 1.2,
                  fontWeight: FontWeight.w700,
                  color: _text.isEmpty ? tones.muted : ink,
                ),
              ),
            ),
          ),
          // Both quiet lines keep their room when empty: from one pad to the
          // next no key moves under the finger.
          Text(
            widget.note ?? '',
            textAlign: TextAlign.end,
            style: AppType.second.copyWith(color: tones.muted),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 420),
                child: Column(
                  children: [
                    row(const ['1', '2', '3']),
                    row(const ['4', '5', '6']),
                    row(const ['7', '8', '9']),
                    Expanded(
                      child: Row(
                        children: [
                          if (widget.money) key('.') else const Spacer(),
                          key('0'),
                          key('⌫'),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (widget.error case final error?)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                error,
                key: const Key('pad-error'),
                style: TextStyle(
                  color: tones.danger,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          const SizedBox(height: 12),
          AppButton(
            key: const Key('pad-done'),
            label: widget.doneLabel,
            big: true,
            busy: widget.busy,
            onPressed: _value == null ? null : _done,
          ),
          if (widget.quietLabel case final label?)
            TextButton(
              key: const Key('pad-quiet'),
              style: TextButton.styleFrom(minimumSize: const Size(64, 48)),
              onPressed: widget.busy ? null : widget.onQuiet,
              child: Text(label),
            )
          else
            const SizedBox(height: 48),
        ],
      ),
    );
  }
}
