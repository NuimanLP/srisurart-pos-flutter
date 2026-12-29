// How a test reaches the controls of the two-step checkout: the bill, then
// the payment step.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:srisurart_pos/presentation/widgets/payment_step.dart';

final checkoutSearch = find.byKey(const Key('checkout-search'));
final checkoutPay = find.byKey(const Key('checkout-pay'));
final paymentConfirm = find.byKey(const Key('payment-confirm'));

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await tester.pumpAndSettle(const Duration(milliseconds: 100));
}

/// Phone width: the bill is the second tab.
Future<void> openBillTab(WidgetTester tester) async {
  final tab = find.text('ตะกร้า');
  if (tab.evaluate().isNotEmpty) await _tap(tester, tab);
}

/// Picks a mechanic through the bill's picker, searching for [name].
Future<void> pickBillMechanic(WidgetTester tester, String name) async {
  final customer = find.byKey(const Key('customer-change'));
  if (customer.evaluate().isNotEmpty) await _tap(tester, customer);
  await _tap(tester, find.byKey(const Key('pick-mechanic')));
  await tester.enterText(
    find.widgetWithText(TextField, 'ค้นหาช่าง / ชื่อเล่น / เบอร์…'),
    name,
  );
  await tester.pumpAndSettle();
  await _tap(tester, find.widgetWithText(ListTile, name).first);
}

/// Opens the bill's discount field.
Future<void> openBillDiscount(WidgetTester tester) =>
    _tap(tester, find.byKey(const Key('discount-open')));

/// Opens the bill's ⋯ menu (quote, clear all).
Future<void> openBillMenu(WidgetTester tester) =>
    _tap(tester, find.byKey(const Key('bill-more')));

/// Presses the bill's pay button and, in the payment step, chooses [method].
Future<void> openPayment(WidgetTester tester, [PaymentMethod? method]) async {
  await _tap(tester, checkoutPay);
  if (method != null) {
    await _tap(tester, find.byKey(ValueKey('pay-method-${method.name}')));
  }
}

/// Types [amount] on the payment step's own keys.
Future<void> tapCash(WidgetTester tester, String amount) async {
  for (final k in amount.split('')) {
    await _tap(tester, find.byKey(ValueKey('cash-key-$k')));
  }
}

/// Presses the confirm button.
Future<void> confirmPayment(WidgetTester tester) =>
    _tap(tester, paymentConfirm);
