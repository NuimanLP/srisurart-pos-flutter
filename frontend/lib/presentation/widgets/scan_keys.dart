// A barcode scanner is a keyboard that types a whole code very fast, usually
// ending with Enter, into whatever has the focus.
//
//   • [ScanDetector] tells such a burst from a person typing. It has the limits
//     of scan_guard.dart's ScanBurst, which guards one box on another screen,
//     and also knows a scan before, or without, its Enter.
//   • [ScanCatcher] listens for one on a whole screen, whatever has the focus
//     (a money box, a dialog, nothing), puts back what the field held before
//     the scan, and hands over the code.
//
// What takes the keys without being a text field (PaymentStep) says with
// [ScanUndo] how to put its value back.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'scan_guard.dart';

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
class ScanDetector {
  ScanDetector({required this.onDetected, required this.onCode});

  /// The burst is a scan: undo what its characters did.
  final VoidCallback onDetected;

  /// The scan has ended (Enter, Tab, or a pause).
  final ValueChanged<String> onCode;

  final _text = StringBuffer();
  Duration _start = Duration.zero;
  Duration _last = Duration.zero;
  bool _scanning = false;
  ScanInto _into = ScanInto.nothing;
  Timer? _timer;

  /// The current burst is a scan.
  bool get scanning => _scanning;

  bool isRunning(Duration now) =>
      _text.isNotEmpty && now - _last <= ScanBurst.pause;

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
    }
    _text.write(c);
    _last = now;
    _timer?.cancel();
    if (!_scanning) {
      final t = _text.toString();
      if ((t.length >= ScanBurst.minLength && _isFast(now, t.length - 1)) ||
          (_into == ScanInto.number &&
              (RegExp(r'^\d{8,}$').hasMatch(t) ||
                  (t.length >= 3 && RegExp(r'[^\d.,]').hasMatch(t))))) {
        _scanning = true;
        onDetected();
      }
    }
    if (_scanning) _timer = Timer(ScanBurst.pause, _end);
    return _scanning;
  }

  /// Enter or Tab went down. True when it ended a scan.
  bool terminator(Duration now) {
    if (!isRunning(now)) return false;
    final enough = _into == ScanInto.text ? ScanBurst.minLength : 2;
    if (!_scanning && _text.length >= enough && _isFast(now, _text.length)) {
      _scanning = true;
      onDetected();
    }
    final scan = _scanning;
    _end();
    return scan;
  }

  bool _isFast(Duration now, int gaps) =>
      now - _start < ScanBurst.maxAverageGap * gaps;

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

/// A widget that takes the keys into a value of its own, for a number.
mixin ScanUndo<T extends StatefulWidget> on State<T> {
  /// Puts the value back to what it is now.
  VoidCallback undoPoint();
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
  /// How to undo the current burst, for each place that got a part of it: the
  /// focus can move during a scan (the payment step closes after a save).
  final _undo = <State, VoidCallback>{};

  late final _burst = ScanDetector(
    onDetected: () => _undo.forEach((place, undo) {
      if (place.mounted) undo();
    }),
    onCode: (code) => widget.onScan(code),
  );

  static T? _focused<T extends State>() =>
      FocusManager.instance.primaryFocus?.context?.findAncestorStateOfType<T>();

  static VoidCallback _undoField(EditableTextState field) {
    final before = field.textEditingValue;
    // As an edit, not on the controller, so that onChanged hears of it.
    return () => field.userUpdateTextEditingValue(
      before,
      SelectionChangedCause.keyboard,
    );
  }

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

  /// The focus is in the text field of another form.
  bool _notOurs() =>
      _focused<EditableTextState>() != null &&
      _focused<_ScanCatcherState>() != this &&
      FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<ScanThrough>() ==
          null;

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
    final field = _focused<EditableTextState>();
    final step = _focused<ScanUndo>();
    final running = _burst.isRunning(event.timeStamp);
    if (!running) _undo.clear();
    if (field != null) {
      _undo.putIfAbsent(field, () => _undoField(field));
    } else if (step != null) {
      _undo.putIfAbsent(step, step.undoPoint);
    }
    final into =
        field?.widget.keyboardType.index == TextInputType.number.index ||
            (field == null && step != null)
        ? ScanInto.number
        : field != null
        ? ScanInto.text
        : ScanInto.nothing;
    // "handled" keeps the rest of the code out of the field, and a space in it
    // from pressing the focused button.
    return _burst.char(c, event.timeStamp, into) ||
            (c == ' ' && running && field == null)
        ? KeyEventResult.handled
        : KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
