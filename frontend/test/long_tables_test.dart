// The wide tables with a long list: only the rows on screen are built, while
// the count, the search and "select all" still act on every row.

import 'package:drift/drift.dart' show Batch, Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/presentation/blocs/cart_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/pending_quote_cubit.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/widgets/lazy_data_table.dart';
import 'package:srisurart_pos/presentation/screens/bills_screen.dart';
import 'package:srisurart_pos/presentation/screens/customers_screen.dart';
import 'package:srisurart_pos/presentation/screens/mechanics_screen.dart';
import 'package:srisurart_pos/presentation/screens/products_screen.dart';
import 'package:srisurart_pos/presentation/screens/purchase_orders_screen.dart';
import 'package:srisurart_pos/presentation/screens/quotes_screen.dart';
import 'package:srisurart_pos/presentation/screens/returns_screen.dart';
import 'package:srisurart_pos/presentation/screens/vehicle_search_screen.dart';
import 'package:srisurart_pos/presentation/widgets/stocktake_view.dart';

import 'support/stock_tasks.dart';

const _n = 2000;

void main() {
  setUpAll(() async {
    await initializeDateFormatting('th', null);
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  Future<void> settle(WidgetTester tester) async {
    await Future<void>.delayed(const Duration(milliseconds: 80));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
  }

  /// [_n] products: number i is "Part i" / "อะไหล่ i", part number "HN-15000+i".
  Future<void> seedProducts(AppDatabase db) => db.batch(
    (b) => b.insertAll(db.products, [
      for (var i = 0; i < _n; i++)
        ProductsCompanion.insert(
          id: 'p$i',
          partNo: 'HN-${15000 + i}',
          name: 'Part $i',
          nameTH: 'อะไหล่ $i',
          category: i.isEven ? 'เบรก' : 'ไฟฟ้า',
          brand: 'Denso',
          price: 100,
          cost: 50,
          stock: 10,
          minStock: 2,
          compat: Value(i == 1500 ? 'Toyota Hilux 2015+' : null),
        ),
    ]),
  );

  void run(
    String name,
    Widget screen,
    Future<void> Function(AppDatabase db) seed,
    Future<void> Function(WidgetTester tester) body, {
    Size size = const Size(1180, 820),
  }) => testWidgets(name, (tester) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory(), seedDemoData: false);
    await tester.runAsync(() async {
      await seed(db);
      await tester.pumpWidget(
        MultiRepositoryProvider(
          providers: repositoryProviders(db, useApiRepositories: false),
          child: MultiBlocProvider(
            providers: [
              BlocProvider<PendingQuoteCubit>(
                create: (_) => PendingQuoteCubit(),
              ),
              BlocProvider<CartCubit>(create: (_) => CartCubit()),
            ],
            child: MaterialApp(home: Scaffold(body: screen)),
          ),
        ),
      );
      await settle(tester);
      await body(tester);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await db.close();
    });
  });

  // Flutter keeps a little more than the screen; far less than the list.
  final bounded = allOf(greaterThan(3), lessThan(40));

  Future<void> search(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField).first, text);
    await tester.pumpAndSettle();
  }

  run('products: rows built, count, scroll', const ProductsScreen(), seedProducts, (
    tester,
  ) async {
    expect(find.textContaining('HN-').evaluate().length, bounded);
    expect(find.text('ทั้งหมด 2,000'), findsOneWidget);
    // The heading sits over its column.
    expect(
      tester.getTopLeft(find.text('สินค้า')).dx,
      tester.getTopLeft(find.text('อะไหล่ 0')).dx,
    );
    await tester.drag(find.text('อะไหล่ 1'), const Offset(0, -3000));
    await tester.pumpAndSettle();
    expect(find.text('อะไหล่ 0'), findsNothing);
    expect(find.text('อะไหล่ 45'), findsOneWidget);
    expect(find.textContaining('HN-').evaluate().length, bounded);
  });

  run('products: a jump of the scrollbar', const ProductsScreen(), seedProducts, (
    tester,
  ) async {
    final list = tester.state<ScrollableState>(
      find.ancestor(
        of: find.text('อะไหล่ 1'),
        matching: find.byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        ),
      ).first,
    );
    list.position.jumpTo(70.0 * 1000);
    await tester.pumpAndSettle();
    // Real rows, not blanks, and each under the one before it.
    final rows = find.textContaining('HN-').evaluate().length;
    expect(rows, bounded);
    final first = int.parse(
      tester.widget<Text>(find.textContaining('อะไหล่ ').first).data!.substring(7),
    );
    expect(first, inInclusiveRange(800, 1100)); // rows of 64 px and up
    for (var i = 0; i < rows; i++) {
      expect(find.text('อะไหล่ ${first + i}'), findsOneWidget);
    }
    // Back: blanks are lower than rows that wrap, so the first jump may stop
    // a few rows short.
    for (var i = 0; i < 2; i++) {
      list.position.jumpTo(0);
      await tester.pumpAndSettle();
    }
    expect(find.text('อะไหล่ 0'), findsOneWidget);
    expect(find.text('สินค้า'), findsOneWidget);
  });

  run('products: search looks at every row', const ProductsScreen(), seedProducts, (
    tester,
  ) async {
    await search(tester, 'Part 1999');
    expect(find.text('HN-16999'), findsOneWidget);
    expect(find.text('แสดง 1 จาก $_n รายการ'), findsOneWidget);

    for (final q in ['HN16999', 'hn 16999', '1999 part']) {
      await search(tester, q);
      expect(find.text('HN-16999'), findsOneWidget, reason: q);
      expect(find.text('แสดง 1 จาก $_n รายการ'), findsOneWidget, reason: q);
    }
    await search(tester, 'ไฮลักซ์');
    expect(find.text('HN-16500'), findsOneWidget);
    // What the search matched before: the brand, and any piece of a word.
    for (final q in ['denso', 'ens', 'อะไหล่']) {
      await search(tester, q);
      expect(find.text('แสดง $_n จาก $_n รายการ'), findsOneWidget, reason: q);
    }
  });

  run('products: select all means all', const ProductsScreen(), seedProducts, (
    tester,
  ) async {
    await tapStockTask(tester, find.byKey(const Key('bulk-delete-toggle')));
    await tester.pumpAndSettle();
    bool? heading() =>
        tester.widgetList<Checkbox>(find.byType(Checkbox)).first.value;
    expect(heading(), isFalse);

    // One row: the heading says "some".
    await tester.tap(find.byType(Checkbox).at(1));
    await tester.pumpAndSettle();
    expect(find.text('เลือกแล้ว 1 รายการ'), findsOneWidget);
    expect(heading(), isNull);

    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    expect(find.text('เลือกแล้ว $_n รายการ'), findsOneWidget);
    expect(heading(), isTrue);
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    expect(find.text('เลือกแล้ว 0 รายการ'), findsOneWidget);

    // Of a filtered list: all of those, built or not.
    await tester.tap(find.byKey(const Key('products-category')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(MenuItemButton, 'เบรก'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    expect(find.text('เลือกแล้ว ${_n ~/ 2} รายการ'), findsOneWidget);
  });

  run(
    'customers: rows built, count, search, bills',
    const CustomersScreen(),
    (db) => db.batch((b) {
      b.insertAll(db.customers, [
        for (var i = 0; i < _n; i++)
          CustomersCompanion.insert(
            id: 'c$i',
            code: 'C${10000 + i}',
            name: 'Customer $i',
            nameTH: 'ลูกค้า $i',
            createdAt: '2026-01-01',
          ),
      ]);
      b.insertAll(db.sales, [
        for (var i = 0; i < 77; i++)
          SalesCompanion.insert(
            id: 's$i',
            receiptNo: 'RC-$i',
            subtotal: 1,
            total: 1,
            paymentMethod: 'เงินสด',
            date: DateTime(2026),
            customerId: const Value('c1999'),
          ),
      ]);
    }),
    (tester) async {
      expect(find.textContaining('Customer ').evaluate().length, bounded);
      expect(find.textContaining('ลูกค้าทั้งหมด 2,000 ·'), findsOneWidget);
      expect(find.text('ลูกค้า 1999'), findsNothing);
      await search(tester, 'C11999');
      expect(find.text('ลูกค้า 1999'), findsOneWidget);
      expect(find.text('77'), findsOneWidget);
    },
  );

  run(
    'stock movements: rows built',
    const ProductsScreen(),
    (db) => db.batch(
      (b) => b.insertAll(db.movements, [
        for (var i = 0; i < _n; i++)
          MovementsCompanion.insert(
            id: 'm$i',
            date: DateTime(2026).add(Duration(minutes: i)),
            productId: 'p',
            name: 'Moved $i',
            partNo: 'PN-$i',
            type: 'sale',
            delta: -1,
            stockAfter: 1,
          ),
      ]),
    ),
    (tester) async {
      await tapStockTask(tester, find.text('รายงานสต็อก'));
      await settle(tester);
      await tester.tap(find.text('ประวัติสต็อก'));
      await settle(tester);
      expect(find.text('Moved ${_n - 1}'), findsOneWidget); // newest first
      expect(find.textContaining('Moved ').evaluate().length, bounded);
    },
  );

  for (final (label, size) in const [
    ('table', Size(1180, 820)),
    ('cards', Size(390, 844)),
  ]) {
    run(
      'one supplier of every product: $label built',
      const ProductsScreen(),
      (db) async {
        await seedProducts(db);
        await db.batch(
          (b) => b.insertAll(db.suppliers, [
            for (var i = 0; i < _n; i++)
              SuppliersCompanion.insert(
                id: 'q$i',
                productId: 'p$i',
                name: 'ร้านใหญ่',
                unitCost: 10,
                freight: const Value(1),
              ),
          ]),
        );
      },
      (tester) async {
        await tapStockTask(tester, find.text('ซัพพลายเออร์'));
        await settle(tester);
        await tester.tap(find.byKey(const ValueKey('supplier-ร้านใหญ่')));
        await settle(tester);
        expect(find.text('$_n สินค้า'), findsWidgets);
        expect(find.textContaining('HN-').evaluate().length, inInclusiveRange(1, 40));
      },
      size: size,
    );
  }

  /// Those that wait outside the screen count too.
  int built(String text) =>
      find.textContaining(text, skipOffstage: false).evaluate().length;

  // Number i is named "Row i" in the field its list shows.
  final lists = <String, (Widget, void Function(Batch, AppDatabase))>{
    'bills': (
      const BillsScreen(),
      (b, db) => b.insertAll(db.sales, [
        for (var i = 0; i < _n; i++)
          SalesCompanion.insert(
            id: 's$i', receiptNo: 'Row $i', subtotal: 1, total: 1,
            paymentMethod: 'เงินสด', date: DateTime.now(),
          ),
      ]),
    ),
    'bills to refund': (
      const ReturnsScreen(),
      (b, db) => b.insertAll(db.sales, [
        for (var i = 0; i < _n; i++)
          SalesCompanion.insert(
            id: 's$i', receiptNo: 'Row $i', subtotal: 1, total: 1,
            paymentMethod: 'เงินสด', date: DateTime.now(),
          ),
      ]),
    ),
    'quotes': (
      const QuotesScreen(),
      (b, db) => b.insertAll(db.quotes, [
        for (var i = 0; i < _n; i++)
          QuotesCompanion.insert(
            id: 'q$i', quoteNo: 'Row $i', date: DateTime.now(),
            validUntil: DateTime.now(),
          ),
      ]),
    ),
    'mechanics': (
      const MechanicsScreen(),
      (b, db) => b.insertAll(db.mechanics, [
        for (var i = 0; i < _n; i++)
          MechanicsCompanion.insert(
            id: 'm$i', code: 'M$i', name: 'Row $i',
            nameTH: Value('Row $i'), createdAt: '2026-01-01',
          ),
      ]),
    ),
    'purchase orders': (
      const PurchaseOrdersScreen(),
      (b, db) => b.insertAll(db.purchaseOrders, [
        for (var i = 0; i < _n; i++)
          PurchaseOrdersCompanion.insert(
            id: 'o$i', poNo: 'Row $i', supplier: 's', createdAt: DateTime.now(),
          ),
      ]),
    ),
  };
  for (final MapEntry(key: name, value: (screen, fill)) in lists.entries) {
    run('$name: rows built', screen, (db) => db.batch((b) => fill(b, db)), (
      tester,
    ) async {
      expect(built('Row '), bounded);
    });
  }
  run('vehicle search: rows built', const VehicleSearchScreen(), seedProducts, (
    tester,
  ) async {
    await search(tester, 'Part');
    await settle(tester);
    expect(built('HN-'), bounded);
  });

  run(
    'stock count: the sell screen\'s search',
    const StocktakePage(),
    seedProducts,
    (tester) async {
      for (final q in ['HN16500', 'HN-16500', '16500 part', 'ไฮลักซ์']) {
        await search(tester, q);
        expect(find.text('HN-16500'), findsWidgets, reason: q);
        expect(
          find.textContaining('ในระบบ').evaluate(),
          hasLength(1),
          reason: q,
        );
      }
    },
  );

  for (final (name, width, shown) in [
    ('wider than the screen: a sideways scrollbar is there', 600.0, true),
    ('not wider: none', 1000.0, false),
  ]) {
    testWidgets(name, (tester) async {
      tester.view.physicalSize = Size(width, 400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: LazyDataTable(
            minWidth: 900,
            columns: const [
              DataColumn(label: Text('A'), columnWidth: FlexColumnWidth()),
            ],
            rowCount: 2,
            rowBuilder: (i) => DataRow(cells: [DataCell(Text('$i'))]),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final bar = find.byType(Scrollbar).first;
      expect(bar, shown ? (paints..rect()) : isNot(paints..rect()));
    });
  }
}
