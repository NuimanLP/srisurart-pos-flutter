// What is on the paper that the shop hands out or sticks on a shelf: the text is
// read back out of the PDF that goes to the printer.
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:srisurart_pos/core/theme/app_theme.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/settings_repository.dart';
import 'package:srisurart_pos/presentation/widgets/label_printer.dart';

import 'support/capture_printing.dart';
import 'support/pdf_text.dart';
import 'support/pump_until.dart';
import 'support/real_fonts.dart';

void main() {
  late CapturePrinting printing;
  var n = 0;
  setUpAll(loadRealFonts);
  setUp(() => printing = CapturePrinting.install());

  /// The text of the PDF, without spaces: the runs are broken where the paper
  /// breaks them, also inside a Thai word.
  Future<String> printed(WidgetTester tester, Future<void> Function() press) async {
    await press();
    await pumpUntil(tester, () => printing.bytes != null, reason: 'a print');
    final keep = Platform.environment['PRINT_DIR']; // to look at the paper
    if (keep != null) File('$keep/${++n}.pdf').writeAsBytesSync(printing.bytes!);
    return pdfText(printing.bytes!).replaceAll(' ', '');
  }

  testWidgets('shelf label: names, part number and price', (tester) async {
    tester.view.physicalSize = const Size(1180, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await tester.runAsync(() async {
      await tester.pumpWidget(
        RepositoryProvider<SettingsRepository>(
          create: (_) => SettingsRepository(db),
          child: MaterialApp(
            theme: AppTheme.light,
            home: const Scaffold(
              body: LabelPrinter(
                products: [
                  ProductRow(
                    id: 'p1',
                    partNo: 'HN-15412-KVB',
                    name: 'Oil Filter',
                    nameTH: 'กรองน้ำมันเครื่อง',
                    category: 'เครื่องยนต์',
                    brand: 'Honda',
                    price: 128500.75,
                    cost: 45,
                    stock: 48,
                    minStock: 10,
                  ),
                ],
                selectedIds: ['p1'],
                categories: ['เครื่องยนต์'],
              ),
            ),
          ),
        ),
      );
      await pumpQuiet(tester);
      final text = await printed(
        tester,
        () => tester.tap(find.text('พิมพ์ป้ายราคา').last),
      );
      for (final part in [
        'กรองน้ำมันเครื่อง',
        'OILFILTER',
        'HN-15412-KVB',
        'เครื่องยนต์·ประเภท',
        'ราคา·Price',
        '฿128,500.75',
      ]) {
        expect(text, contains(part));
      }
      await tester.pumpWidget(const SizedBox());
      await pumpQuiet(tester);
    });
  });
}
