// UX leftovers after stage E (#862): plain Thai on สินค้า, whole amounts,
// readable money columns in iPad portrait and 44 px touch targets.

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:srisurart_pos/core/theme/app_theme.dart';
import 'package:srisurart_pos/core/utils/dates.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/sync/sync_facade.dart';
import 'package:srisurart_pos/domain/reports/drawer_expense.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/screens/cash_drawer_screen.dart';
import 'package:srisurart_pos/presentation/screens/mechanics_screen.dart';
import 'package:srisurart_pos/presentation/screens/products_screen.dart';
import 'package:srisurart_pos/presentation/screens/reports_screen.dart';
import 'package:srisurart_pos/presentation/widgets/stock_block.dart';

import 'support/stock_tasks.dart';

/// Content beside the menu rail on an iPad.
const _portrait = Size(746, 1000);
const _landscape = Size(1122, 760);

Future<void> _pump(
  WidgetTester tester,
  Widget screen, {
  Size size = _portrait,
  Future<void> Function(AppDatabase db)? seed,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final db = AppDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  await seed?.call(db);
  await tester.pumpWidget(
    MultiRepositoryProvider(
      providers: repositoryProviders(
        db,
        useApiRepositories: false,
        syncFacade: const NullSyncFacade(),
      ),
      child: MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(body: screen),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// The size a text is painted at, after any FittedBox shrink.
double _paintedSize(WidgetTester tester, Finder text) {
  final p = tester.renderObject<RenderParagraph>(
    find.descendant(of: text, matching: find.byType(RichText)),
  );
  return p.text.style!.fontSize! * p.getTransformTo(null).storage[0];
}

void main() {
  setUpAll(() async {
    await initializeDateFormatting('th');
    // The real font: its widths decide what fits.
    final font = FontLoader('Sarabun');
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      font.addFont(rootBundle.load('assets/fonts/Sarabun-$weight.ttf'));
    }
    await font.load();
  });

  for (final size in [_portrait, _landscape]) {
    testWidgets('สินค้า: stock status in Thai, ${size.width}', (tester) async {
      await _pump(
        tester,
        const ProductsScreen(),
        size: size,
        seed: (db) async {
          final ps = await db.select(db.products).get();
          await db
              .update(db.products)
              .replace(ps[0].copyWith(stock: 0, minStock: 5));
          await db
              .update(db.products)
              .replace(ps[1].copyWith(stock: 2, minStock: 5));
        },
      );
      expect(find.text('ใกล้หมด 1'), findsOneWidget);
      expect(find.text('หมด 1'), findsOneWidget);
      final blocks = find.byType(StockBlock);
      expect(
        find.descendant(of: blocks, matching: find.text('หมด')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: blocks, matching: find.text('เหลือ')),
        findsWidgets,
      );
      for (final old in ['In Stock', 'Low Stock', 'Out of Stock', 'Min']) {
        expect(find.text(old), findsNothing, reason: old);
      }
    });
  }

  testWidgets('สินค้า: คำนวณราคา has no English halves', (tester) async {
    await _pump(tester, const ProductsScreen(), size: _landscape);
    await tapStockTask(tester, find.text('คำนวณราคา'));
    await tester.pumpAndSettle();
    for (final label in [
      'ราคาทุน ฿',
      'ค่าขนส่ง ฿',
      'ราคาขาย ลูกค้าทั่วไป ฿',
      'ราคาขาย ช่าง/อู่ ฿',
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    expect(
      find.textContaining(
        RegExp(r'Cost|Freight|Retail|Garage|margin', caseSensitive: false),
      ),
      findsNothing,
    );
  });

  testWidgets('ประวัติสต็อก: movement types in Thai, an unknown one raw', (
    tester,
  ) async {
    const words = {
      'sale': 'ขาย',
      'return': 'คืนสินค้า',
      'void': 'ยกเลิกบิล',
      'receive': 'รับสินค้า',
      'adjustment-in': 'ปรับเพิ่ม',
      'adjustment-out': 'ปรับลด',
      'mystery': 'mystery',
    };
    await _pump(
      tester,
      const ProductsScreen(),
      size: _landscape,
      seed: (db) async {
        for (final type in words.keys) {
          await db
              .into(db.movements)
              .insert(
                MovementsCompanion.insert(
                  id: type,
                  productId: 'p',
                  partNo: 'X1',
                  name: 'ผ้าเบรก',
                  delta: 1,
                  type: type,
                  note: Value(type == 'adjustment-in' ? 'Manual adjustment' : null),
                  stockAfter: 1,
                  date: DateTime(2026, 12, 26),
                ),
              );
        }
      },
    );
    await tapStockTask(tester, find.text('รายงานสต็อก'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ประวัติสต็อก'));
    await tester.pumpAndSettle();
    for (final e in words.entries) {
      expect(find.text(e.value), findsOneWidget, reason: e.key);
      if (e.key != e.value) expect(find.text(e.key), findsNothing);
    }
    expect(find.text('Manual adjustment'), findsNothing);
  });

  for (final size in [_portrait, _landscape]) {
    testWidgets('รายการล่าสุด: a million-baht bill is whole, ${size.width}', (
      tester,
    ) async {
      await _pump(
        tester,
        const ReportsScreen(),
        size: Size(size.width, 2400),
        seed: (db) => db
            .into(db.sales)
            .insert(
              SalesCompanion.insert(
                id: 's1',
                receiptNo: 'RC01-6912-0001',
                subtotal: 1234567.25,
                total: 1234567.25,
                paymentMethod: 'เงินสด',
                date: DateTime.now(),
              ),
            ),
      );
      final amount = find.descendant(
        of: find
            .ancestor(
              of: find.text('RC01-6912-0001'),
              matching: find.byType(InkWell),
            )
            .first,
        matching: find.text('฿1,234,567.25'),
      );
      expect(amount, findsOneWidget);
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: amount, matching: find.byType(RichText)),
      );
      expect(
        paragraph.getMaxIntrinsicWidth(double.infinity),
        lessThanOrEqualTo(paragraph.size.width),
      );
      expect(_paintedSize(tester, amount), greaterThanOrEqualTo(12));
    });
  }

  testWidgets('ช่าง: six-figure amounts stay at 12 px or more in portrait', (
    tester,
  ) async {
    await _pump(
      tester,
      const MechanicsScreen(),
      seed: (db) => db
          .update(db.mechanics)
          .write(
            const MechanicsCompanion(
              totalSales: Value(925430.75),
              creditBalance: Value(825000.25),
              creditLimit: Value(100000.25),
            ),
          ),
    );
    expect(tester.takeException(), isNull);
    Future<void> readable(String amount) async {
      final f = find.textContaining(amount);
      expect(f, findsWidgets, reason: amount);
      for (var i = 0; i < f.evaluate().length; i++) {
        expect(
          _paintedSize(tester, f.at(i)),
          greaterThanOrEqualTo(12),
          reason: amount,
        );
        final p = tester.renderObject<RenderParagraph>(
          find.descendant(of: f.at(i), matching: find.byType(RichText)),
        );
        expect(
          p.size.height,
          lessThan(p.text.style!.fontSize! * 2),
          reason: '$amount on one line',
        );
      }
    }

    await readable('฿825,000.25');
    await readable('฿100,000.25');
    // What they bought in all is on their own page.
    await tester.tap(find.textContaining('M001'));
    await tester.pumpAndSettle();
    await readable('฿925,430.75');
    await readable('฿825,000.25');
  });

  void expect44(WidgetTester tester, Finder control, String reason) =>
      expect(tester.getSize(control).height, greaterThanOrEqualTo(44),
          reason: reason);

  Finder inkWell(String label) =>
      find.ancestor(of: find.text(label), matching: find.byType(InkWell)).first;

  testWidgets('ลิ้นชัก: quick chips are 44 px tall', (tester) async {
    await _pump(tester, const CashDrawerScreen());
    expect44(tester, inkWell('฿2,000'), 'starting cash');
  });

  testWidgets('ลิ้นชัก: cash-out chips are 44 px tall', (tester) async {
    await _pump(
      tester,
      const CashDrawerScreen(),
      seed: (db) => db
          .into(db.shifts)
          .insert(
            ShiftsCompanion.insert(
              id: 'sh',
              dateStr: todayKey(),
              startingCash: 5000,
              openedAt: DateTime.now(),
              isActive: const Value(true),
            ),
          ),
    );
    for (final label in ['฿100', ...expenseCategories]) {
      expect44(tester, inkWell(label), label);
    }
  });

  testWidgets('ช่าง: tabs and quick amounts are 44 px tall', (tester) async {
    await _pump(
      tester,
      const MechanicsScreen(),
      size: _landscape,
      seed: (db) => db
          .update(db.mechanics)
          .write(const MechanicsCompanion(creditBalance: Value(700))),
    );
    expect44(tester, inkWell('ทั้งหมด 3'), 'tab');
    await tester.tap(find.textContaining('M001'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('รับชำระ'));
    await tester.pumpAndSettle();
    expect44(tester, find.widgetWithText(OutlinedButton, '฿500'), 'amount');
  });

  testWidgets('สินค้า: filter and category chips are 44 px tall', (tester) async {
    await _pump(tester, const ProductsScreen());
    for (final key in ['products-tasks', 'products-category']) {
      expect44(tester, find.byKey(Key(key)), key);
    }
    await tapStockTask(tester, find.text('จัดการประเภท'));
    await tester.pumpAndSettle();
    final chips = find.byType(Chip);
    for (var i = 0; i < chips.evaluate().length; i++) {
      expect44(tester, chips.at(i), 'manager $i');
    }
    // A Chip's own height follows the platform; iPad Safari can read as macOS.
  }, variant: TargetPlatformVariant({TargetPlatform.iOS, TargetPlatform.macOS}));
}
