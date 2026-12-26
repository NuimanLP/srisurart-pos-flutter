// A barcode scanner is a keyboard that types a whole code very fast, usually
// ending with Enter, into whatever has the focus.
//
//   • [ScanBurst] tells such a burst from a person typing.
//   • [ScanCatcher] listens for one on a whole screen, whatever has the focus
//     (a money box, a dialog, nothing), puts back what the field held before
//     the scan, and hands over the code.
//   • [ScanGuard] does the same for one amount box of a screen that has no use
//     for scans.
//
// PaymentStep has its own focus and its own amount, so it feeds a [ScanBurst]
// itself and the catcher leaves it alone.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'payment_step.dart';

/// Where the characters are going.
enum ScanInto { number, text, nothing }

/// Tells a scan from typing. Any of these is a scan:
///   • 4 or more characters less than 50 ms apart on average (a scanner takes
///     1-30 ms, a fast typist about 100);
///   • 2 or more that fast, ended by Enter or Tab, unless typed into a text box
///     (three keys rolled at once are a person's);
///   • in a box for a number: more than the 7 digits an amount can have, or 3
///     or more characters with a letter among them, without a pause.
///
/// What gets through is a code of 2-3 digits with no Enter, and into a number
/// one of up to 7 digits from a scanner slower than 50 ms a character.
class ScanBurst {
  ScanBurst({
    required this.onStart,
    required this.onDetected,
    required this.onCode,
  });

  /// The first character of a burst, before it has any effect.
  final VoidCallback onStart;

  /// The burst is a scan: undo what its characters did.
  final VoidCallback onDetected;

  /// The scan has ended (Enter, Tab, or a pause).
  final ValueChanged<String> onCode;

  /// A pause this long ends a burst.
  static const pause = Duration(milliseconds: 250);
  static const _scanGap = Duration(milliseconds: 50);

  final _text = StringBuffer();
  Duration _start = Duration.zero;
  Duration _last = Duration.zero;
  bool _scanning = false;
  ScanInto _into = ScanInto.nothing;
  Timer? _timer;

  /// The current burst is a scan.
  bool get scanning => _scanning;

  bool isRunning(Duration now) => _text.isNotEmpty && now - _last <= pause;

  void reset() {
    _timer?.cancel();
    _timer = null;
    _text.clear();
    _scanning = false;
  }

  /// A character key went down. True when it belongs to a scan. [into] counts
  /// for the first character of a burst.
  bool char(String c, Duration now, ScanInto into) {
    if (!isRunning(now)) {
      _end();
      _start = now;
      _into = into;
      onStart();
    }
    _text.write(c);
    _last = now;
    _timer?.cancel();
    if (!_scanning) {
      final t = _text.toString();
      if ((t.length >= 4 && _isFast(now, t.length - 1)) ||
          (_into == ScanInto.number &&
              (RegExp(r'^\d{8,}$').hasMatch(t) ||
                  (t.length >= 3 && RegExp(r'[^\d.,]').hasMatch(t))))) {
        _scanning = true;
        onDetected();
      }
    }
    if (_scanning) _timer = Timer(pause, _end);
    return _scanning;
  }

  /// Enter or Tab went down. True when it ended a scan.
  bool terminator(Duration now) {
    if (!isRunning(now)) return false;
    final enough = _into == ScanInto.text ? 4 : 2;
    if (!_scanning && _text.length >= enough && _isFast(now, _text.length)) {
      _scanning = true;
      onDetected();
    }
    final scan = _scanning;
    _end();
    return scan;
  }

  bool _isFast(Duration now, int gaps) => now - _start < _scanGap * gaps;

  void _end() {
    final code = _scanning ? _text.toString().trim() : '';
    reset();
    if (code.isNotEmpty) onCode(code);
  }
}

bool isScanTerminator(LogicalKeyboardKey key) =>
    key == LogicalKeyboardKey.enter ||
    key == LogicalKeyboardKey.numpadEnter ||
    key == LogicalKeyboardKey.tab;

/// The character [event] types, or null for any other key.
String? typedCharacter(KeyEvent event) {
  final keyboard = HardwareKeyboard.instance;
  final c = event.character;
  return c == null ||
          c.length != 1 ||
          c.codeUnitAt(0) < 0x20 ||
          keyboard.isControlPressed ||
          keyboard.isAltPressed ||
          keyboard.isMetaPressed
      ? null
      : c;
}

/// Wraps the amount field of [controller]. A scan into it is undone, its Enter
/// does not reach the field, and its code goes to [onScan].
class ScanGuard extends StatefulWidget {
  const ScanGuard({
    super.key,
    required this.controller,
    required this.onScan,
    required this.child,
  });

  final TextEditingController controller;
  final ValueChanged<String> onScan;
  final Widget child;

  @override
  State<ScanGuard> createState() => _ScanGuardState();
}

class _ScanGuardState extends State<ScanGuard> {
  TextEditingValue _before = TextEditingValue.empty;

  late final _burst = ScanBurst(
    onStart: () => _before = widget.controller.value,
    onDetected: () => widget.controller.value = _before,
    onCode: (code) => widget.onScan(code),
  );

  @override
  void dispose() {
    _burst.reset();
    super.dispose();
  }

  KeyEventResult _onKeyEvent(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final c = typedCharacter(event);
    final scan = isScanTerminator(event.logicalKey)
        ? _burst.terminator(event.timeStamp)
        : c != null && _burst.char(c, event.timeStamp, ScanInto.number);
    return scan ? KeyEventResult.handled : KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: _onKeyEvent,
    child: widget.child,
  );
}

/// The route on top in [navigator].
Route<Object?>? topRoute(NavigatorState navigator) {
  Route<Object?>? top;
  // Only looks: the predicate stops it before anything is popped.
  navigator.popUntil((r) {
    top = r;
    return true;
  });
  return top;
}

/// Marks a dialog of the screen under a [ScanCatcher], so that a scan into its
/// text field is still caught.
class ScanThrough extends StatelessWidget {
  const ScanThrough({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}

/// Hands every scan made on the screen of [child] to [onScan], also one made
/// over a dialog or with nothing focused. A field that was being typed in gets
/// its text back, and the scanner's Enter presses nothing.
///
/// Off while another page is on top, and for the text field of a dialog that
/// is not a [ScanThrough] (sign-in, offline PIN).
class ScanCatcher extends StatefulWidget {
  const ScanCatcher({super.key, required this.onScan, required this.child});

  final ValueChanged<String> onScan;
  final Widget child;

  @override
  State<ScanCatcher> createState() => _ScanCatcherState();
}

class _ScanCatcherState extends State<ScanCatcher> {
  EditableTextState? _field;
  TextEditingValue _before = TextEditingValue.empty;

  late final _burst = ScanBurst(
    onStart: () {
      _field = _focusedField();
      _before = _field?.textEditingValue ?? TextEditingValue.empty;
    },
    onDetected: () {
      final field = _field;
      if (field == null || !field.mounted) return;
      // As an edit, not on the controller, so that onChanged hears of it.
      field.userUpdateTextEditingValue(_before, SelectionChangedCause.keyboard);
    },
    onCode: (code) => widget.onScan(code),
  );

  static EditableTextState? _focusedField() => FocusManager
      .instance
      .primaryFocus
      ?.context
      ?.findAncestorStateOfType<EditableTextState>();

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addEarlyKeyEventHandler(_onKeyEvent);
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_onKeyEvent);
    _burst.reset();
    super.dispose();
  }

  bool _pageOnTop() {
    BuildContext here = context;
    while (true) {
      final navigator = here.findAncestorStateOfType<NavigatorState>();
      if (navigator == null) return false;
      final top = topRoute(navigator);
      if (top is! PopupRoute && top != ModalRoute.of(here)) return true;
      here = navigator.context;
    }
  }

  /// The focus is somewhere that takes its own keys.
  bool _notOurs() {
    final focus = FocusManager.instance.primaryFocus?.context;
    if (focus?.findAncestorWidgetOfExactType<PaymentStep>() != null) {
      return true;
    }
    return _focusedField() != null &&
        focus!.findAncestorStateOfType<_ScanCatcherState>() != this &&
        focus.findAncestorWidgetOfExactType<ScanThrough>() == null;
  }

  KeyEventResult _onKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent || _notOurs() || _pageOnTop()) {
      return KeyEventResult.ignored;
    }
    if (isScanTerminator(event.logicalKey)) {
      return _burst.terminator(event.timeStamp)
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    final c = typedCharacter(event);
    if (c == null) return KeyEventResult.ignored;
    final keyboard = _focusedField()?.widget.keyboardType;
    final into = keyboard == null
        ? ScanInto.nothing
        : keyboard.index == TextInputType.number.index
        ? ScanInto.number
        : ScanInto.text;
    // "handled" keeps the rest of the code out of the field.
    return _burst.char(c, event.timeStamp, into)
        ? KeyEventResult.handled
        : KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
