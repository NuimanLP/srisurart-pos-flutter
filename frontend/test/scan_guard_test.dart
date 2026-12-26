// ScanBurst: a USB scanner is a keyboard. What tells it from a person is speed,
// read from the key events' own timestamps.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:srisurart_pos/presentation/widgets/scan_guard.dart';

const _p = PhysicalKeyboardKey.keyA; // the detector never reads it

/// Types [text] with [gap] ms between keys from [at], then Enter; returns what
/// the detector says at Enter.
String? type(ScanBurst burst, String text, int gap, {int at = 0, int? enter}) {
  var t = at;
  for (final c in text.split('')) {
    burst.add(
      KeyDownEvent(
        physicalKey: _p,
        logicalKey: LogicalKeyboardKey(c.codeUnitAt(0)),
        character: c,
        timeStamp: Duration(milliseconds: t),
      ),
    );
    t += gap;
  }
  return burst.add(
    KeyDownEvent(
      physicalKey: PhysicalKeyboardKey.enter,
      logicalKey: LogicalKeyboardKey.enter,
      timeStamp: Duration(milliseconds: t - gap + (enter ?? gap)),
    ),
  );
}

void main() {
  test('a scanner burst ending in Enter is a scan', () {
    for (final gap in [0, 2, 15, 30, 45]) {
      expect(type(ScanBurst(), '8851234567890', gap), '8851234567890');
      expect(type(ScanBurst(), '04465-0K240', gap), '04465-0K240');
    }
  });

  test('one slow report inside a scan does not split it', () {
    expect(type(ScanBurst(), '8851234567890', 10, enter: 200), '8851234567890');
  });

  test('a person is not a scanner: normal, numpad and very fast typing', () {
    for (final gap in [60, 80, 120, 200, 400]) {
      for (final amount in ['20', '500', '1000', '16000', '100000']) {
        expect(type(ScanBurst(), amount, gap), isNull, reason: '$amount/$gap');
      }
    }
  });

  test('three keys rolled at once are not a scan', () {
    expect(type(ScanBurst(), '500', 20), isNull);
  });

  test('a held key repeats fast but is not a scan', () {
    final burst = ScanBurst();
    KeyEvent zero(int ms, {bool repeat = false}) => repeat
        ? KeyRepeatEvent(
            physicalKey: _p,
            logicalKey: LogicalKeyboardKey.digit0,
            character: '0',
            timeStamp: Duration(milliseconds: ms),
          )
        : KeyDownEvent(
            physicalKey: _p,
            logicalKey: LogicalKeyboardKey.digit0,
            character: '0',
            timeStamp: Duration(milliseconds: ms),
          );
    burst.add(zero(0));
    for (var i = 1; i < 10; i++) {
      burst.add(zero(i * 30, repeat: true));
    }
    expect(type(burst, '', 0, at: 290), isNull);
  });

  test('digits typed by hand before the scan are not part of the code', () {
    final burst = ScanBurst();
    type(burst, '50', 150, enter: 0);
    expect(type(burst, '8851234567890', 10, at: 1000), '8851234567890');
  });

  test('shift between the characters (capital letters) is ignored', () {
    final burst = ScanBurst();
    var t = 0;
    for (final c in 'AB12'.split('')) {
      burst.add(
        KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.shiftLeft,
          logicalKey: LogicalKeyboardKey.shiftLeft,
          timeStamp: Duration(milliseconds: t += 5),
        ),
      );
      burst.add(
        KeyDownEvent(
          physicalKey: _p,
          logicalKey: LogicalKeyboardKey(c.toLowerCase().codeUnitAt(0)),
          character: c,
          timeStamp: Duration(milliseconds: t += 5),
        ),
      );
    }
    expect(type(burst, '', 0, at: t + 5), 'AB12');
  });

  test('implausible cash: a whole 1,000 note or more too much', () {
    // Every sane payment, quick amounts included, stays under it.
    expect(isImplausibleCash(1000, 85), isFalse);
    expect(isImplausibleCash(1000, 1), isFalse);
    expect(isImplausibleCash(16000, 15001), isFalse);
    expect(isImplausibleCash(555, 555), isFalse);
    expect(isImplausibleCash(2000, 1000), isTrue);
    expect(isImplausibleCash(90915, 120), isTrue);
    expect(isImplausibleCash(8851234567890, 555), isTrue);
  });
}
