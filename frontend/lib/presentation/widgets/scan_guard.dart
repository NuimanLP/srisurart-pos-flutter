// scan_guard.dart — keep a barcode scan out of an amount box.
//
// A USB / Bluetooth scanner is a keyboard: with the cash box focused it types
// its code there. Money formatters then drop letters and dashes, so the text
// left behind cannot tell the code any more — the raw key events can.
//
// • [ScanBurst]  — the detector alone, for a widget that handles its own keys.
// • [ScanGuard]  — wraps a text field: restores its text and reports the code.
// • [isImplausibleCash] — the second guard, at pay, for a scan that got past.

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Tells a scan from a person by speed. A run of characters is a scan when it
/// ends in Enter, has at least [minLength] characters, and took less than
/// [maxAverageGap] per key on average, Enter included. Scanners send a
/// character every 1–30 ms; the fastest typists need about 80–100 ms.
///
/// Uses the events' own timestamps, so a busy screen that handles slow typing
/// in one go does not make it look fast.
class ScanBurst {
  static const minLength = 4;
  static const maxAverageGap = Duration(milliseconds: 50);

  /// A pause this long starts a new run, so digits typed by hand before
  /// reaching for the scanner are not part of the code. Well above one late
  /// report inside a scan.
  static const pause = Duration(milliseconds: 250);

  final _chars = StringBuffer();
  Duration _start = Duration.zero;
  Duration _last = Duration.zero;

  /// True right after [add] took the first character of a run: the moment to
  /// remember the text the run may have to be undone to.
  bool get justStarted => _chars.length == 1;

  /// Feed every key event. Returns the scanned code when [event] is the Enter
  /// that ends a scan, else null.
  String? add(KeyEvent event) {
    if (event is KeyUpEvent) return null;
    final key = event.logicalKey;
    final now = event.timeStamp;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      final code = _chars.toString();
      _chars.clear();
      final isScan =
          code.length >= minLength &&
          now - _last <= pause &&
          now - _start < maxAverageGap * code.length;
      return isScan ? code : null;
    }
    if (key == LogicalKeyboardKey.shiftLeft ||
        key == LogicalKeyboardKey.shiftRight ||
        key == LogicalKeyboardKey.capsLock) {
      return null; // a scanner's own capital letters
    }
    final char = event.character;
    // A held key repeats as fast as a scanner; Backspace, arrows etc. are a
    // person's.
    if (event is KeyRepeatEvent ||
        char == null ||
        char.length != 1 ||
        char.codeUnitAt(0) < 0x20) {
      _chars.clear();
      return null;
    }
    if (_chars.isEmpty || now - _last > pause) {
      _chars.clear();
      _start = now;
    }
    _chars.write(char);
    _last = now;
    return null;
  }
}

/// Wraps the text field of [controller]. A scan into it is undone — the text
/// goes back to what it was — and its code goes to [onScan]; the scan's Enter
/// does not reach the field. Typing by hand is untouched.
class ScanGuard extends StatefulWidget {
  final TextEditingController controller;
  final ValueChanged<String> onScan;
  final Widget child;

  const ScanGuard({
    super.key,
    required this.controller,
    required this.onScan,
    required this.child,
  });

  @override
  State<ScanGuard> createState() => _ScanGuardState();
}

class _ScanGuardState extends State<ScanGuard> {
  final _burst = ScanBurst();
  TextEditingValue _before = TextEditingValue.empty;

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final code = _burst.add(event);
    if (code != null) {
      widget.controller.value = _before;
      widget.onScan(code);
      return KeyEventResult.handled;
    }
    // The key event comes before its character reaches the field.
    if (event is KeyDownEvent && _burst.justStarted) {
      _before = widget.controller.value;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: _onKey,
    child: widget.child,
  );
}

/// Cash that no customer hands over: the change would be ฿1,000 or more, so at
/// least one whole note of the largest kind (฿1,000) was not needed. Exact
/// money, the quick amounts and rounding up to any note all stay under it.
bool isImplausibleCash(double cash, double total) => cash - total >= 1000;
