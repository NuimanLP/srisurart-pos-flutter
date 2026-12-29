import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('probe: loops for ever', (tester) async {
    while (true) {}
  });
}
