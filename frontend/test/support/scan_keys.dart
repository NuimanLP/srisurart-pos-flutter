import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

var _clock = 0;

/// Types [text] and Enter as the platform delivers them, [gap] ms apart: the
/// key event (with a real timestamp, which `sendKeyEvent` does not give) up the
/// focus tree, then the character, or the field's Enter action, into the
/// focused text box. [intoField] false: no text box has the focus.
Future<void> typeKeys(
  WidgetTester tester,
  String text,
  int gap, {
  bool intoField = true,
}) async {
  bool handled(LogicalKeyboardKey key, String? char) {
    _clock += gap;
    final event = KeyDownEvent(
      physicalKey: PhysicalKeyboardKey.keyA,
      logicalKey: key,
      character: char,
      timeStamp: Duration(milliseconds: _clock),
    );
    final focus = FocusManager.instance.primaryFocus!;
    return [
      focus,
      ...focus.ancestors,
    ].any((n) => n.onKeyEvent?.call(n, event) == KeyEventResult.handled);
  }

  _clock += 1000; // reaching for the scanner / the keyboard
  for (final c in text.split('')) {
    if (handled(LogicalKeyboardKey(c.codeUnitAt(0)), c)) continue;
    if (!intoField) continue;
    final v = FocusManager.instance.primaryFocus!.context!
        .findAncestorStateOfType<EditableTextState>()!
        .textEditingValue
        .text;
    tester.testTextInput.updateEditingValue(
      TextEditingValue(
        text: '$v$c',
        selection: TextSelection.collapsed(offset: v.length + 1),
      ),
    );
    await tester.pump();
  }
  if (!handled(LogicalKeyboardKey.enter, null) && intoField) {
    await tester.testTextInput.receiveAction(TextInputAction.done);
  }
}
