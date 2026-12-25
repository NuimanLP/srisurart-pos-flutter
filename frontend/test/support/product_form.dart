import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// The open Add-product form: picks the first category (none is preselected)
/// and gives a price and a stock, so a save has nothing to refuse or ask.
/// Call it before typing; a test's own values then replace these.
Future<void> completeProductForm(WidgetTester tester) async {
  pickFirstCategory(tester);
  final fields = find.descendant(
    of: find.byType(Dialog),
    matching: find.byType(EditableText),
  );
  await tester.enterText(fields.at(5), '100'); // ราคาขาย
  await tester.enterText(fields.at(8), '1'); // สต็อก
  await tester.pump();
}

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
