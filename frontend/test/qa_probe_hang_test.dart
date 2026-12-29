import 'package:flutter_test/flutter_test.dart';

void main() {
  test('probe: microtasks for ever', () async {
    while (true) {
      await null;
    }
  });
}
