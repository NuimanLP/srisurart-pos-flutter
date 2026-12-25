// Physical keys with a time on them. `tester.sendKeyEvent` stamps every event
// Duration.zero, so to PaymentStep's scanner guard everything it types is one
// instant burst: use these helpers to type like a person or like a scanner.
//
// This follows flutter_test's own KeyEventSimulator, which is still built on
// these deprecated calls.
// ignore_for_file: deprecated_member_use

import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Milliseconds between keys: a cashier and a barcode scanner.
const cashierGap = 120, scannerGap = 8;

Duration _now = Duration.zero;

/// Lets [ms] pass on the key clock and pumps a frame.
Future<void> keyPause(WidgetTester tester, int ms) async {
  _now += Duration(milliseconds: ms);
  await tester.pump(Duration(milliseconds: ms));
}

/// Presses and releases [key], then waits [gap].
Future<void> pressKey(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  String? character,
  int gap = cashierGap,
}) async {
  for (final down in [true, false]) {
    final data = KeyEventSimulator.getKeyData(
      key,
      platform: 'android',
      isDown: down,
      character: down ? character : null,
    );
    tester.binding.keyEventManager.handleKeyData(
      ui.KeyData(
        type: down ? ui.KeyEventType.down : ui.KeyEventType.up,
        physical: RawKeyEvent.fromMessage(data).physicalKey.usbHidUsage,
        logical: key.keyId,
        timeStamp: _now,
        character: down ? character : null,
        synthesized: false,
      ),
    );
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      SystemChannels.keyEvent.name,
      SystemChannels.keyEvent.codec.encodeMessage(data),
      (_) {},
    );
  }
  await keyPause(tester, gap);
}

/// Types [text]; "\n" is Enter and "<" is Backspace.
Future<void> typeKeys(
  WidgetTester tester,
  String text, {
  int gap = cashierGap,
}) async {
  for (final c in text.split('')) {
    final (key, character) = switch (c) {
      '\n' => (LogicalKeyboardKey.enter, null),
      '<' => (LogicalKeyboardKey.backspace, null),
      '.' => (LogicalKeyboardKey.period, c),
      '-' => (LogicalKeyboardKey.minus, c),
      _ => (LogicalKeyboardKey(c.toLowerCase().codeUnitAt(0)), c),
    };
    await pressKey(tester, key, character: character, gap: gap);
  }
}
