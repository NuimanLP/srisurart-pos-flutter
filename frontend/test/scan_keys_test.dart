// ScanBurst: a USB scanner is a keyboard. What tells it from a person is speed,
// read from the key events' own timestamps, and what was typed.

import 'package:flutter_test/flutter_test.dart';
import 'package:srisurart_pos/presentation/widgets/payment_step.dart';
import 'package:srisurart_pos/presentation/widgets/scan_keys.dart';

class _Typist {
  late final burst = ScanBurst(
    onStart: () {},
    onDetected: () {},
    onCode: codes.add,
  );
  final codes = <String>[];
  int _now = 0;

  /// Types [text] with [gap] ms between keys, then Enter [enter] ms after the
  /// last one; returns the codes seen so far.
  List<String> type(
    String text,
    int gap, {
    int? enter,
    required ScanInto into,
  }) {
    _now += 1000;
    for (final c in text.split('')) {
      burst.char(c, Duration(milliseconds: _now), into);
      _now += gap;
    }
    _now += (enter ?? gap) - gap;
    burst.terminator(Duration(milliseconds: _now));
    return codes;
  }
}

void main() {
  test('a scanner burst ending in Enter is a scan, wherever it lands', () {
    for (final into in ScanInto.values) {
      for (final gap in [0, 2, 15, 30, 45]) {
        for (final code in ['8851234567890', '04465-0K240']) {
          expect(_Typist().type(code, gap, into: into), [code]);
        }
      }
    }
  });

  test('one slow report inside a scan does not split it', () {
    expect(
      _Typist().type('8851234567890', 10, enter: 200, into: ScanInto.number),
      ['8851234567890'],
    );
  });

  test('a person is not a scanner: normal, numpad and very fast typing', () {
    for (final into in ScanInto.values) {
      for (final gap in [60, 80, 120, 200, 400]) {
        for (final amount in ['20', '500', '1000', '16000', '100000']) {
          expect(
            _Typist().type(amount, gap, into: into),
            isEmpty,
            reason: '$amount/$gap',
          );
        }
      }
    }
  });

  test('three keys rolled at once are typing in a text box; in a number box '
      'they are a short code, which must not become money', () {
    expect(_Typist().type('500', 20, into: ScanInto.text), isEmpty);
    expect(_Typist().type('500', 20, into: ScanInto.number), ['500']);
  });

  test('a slow scanner into a number box is known by what it types', () {
    for (final code in ['88512345', '04465-0K240']) {
      expect(_Typist().type(code, 90, into: ScanInto.number), [code]);
      expect(_Typist().type(code, 90, into: ScanInto.text), isEmpty);
    }
  });

  test('digits typed by hand before the scan are not part of the code', () {
    final t = _Typist()..type('50', 150, enter: 0, into: ScanInto.number);
    expect(t.type('8851234567890', 10, into: ScanInto.number), [
      '8851234567890',
    ]);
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
