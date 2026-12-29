// Add-product form guards (UX overhaul stage A, 2026-12-25): no preselected
// category, one question for a ฿0 price / 0 stock, no margin without a cost.

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/sync/sync_facade.dart';
import 'package:srisurart_pos/presentation/blocs/cart_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/pending_quote_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/ui_zoom_cubit.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/screens/products_screen.dart';
import 'package:srisurart_pos/presentation/widgets/ui_zoom.dart';

import 'support/fake_sync_facade.dart';
import 'support/stock_tasks.dart';

/// The add-product form's category Row overflows a few px in the test font
/// (pre-existing, see ipad_stock_entry_test.dart). Anything else fails.
void _allowCategoryOverflow(WidgetTester tester) {
  final e = tester.takeException();
  if (e == null) return;
  expect(e.toString(), contains('A RenderFlex overflowed by'));
}

Future<void> _settle(WidgetTester tester) async {
  await Future<void>.delayed(const Duration(milliseconds: 50));
  await tester.pumpAndSettle(const Duration(milliseconds: 100));
  _allowCategoryOverflow(tester);
}

Future<void> _pump(WidgetTester tester, AppDatabase db) async {
  tester.view.physicalSize = const Size(1180, 820);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MultiRepositoryProvider(
      providers: [
        ...repositoryProviders(db, useApiRepositories: false),
        RepositoryProvider<SyncFacade>.value(
          value: FakeSyncFacade(initialStatus: SyncStatus.online),
        ),
      ],
      child: MultiBlocProvider(
        providers: [
          BlocProvider<UiZoomCubit>(create: (_) => UiZoomCubit()),
          BlocProvider<PendingQuoteCubit>(create: (_) => PendingQuoteCubit()),
          BlocProvider<CartCubit>(create: (_) => CartCubit()),
        ],
        child: MaterialApp(
          builder: (context, child) => UiZoom(zoom: 1.0, child: child!),
          home: const Scaffold(body: ProductsScreen()),
        ),
      ),
    ),
  );
  await _settle(tester);
  await tester.tap(find.text('เพิ่มสินค้า'));
  await _settle(tester);
  expect(find.text('เพิ่มสินค้าใหม่'), findsOneWidget);
}

/// The text field next to the form label [label] (see ipad_stock_entry_test).
Finder _field(String label) {
  final labelText = find.descendant(
    of: find.byType(Dialog),
    matching: find.byWidgetPredicate((w) {
      if (w is! RichText) return false;
      final t = w.text.toPlainText();
      return t == label || t == '$label *';
    }),
  );
  final around = find.ancestor(
    of: labelText.first,
    matching: find.byWidgetPredicate((w) => w is Column || w is Row),
  );
  for (final e in around.evaluate()) {
    final f = find.descendant(
      of: find.byElementPredicate((x) => x == e),
      matching: find.byType(EditableText),
    );
    if (f.evaluate().isNotEmpty) return f.first;
  }
  throw StateError('no text field for "$label"');
}

String _text(WidgetTester tester, String label) =>
    tester.widget<EditableText>(_field(label)).controller.text;

Future<void> _type(WidgetTester tester, String label, String text) async {
  await tester.ensureVisible(_field(label));
  await tester.enterText(_field(label), text);
  await tester.pump();
  _allowCategoryOverflow(tester);
}

String? _category(WidgetTester tester) => tester
    .widget<DropdownButtonFormField<String>>(
      find.byType(DropdownButtonFormField<String>),
    )
    .initialValue;

Future<void> _pick(WidgetTester tester, String category) async {
  final dropdown = find.byType(DropdownButtonFormField<String>);
  await tester.ensureVisible(dropdown);
  await tester.tap(dropdown);
  await _settle(tester);
  await tester.tap(find.text(category).last);
  await _settle(tester);
}

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.tap(f);
  await _settle(tester);
}

final _save = find.byKey(const Key('product-save'));
final _saveNext = find.byKey(const Key('product-save-next'));
final _ask = find.byType(AlertDialog);
const _back = 'กลับไปแก้';
const _anyway = 'บันทึกเลย';
const _noCost = 'ยังไม่ใส่ราคาทุน';

void main() {
  setUpAll(() async {
    await initializeDateFormatting('th', null);
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  void formTest(
    String name,
    Future<void> Function(WidgetTester tester, AppDatabase db) body,
  ) => testWidgets(name, (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    await tester.runAsync(() async {
      await _pump(tester, db);
      await body(tester, db);
      await db.close();
    });
  });

  Future<ProductRow?> saved(AppDatabase db, String partNo) => (db.select(
    db.products,
  )..where((t) => t.partNo.equals(partNo))).getSingleOrNull();

  formTest('no category is preselected and saving needs one', (
    tester,
    db,
  ) async {
    expect(_category(tester), isNull);
    await _type(tester, 'รหัสสินค้า', 'CAT-1');
    await _type(tester, 'ชื่อ (TH)', 'กรอง');
    await _type(tester, 'ราคาขาย ฿ (รวม VAT)', '100');
    await _type(tester, 'สต็อก', '3');
    await _tap(tester, _save);
    expect(
      tester.widget<Text>(find.byKey(const Key('product-save-error'))).data,
      'กรุณาเลือกประเภทสินค้า',
    );
    expect(await saved(db, 'CAT-1'), isNull);

    await _pick(tester, 'เบรก');
    await _tap(tester, _save);
    expect(_ask, findsNothing, reason: 'priced and in stock: nothing to ask');
    expect((await saved(db, 'CAT-1'))!.category, 'เบรก');
  });

  formTest('บันทึกและเพิ่มต่อ does not carry the category', (tester, db) async {
    await _type(tester, 'รหัสสินค้า', 'CAT-2');
    await _type(tester, 'ชื่อ (TH)', 'กรอง');
    await _type(tester, 'ราคาขาย ฿ (รวม VAT)', '100');
    await _type(tester, 'สต็อก', '3');
    await _pick(tester, 'เบรก');
    await _tap(tester, _saveNext);
    expect(await saved(db, 'CAT-2'), isNotNull);
    expect(_category(tester), isNull);
  });

  formTest('฿0 and stock 0 are asked once, together, and do not block', (
    tester,
    db,
  ) async {
    await _type(tester, 'รหัสสินค้า', 'ZERO-1');
    await _type(tester, 'ชื่อ (TH)', 'กรอง');
    await _pick(tester, 'เบรก');
    await _tap(tester, _save);
    expect(_ask, findsOneWidget);
    expect(
      find.descendant(of: _ask, matching: find.textContaining('ราคาขาย ฿0')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: _ask, matching: find.textContaining('สต็อก 0')),
      findsOneWidget,
    );
    await tester.tap(find.text(_back));
    await _settle(tester);
    expect(await saved(db, 'ZERO-1'), isNull);
    expect(_text(tester, 'รหัสสินค้า'), 'ZERO-1');

    await _tap(tester, _save);
    await tester.tap(find.text(_anyway));
    await _settle(tester);
    expect(_ask, findsNothing);
    expect((await saved(db, 'ZERO-1'))!.price, 0);
  });

  formTest('only what is zero is asked about', (tester, db) async {
    await _type(tester, 'รหัสสินค้า', 'ZERO-2');
    await _type(tester, 'ชื่อ (TH)', 'กรอง');
    await _type(tester, 'ราคาขาย ฿ (รวม VAT)', '100');
    await _pick(tester, 'เบรก');
    await _tap(tester, _save);
    expect(
      find.descendant(of: _ask, matching: find.textContaining('สต็อก 0')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: _ask, matching: find.textContaining('ราคาขาย ฿0')),
      findsNothing,
    );
  });

  formTest('a missing cost shows no margin and no profit verdict', (
    tester,
    db,
  ) async {
    await _type(tester, 'ราคาขาย ฿ (รวม VAT)', '107');
    expect(find.text('100.0%'), findsNothing);
    expect(find.text('กำไรดี'), findsNothing);
    expect(find.text(_noCost), findsOneWidget);
    // Freight alone is not a cost.
    await _type(tester, 'ค่าขนส่ง ฿', '10');
    expect(find.text(_noCost), findsOneWidget);

    await _type(tester, 'ค่าขนส่ง ฿', '');
    await _type(tester, 'ราคาทุน ฿', '50');
    expect(find.text(_noCost), findsNothing);
    expect(find.text('50.0%'), findsOneWidget);
    expect(find.text('กำไรดี'), findsOneWidget);
  });

  formTest('creating a category clears the missing-category error', (
    tester,
    db,
  ) async {
    await _type(tester, 'รหัสสินค้า', 'CAT-3');
    await _type(tester, 'ชื่อ (TH)', 'กรอง');
    await _tap(tester, _save);
    expect(find.text('กรุณาเลือกประเภทสินค้า'), findsOneWidget);
    await tester.enterText(
      find.descendant(
        of: find.byType(Dialog),
        matching: find.widgetWithText(TextField, 'ใหม่…'),
      ),
      'กรองทุกชนิด',
    );
    await _tap(
      tester,
      find.descendant(
        of: find.byType(Dialog),
        matching: find.byIcon(Icons.add),
      ),
    );
    expect(_category(tester), 'กรองทุกชนิด');
    expect(find.text('กรุณาเลือกประเภทสินค้า'), findsNothing);
  });

  /// Closes the Add form and opens the Edit form of a product inserted now.
  Future<void> openEdit(
    WidgetTester tester,
    AppDatabase db, {
    required String category,
    double price = 100,
  }) async {
    await _tap(tester, find.text('ยกเลิก'));
    await db
        .into(db.products)
        .insert(
          ProductsCompanion.insert(
            id: 'p-edit',
            partNo: 'EDIT-1',
            name: 'Edit me',
            nameTH: 'แก้ฉัน',
            category: category,
            brand: '',
            price: price,
            cost: 50,
            stock: 0,
            minStock: 1,
          ),
        );
    // A fresh screen: the list is read when it opens.
    await tester.pumpWidget(const SizedBox());
    await _pump(tester, db);
    await _tap(tester, find.text('ยกเลิก'));
    await tester.enterText(find.byType(TextField).first, 'EDIT-1');
    await _settle(tester);
    await _tap(tester, find.text('แก้ฉัน'));
    expect(find.text('แก้ไขสินค้า'), findsOneWidget);
  }

  formTest('edit: a category no longer in the list is shown, not "เลือก…"', (
    tester,
    db,
  ) async {
    await openEdit(tester, db, category: 'หมวดที่ลบแล้ว');
    expect(_category(tester), 'หมวดที่ลบแล้ว');
    expect(
      find.descendant(
        of: find.byType(DropdownButtonFormField<String>),
        matching: find.text('หมวดที่ลบแล้ว'),
      ),
      findsOneWidget,
    );
    await _tap(tester, _save);
    expect(_ask, findsNothing);
    expect((await saved(db, 'EDIT-1'))!.category, 'หมวดที่ลบแล้ว');
  });

  formTest('edit: a price turned into ฿0 is asked about; stock is not', (
    tester,
    db,
  ) async {
    await openEdit(tester, db, category: 'เบรก');
    await _type(tester, 'ราคาขาย ฿ (รวม VAT)', '0');
    await _tap(tester, _save);
    expect(
      find.descendant(of: _ask, matching: find.textContaining('ราคาขาย ฿0')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: _ask, matching: find.textContaining('สต็อก 0')),
      findsNothing,
    );
    await tester.tap(find.text(_anyway));
    await _settle(tester);
    expect((await saved(db, 'EDIT-1'))!.price, 0);
  });

  formTest('edit: a price that was already ฿0 is not asked about', (
    tester,
    db,
  ) async {
    await openEdit(tester, db, category: 'เบรก', price: 0);
    await _type(tester, 'แบรนด์', 'NGK');
    await _tap(tester, _save);
    expect(_ask, findsNothing);
    expect((await saved(db, 'EDIT-1'))!.brand, 'NGK');
  });

  formTest('edit: only what was changed is written, a newer cost stays', (
    tester,
    db,
  ) async {
    await openEdit(tester, db, category: 'เบรก', price: 200);
    // While the form is open a purchase order moves the average cost, and
    // another till changes the price.
    await (db.update(db.products)..where((t) => t.partNo.equals('EDIT-1')))
        .write(const ProductsCompanion(cost: Value(130), price: Value(250)));
    await _type(tester, 'ชื่อ (TH)', 'ชื่อใหม่');
    await _tap(tester, _save);

    final row = (await saved(db, 'EDIT-1'))!;
    expect(row.nameTH, 'ชื่อใหม่');
    expect(row.cost, 130);
    expect(row.price, 250);
  });

  formTest('the price calculator gives no verdict without a cost', (
    tester,
    db,
  ) async {
    await _tap(tester, find.text('ยกเลิก'));
    await tapStockTask(tester, find.text('คำนวณราคา'));
    await _settle(tester);
    final inputs = find.byType(TextField);
    await tester.enterText(inputs.at(2), '107');
    await _settle(tester);
    expect(find.text('0.0%'), findsNothing);
    expect(find.text('ต่ำเกิน'), findsNothing);
    expect(find.text(_noCost), findsOneWidget);
    await tester.enterText(inputs.at(0), '50');
    await _settle(tester);
    expect(find.text('50.0%'), findsOneWidget);
    expect(find.text(_noCost), findsNothing);
  });
}
