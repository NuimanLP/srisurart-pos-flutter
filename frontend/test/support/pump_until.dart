import 'package:flutter_test/flutter_test.dart';

/// Pumps until [done], for work that is not in the test's own clock (Drift, a
/// file, a mock server). Call it inside `runAsync`. Never a fixed wait: a slow
/// machine takes longer, a fast one does not wait.
Future<void> pumpUntil(
  WidgetTester tester,
  bool Function() done, {
  String? reason,
}) async {
  final clock = Stopwatch()..start();
  while (!done()) {
    if (clock.elapsed > const Duration(seconds: 20)) {
      fail('still waiting for: ${reason ?? 'the condition'}');
    }
    await Future<void>.delayed(const Duration(milliseconds: 1));
    await tester.pump(const Duration(milliseconds: 20));
  }
}

/// Lets what has begun come to rest: the same frame asked for again and again
/// with nothing scheduled in between.
Future<void> pumpQuiet(WidgetTester tester) async {
  final clock = Stopwatch()..start();
  for (var quiet = 0; quiet < 10;) {
    if (clock.elapsed > const Duration(seconds: 20)) {
      fail('the screen does not come to rest');
    }
    await Future<void>.delayed(Duration.zero);
    final busy = tester.binding.hasScheduledFrame;
    await tester.pump(const Duration(milliseconds: 50));
    quiet = busy ? 0 : quiet + 1;
  }
}
