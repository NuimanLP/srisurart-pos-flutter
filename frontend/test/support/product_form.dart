import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// The open Add-product form: picks the first category (none is preselected)
/// and gives a price and a stock, so a save has nothing to refuse or ask.
/// Call it before typing; a test's own values then replace these.
Future<void> completeProductForm(WidgetTester tester) async {
  pickFirstCategory(tester);
  await tester.enterText(_fieldLabelled('ราคาขาย ฿ (รวม VAT)'), '100');
  await tester.enterText(_fieldLabelled('สต็อก'), '1');
  await tester.pump();
}

/// The text field in the same column as the form label [label].
Finder _fieldLabelled(String label) => find.descendant(
  of: find
      .ancestor(
        of: find.descendant(
          of: find.byType(Dialog),
          matching: find.text(label, findRichText: true),
        ),
        matching: find.byType(Column),
      )
      .first,
  matching: find.byType(EditableText),
);

void pickFirstCategory(WidgetTester tester) {
  final dropdown = find.descendant(
    of: find.byType(Dialog),
    matching: find.byType(DropdownButtonFormField<String>),
  );
  final items = tester
      .widget<DropdownButton<String>>(
        find.descendant(
          of: dropdown,
          matching: find.byType(DropdownButton<String>),
        ),
      )
      .items!;
  tester
      .widget<DropdownButtonFormField<String>>(dropdown)
      .onChanged!(items.first.value);
}
