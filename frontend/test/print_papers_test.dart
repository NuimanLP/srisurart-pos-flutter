// What is on the paper that the shop hands out or sticks on a shelf: the text is
// read back out of the PDF that goes to the printer.
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:pdf/pdf.dart';
import 'package:srisurart_pos/core/theme/app_theme.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/sales_repository.dart';
import 'package:srisurart_pos/data/repositories/settings_repository.dart';
import 'package:srisurart_pos/data/repositories/shifts_repository.dart';
import 'package:srisurart_pos/domain/models/aggregates.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/screens/returns_screen.dart';
import 'package:srisurart_pos/presentation/widgets/closing_report.dart';
import 'package:srisurart_pos/presentation/widgets/label_printer.dart';
import 'package:srisurart_pos/presentation/widgets/low_stock_alert.dart';
import 'package:srisurart_pos/presentation/widgets/quote_a4_view.dart';
import 'package:srisurart_pos/presentation/widgets/receipt_view.dart';

import 'support/capture_printing.dart';
import 'support/pdf_text.dart';
import 'support/pump_until.dart';
import 'support/real_fonts.dart';

const _longName =
    'ผ้าดิสก์เบรกหน้าพร้อมแผ่นชิมและเซ็นเซอร์เตือนความสึกสำหรับโตโยต้าไฮลักซ์รีโว่';

void main() {
  late CapturePrinting printing;
  var n = 0;
  setUpAll(() async {
    await initializeDateFormatting('th');
    await loadRealFonts();
  });
  setUp(() => printing = CapturePrinting.install());

  /// The text of the PDF, without spaces: the runs are broken where the paper
  /// breaks them, also inside a Thai word.
  Future<String> printed(WidgetTester tester, Future<void> Function() press) async {
    await press();
    await pumpUntil(tester, () => printing.bytes != null, reason: 'a print');
    final keep = Platform.environment['PRINT_DIR']; // to look at the paper
    if (keep != null) File('$keep/${++n}.pdf').writeAsBytesSync(printing.bytes!);
    final raw = String.fromCharCodes(printing.bytes!);
    expect(RegExp(r'/Type/Page\b').allMatches(raw), hasLength(1));
    return pdfText(printing.bytes!).replaceAll(' ', '');
  }

  /// [lines] are on the paper one after the other. A label is given with its
  /// amount: the amount alone may be another line's.
  void expectLines(String text, List<String> lines) {
    var from = 0;
    for (final line in lines) {
      final want = line.replaceAll(' ', '');
      final at = text.indexOf(want, from);
      expect(at, isNonNegative, reason: '"$line" is not in order on: $text');
      from = at + want.length;
    }
  }

  /// [child] in the app, on an iPad; [use] runs with real time.
  Future<void> show(
    WidgetTester tester,
    Widget child,
    Future<void> Function(AppDatabase db) use, {
    Future<void> Function(AppDatabase db)? before,
  }) async {
    tester.view.physicalSize = const Size(1180, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await tester.runAsync(() async {
      await SettingsRepository(db).updateSettings(
        const SettingsRowCompanion(
          shopName: Value('ร้านศรีสุราษฎร์เจริญยนต์'),
          shopNameEN: Value('Srisurart Autopart'),
          address: Value('99 ถ.ตลาดใหม่'),
          phone: Value('077000888'),
          cashierName: Value('สมศรี'),
        ),
      );
      await before?.call(db);
      await tester.pumpWidget(
        MultiRepositoryProvider(
          providers: repositoryProviders(db, useApiRepositories: false),
          child: MaterialApp(
            theme: AppTheme.light,
            home: Scaffold(body: child),
          ),
        ),
      );
      await pumpQuiet(tester);
      await use(db);
      await tester.pumpWidget(const SizedBox());
      await pumpQuiet(tester);
    });
  }

  /// Two parts, 3 x 128,500.75 and 1 x 90, less 100.25.
  SaleInput bill() => const SaleInput(
    subtotal: 385592.25,
    discount: 100.25,
    total: 385492,
    paymentMethod: 'เงินสด',
    items: [
      SaleLineInput(
        productId: 'p1', partNo: 'PN-1', name: 'Pad', nameTH: _longName,
        qty: 3, price: 128500.75,
      ),
      SaleLineInput(
        productId: 'p2', partNo: 'PN-2', name: 'Bulb', nameTH: 'หลอดไฟ',
        qty: 1, price: 90,
      ),
    ],
  );
  Future<void> stock(AppDatabase db) async {
    await db.delete(db.products).go();
    for (final (id, partNo, name, nameTH) in [
      ('p1', 'PN-1', 'Pad', _longName),
      ('p2', 'PN-2', 'Bulb', 'หลอดไฟ'),
    ]) {
      await db.into(db.products).insert(ProductsCompanion.insert(
        id: id, partNo: partNo, name: name, nameTH: nameTH, category: 'c',
        brand: '', price: 90, cost: 45, stock: 10, minStock: 0,
      ));
    }
  }

  testWidgets('receipt', (tester) async {
    final sale = SaleRow(
      id: 's1', receiptNo: 'RC01-2569-10-0001', subtotal: 257001.5,
      discount: 1.5, total: 257000, paymentMethod: 'เงินสด',
      pointsGranted: 25700, date: DateTime(2026, 10, 3, 10, 30), voided: false,
      soldOffline: false,
    );
    await show(
      tester,
      SingleChildScrollView(
        child: ReceiptView(
          data: ReceiptData(
            sale: sale,
            items: const [
              ReceiptLine(
                name: 'Front pad set', nameTH: _longName, partNo: 'KWN-900',
                qty: 2, price: 128500.75,
              ),
            ],
            settings: const SettingsRowData(
              id: 1, shopName: 'ร้านศรีสุราษฎร์เจริญยนต์',
              shopNameEN: 'Srisurart Autopart', taxRate: 0.07,
              quoteValidDays: 7,
            ),
            cashReceived: 258000,
            change: 1000,
          ),
        ),
      ),
      (_) async {
        final text = await printed(
          tester,
          () => tester.tap(find.text('พิมพ์ใบเสร็จ')),
        );
        expectLines(text, [
          'ร้านศรีสุราษฎร์เจริญยนต์',
          'เลขที่RC01-2569-10-0001',
          '03/10/2569',
          'Front pad set',
          '$_longName[KWN-900]',
          '2x฿128,500.75฿257,001.5',
          'ยอดรวม฿257,001.5',
          'ส่วนลด-฿1.5',
          'รวมทั้งสิ้น฿257,000',
          'ชำระ(เงินสด)฿258,000',
          'เงินทอน฿1,000',
        ]);
        // As wide as the roll in the till's printer.
        final box = RegExp(
          r'/MediaBox\[0 0 ([\d.]+)',
        ).firstMatch(String.fromCharCodes(printing.bytes!))!;
        expect(double.parse(box[1]!), closeTo(58 * PdfPageFormat.mm, 0.5));
      },
    );
  });

  testWidgets('credit note: what comes back, less its share of the discount', (
    tester,
  ) async {
    late String receiptNo;
    await show(
      tester,
      const ReturnsScreen(),
      before: (db) async {
        await stock(db);
        receiptNo = (await SalesRepository(db).saveSale(bill())).receiptNo;
      },
      (db) async {
        Future<void> tap(Finder what) async {
          await tester.ensureVisible(what);
          await tester.tap(what);
          await pumpQuiet(tester);
        }

        await tap(find.text(receiptNo).first);
        await tap(find.text('+').first);
        await tap(find.textContaining('คืน 1 รายการ'));
        await tap(find.widgetWithText(FilledButton, 'ตกลง'));
        // The note on the screen names no font, so here it has the test font,
        // which is too wide for it.
        tester.takeException();
        final text = await printed(tester, () => tap(find.text('พิมพ์ใบลดหนี้')));
        final note = await db.select(db.returns).getSingle();
        expectLines(text, [
          'ร้านศรีสุราษฎร์เจริญยนต์',
          'ใบลดหนี้',
          'เลขที่${note.cnNo}',
          'อ้างอิงบิล$receiptNo',
          'Pad',
          '1x฿128,500.75฿128,500.75',
          'ยอดคืน฿128,500.75',
          'หักส่วนลดตามสัดส่วน-฿33.41', // 128,500.75 of 385,592.25
          'คืนเงินทั้งสิ้น฿128,467.34',
          'วิธีคืน${note.refundMethod}',
        ]);
      },
    );
  });

  testWidgets('closing report: the money of the day and of the drawer', (
    tester,
  ) async {
    await show(
      tester,
      const ClosingReport(),
      before: (db) async {
        await stock(db);
        await ShiftsRepository(db).openShift(500);
        await SalesRepository(db).saveSale(bill());
        await SalesRepository(db).saveSale(
          const SaleInput(
            subtotal: 90, discount: 0, total: 90, paymentMethod: 'โอน/QR',
            items: [
              SaleLineInput(
                productId: 'p2', partNo: 'PN-2', name: 'Bulb', qty: 1, price: 90,
              ),
            ],
          ),
        );
      },
      (_) async {
        await tester.enterText(find.byType(TextField).first, '385990');
        await tester.pump();
        final text = await printed(
          tester,
          () => tester.tap(find.text('พิมพ์รายงานปิดร้าน')),
        );
        expectLines(text, [
          'ร้านศรีสุราษฎร์เจริญยนต์',
          'แคชเชียร์สมศรี',
          'รายได้รวม฿385,582',
          'จำนวนบิล2',
          'เฉลี่ย/บิล฿192,791',
          'เงินสด(1บิล)฿385,492',
          'โอน/QR(1บิล)฿90',
          'เครดิตช่าง(0บิล)฿0',
          'รวมทั้งหมด฿385,582',
          'เงินตั้งต้น฿500',
          '+ยอดขายเงินสด฿385,492',
          'ยอดเงินสดที่ควรมี฿385,992',
          'นับจริงได้฿385,990',
          'เงินขาด−฿2',
          'TOP2',
          '1.$_longName',
          '฿385,502.25(3ชิ้น)',
          '2.หลอดไฟ',
          '฿180(2ชิ้น)',
        ]);
      },
    );
  });

  testWidgets('low stock list: how many are left, of how many', (tester) async {
    ProductRow part(String no, String name, int stock) => ProductRow(
      id: no, partNo: no, name: name, nameTH: name, category: 'c', brand: '',
      price: 1, cost: 1, stock: stock, minStock: 12,
    );
    await show(
      tester,
      LowStockBanner(
        outOfStock: [part('PN-1', 'ผ้าเบรก', 0)],
        lowStock: [part('PN-2', 'หลอดไฟ', 7), part('PN-3', 'Bulb', 9)],
        onClose: () {},
        onOrder: () {},
      ),
      (_) async {
        await tester.tap(find.text('ดูรายการ'));
        await pumpQuiet(tester);
        final text = await printed(
          tester,
          () => tester.tap(find.text('พิมพ์ใบสั่งซื้อ')),
        );
        expectLines(text, [
          'แจ้งเตือนสต็อกต่ำ',
          'หมดสต็อก(1รายการ)',
          'ผ้าเบรกPN-10/12',
          'สต็อกต่ำ(2รายการ)',
          'หลอดไฟPN-27/12',
          'BulbPN-39/12',
        ]);
      },
    );
  });

  test('quote: every line, the discount and the total', () async {
    final day = DateTime(2026, 10, 11);
    final pdf = await QuoteA4View(
      quote: QuoteRow(
        id: 'q', quoteNo: 'QT-0002', status: 'open', date: day,
        validUntil: day.add(const Duration(days: 7)), subtotal: 257091.5,
        discount: 91.5, total: 257000, customerName: 'คุณสมชาย',
      ),
      items: const [
        QuoteItemRow(
          rowId: 1, quoteId: 'q', name: _longName, qty: 2, price: 128500.75,
        ),
        QuoteItemRow(rowId: 2, quoteId: 'q', name: 'Bulb', qty: 1, price: 90),
      ],
      settings: const SettingsRowData(
        id: 1, shopName: 'ร้านศรีสุราษฎร์เจริญยนต์',
        shopNameEN: 'Srisurart Autopart', taxRate: 0.07, quoteValidDays: 7,
      ),
    ).buildPdf(PdfPageFormat.a4);
    expectLines(pdfText(pdf).replaceAll(' ', ''), [
      'ร้านศรีสุราษฎร์เจริญยนต์',
      'คุณสมชาย',
      'QT-0002',
      _longName,
      '2฿128,500.75฿257,001.5',
      'Bulb',
      '1฿90฿90',
      'ยอดรวม฿257,091.5',
      'ส่วนลด-฿91.5',
      'รวมทั้งสิ้น฿257,000',
    ]);
  });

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
