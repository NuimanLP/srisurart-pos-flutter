import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Opens the stock list's งานสต็อก menu and taps [item] in it. The caller
/// settles what the item opened.
Future<void> tapStockTask(WidgetTester tester, Finder item) async {
  final menu = find.byKey(const Key('products-tasks'));
  await tester.ensureVisible(menu);
  await tester.pumpAndSettle();
  await tester.tap(menu);
  await tester.pumpAndSettle();
  await tester.ensureVisible(item);
  await tester.pumpAndSettle();
  await tester.tap(item);
  await tester.pump();
}
