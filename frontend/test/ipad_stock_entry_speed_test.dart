// iPad stock entry, fewer taps per product (UX review "Tier 1", 2026-11-30).
// The owner keys in the whole catalogue on an iPad:
//
// - บันทึกและเพิ่มต่อ saves and resets the Add form in place (category and
//   brand kept), one product per tap, and the list reloads once on close.
// - A scanned part number that already exists says so at once, with a way to
//   open that product; a new one moves on to ชื่อ (EN).
// - A search with no result offers to add a product with that code.
// - A selling price of ฿0 is flagged (warned, never blocked).
// - Number fields select their text on focus, so typing replaces "0" / "1";
//   ค่าขนส่ง (not saved anywhere) is out of the Next order.
// - แบรนด์ suggests the brands already in the list (free text still allowed).

import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:srisurart_pos/core/theme/app_colors.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/products_repository.dart';
import 'package:srisurart_pos/data/sync/sync_facade.dart';
import 'package:srisurart_pos/presentation/blocs/cart_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/pending_quote_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/ui_zoom_cubit.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/screens/products_screen.dart';
import 'package:srisurart_pos/presentation/widgets/barcode_scan_button.dart';
import 'package:srisurart_pos/presentation/widgets/lazy_data_table.dart';
import 'package:srisurart_pos/presentation/widgets/ui_zoom.dart';

import 'support/fake_sync_facade.dart';
import 'support/product_form.dart';

const _landscape = Size(1180, 820);
const _portrait = Size(820, 1180);

/// Counts list loads and adds; [gate] holds every add (a slow link).
class _CountingProducts extends ProductsRepository {
  _CountingProducts(super.db);
  Completer<void>? gate;
  int adds = 0;
  int loads = 0;

  @override
  Future<List<ProductRow>> getAll() {
    loads++;
    return super.getAll();
  }

  @override
  Future<ProductRow?> add(ProductsCompanion data) async {
    adds++;
    if (gate != null) await gate!.future;
    return super.add(data);
  }
}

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

Future<void> _pump(
  WidgetTester tester,
  AppDatabase db, {
  Size screen = _landscape,
  ProductsRepository? products,
  SyncStatus status = SyncStatus.online,
}) async {
  tester.view.physicalSize = screen;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MultiRepositoryProvider(
      providers: [
        ...repositoryProviders(db, useApiRepositories: false),
        if (products != null)
          RepositoryProvider<ProductsRepository>.value(value: products),
        RepositoryProvider<SyncFacade>.value(
          value: FakeSyncFacade(initialStatus: status),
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
}

Future<void> _openAdd(WidgetTester tester) async {
  await tester.tap(find.text('เพิ่มสินค้า'));
  await _settle(tester);
  expect(find.text('เพิ่มสินค้าใหม่'), findsOneWidget);
}

/// The text field next to the form label [label] (see ipad_stock_entry_test).
Finder _field(String label) {
  final labelF = find.descendant(
    of: find.byType(Dialog),
    matching: find.byWidgetPredicate((w) {
      if (w is! RichText) return false;
      final t = w.text.toPlainText();
      return t == label || t == '$label *';
    }),
  );
  final around = find.ancestor(
    of: labelF.first,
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

EditableText _edit(WidgetTester tester, String label) =>
    tester.widget<EditableText>(_field(label));

String _text(WidgetTester tester, String label) =>
    _edit(tester, label).controller.text;

Future<void> _type(WidgetTester tester, String label, String text) async {
  await tester.ensureVisible(_field(label));
  await tester.enterText(_field(label), text);
  await tester.pump();
  _allowCategoryOverflow(tester);
}

final _saveNext = find.byKey(const Key('product-save-next'));

Future<void> _tapSaveNext(WidgetTester tester) async {
  await tester.ensureVisible(_saveNext);
  await tester.tap(_saveNext);
  await _settle(tester);
}

Future<ProductRow?> _byPartNo(AppDatabase db, String partNo) => (db.select(
  db.products,
)..where((t) => t.partNo.equals(partNo))).getSingleOrNull();

Future<ProductRow> _insert(
  AppDatabase db, {
  required String partNo,
  double price = 100,
  String brand = '',
}) async {
  final cat = (await ProductsRepository(db).getCategories()).first;
  return (await ProductsRepository(db).add(
    ProductsCompanion.insert(
      id: '',
      partNo: partNo,
      name: 'Test $partNo',
      nameTH: 'ทดสอบ $partNo',
      category: cat,
      brand: brand,
      price: price,
      cost: 10,
      stock: 3,
      minStock: 1,
    ),
  ))!;
}

void main() {
  setUpAll(() async {
    await initializeDateFormatting('th', null);
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  final savedScanner = barcodeScanner;
  tearDown(() => barcodeScanner = savedScanner);

  group('บันทึกและเพิ่มต่อ', () {
    testWidgets('two products in a row; the brand is kept, the rest '
        '(category too) is cleared', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      await tester.runAsync(() async {
        final cats = await ProductsRepository(db).getCategories();
        final cat = cats[1]; // not the default first one
        await _pump(tester, db);
        await _openAdd(tester);

        // Pick the category.
        final dropdown = find.descendant(
          of: find.byType(Dialog),
          matching: find.byType(DropdownButtonFormField<String>),
        );
        await tester.ensureVisible(dropdown);
        await tester.tap(dropdown);
        await _settle(tester);
        await tester.tap(find.text(cat).last);
        await _settle(tester);

        await _type(tester, 'รหัสสินค้า', 'NEXT-001');
        await _type(tester, 'ชื่อ (TH)', 'ผ้าเบรกหน้า');
        await _type(tester, 'แบรนด์', 'Bendix');
        await _type(tester, 'ใช้กับรถรุ่น', 'Hilux');
        await _type(tester, 'สต็อก', '4');
        await _type(tester, 'สต็อกขั้นต่ำ', '2');
        await _type(tester, 'ราคาทุน ฿', '300');
        await _type(tester, 'ราคาขาย ฿ (รวม VAT)', '450');
        await _tapSaveNext(tester);

        final first = await _byPartNo(db, 'NEXT-001');
        expect(first, isNotNull);
        expect(first!.category, cat);
        expect(first.brand, 'Bendix');
        expect(first.stock, 4);
        expect(first.price, 450);

        // Still the Add form, reset for the next product.
        expect(find.text('เพิ่มสินค้าใหม่'), findsOneWidget);
        expect(find.text('บันทึก ผ้าเบรกหน้า แล้ว'), findsOneWidget);
        expect(_text(tester, 'รหัสสินค้า'), '');
        expect(_text(tester, 'ชื่อ (EN)'), '');
        expect(_text(tester, 'ชื่อ (TH)'), '');
        expect(_text(tester, 'ใช้กับรถรุ่น'), '');
        expect(_text(tester, 'สต็อก'), '0');
        expect(_text(tester, 'สต็อกขั้นต่ำ'), '1'); // owner 2026-11-30 (was 5)
        expect(_text(tester, 'ราคาทุน ฿'), '');
        expect(_text(tester, 'ราคาขาย ฿ (รวม VAT)'), '');
        expect(_text(tester, 'แบรนด์'), 'Bendix');
        expect(
          tester
              .widget<DropdownButtonFormField<String>>(dropdown)
              .initialValue,
          isNull,
        );
        // A fresh add: the part number is editable again, no red markers.
        expect(_edit(tester, 'รหัสสินค้า').readOnly, isFalse);
        expect(find.text('จำเป็นต้องกรอก'), findsNothing);

        await _type(tester, 'รหัสสินค้า', 'NEXT-002');
        await _type(tester, 'ชื่อ (EN)', 'Rear pad');
        pickFirstCategory(tester);
        await _tapSaveNext(tester);
        await tester.tap(find.text('บันทึกเลย')); // ฿0 and stock 0
        await _settle(tester);
        final second = await _byPartNo(db, 'NEXT-002');
        expect(second, isNotNull);
        expect(second!.category, cats.first);
        expect(second.brand, 'Bendix');
        expect(second.stock, 0);
        expect(second.minStock, 1);
        expect(find.text('บันทึก Rear pad แล้ว'), findsOneWidget);
        expect(find.text('บันทึก ผ้าเบรกหน้า แล้ว'), findsNothing);
        await db.close();
      });
    });

    testWidgets('a double tap during a slow save adds one product', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      final repo = _CountingProducts(db)..gate = Completer<void>();
      await tester.runAsync(() async {
        await _pump(tester, db, products: repo);
        await _openAdd(tester);
        await completeProductForm(tester);
        await _type(tester, 'รหัสสินค้า', 'NEXT-DBL');
        await _type(tester, 'ชื่อ (TH)', 'กรองอากาศ');
        await tester.ensureVisible(_saveNext);
        await tester.tap(_saveNext);
        await tester.pump();
        expect(
          tester.widget<ButtonStyleButton>(_saveNext).onPressed,
          isNull,
          reason: 'held while saving',
        );
        await tester.tap(_saveNext, warnIfMissed: false);
        await tester.tap(
          find.byKey(const Key('product-save')),
          warnIfMissed: false,
        );
        await tester.pump();
        repo.gate!.complete();
        await _settle(tester);
        expect(repo.adds, 1);
        expect(
          await (db.select(
            db.products,
          )..where((t) => t.partNo.equals('NEXT-DBL'))).get(),
          hasLength(1),
        );
        expect(_text(tester, 'รหัสสินค้า'), '');
        await db.close();
      });
    });

    testWidgets('the list reloads once when the dialog closes', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final repo = _CountingProducts(db);
      await tester.runAsync(() async {
        await _pump(tester, db, products: repo);
        await _openAdd(tester);
        final before = repo.loads;
        for (final code in ['NEXT-L1', 'NEXT-L2']) {
          await completeProductForm(tester);
          await _type(tester, 'รหัสสินค้า', code);
          await _type(tester, 'ชื่อ (TH)', 'ชิ้น $code');
          await _tapSaveNext(tester);
        }
        expect(repo.loads, before, reason: 'no reload while adding');
        await tester.tap(
          find.descendant(
            of: find.byType(Dialog),
            matching: find.text('ยกเลิก'),
          ),
        );
        await _settle(tester);
        expect(find.byType(Dialog), findsNothing);
        expect(repo.loads, before + 1);
        // New goods are last, and only the rows on screen are built.
        await tester.drag(find.byType(LazyDataTable), const Offset(0, -3000));
        await _settle(tester);
        expect(find.text('NEXT-L1'), findsOneWidget);
        expect(find.text('NEXT-L2'), findsOneWidget);
        await db.close();
      });
    });

    testWidgets('the reset scrolls the form back to รหัสสินค้า', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      await tester.runAsync(() async {
        await _pump(tester, db);
        await _openAdd(tester);
        await completeProductForm(tester);
        await _type(tester, 'รหัสสินค้า', 'NEXT-TOP');
        await _type(tester, 'ชื่อ (TH)', 'ลูกปืน');
        await _type(tester, 'ราคาขาย ฿ (รวม VAT)', '80'); // scrolls down
        final body = find
            .ancestor(
              of: _field('รหัสสินค้า'),
              matching: find.byType(SingleChildScrollView),
            )
            .first;
        final scroll = tester.widget<SingleChildScrollView>(body);
        expect(
          scroll.controller?.offset ?? 1,
          greaterThan(0),
          reason: 'the price box is below the fold',
        );
        await _tapSaveNext(tester);
        expect(scroll.controller!.offset, 0);
        final r = tester.getRect(_field('รหัสสินค้า'));
        final view = tester.getRect(body);
        expect(
          r.top >= view.top && r.bottom <= view.bottom,
          isTrue,
          reason: 'รหัสสินค้า $r outside the form view $view',
        );
        await db.close();
      });
    });

    testWidgets('fields are read-only while a save runs (typing is not lost '
        'to the reset)', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final repo = _CountingProducts(db)..gate = Completer<void>();
      await tester.runAsync(() async {
        await _pump(tester, db, products: repo);
        await _openAdd(tester);
        await completeProductForm(tester);
        await _type(tester, 'รหัสสินค้า', 'NEXT-RO');
        await _type(tester, 'ชื่อ (TH)', 'ยางรัด');
        await tester.ensureVisible(_saveNext);
        await tester.tap(_saveNext);
        await tester.pump();
        for (final l in [
          'รหัสสินค้า',
          'ชื่อ (EN)',
          'แบรนด์',
          'สต็อก',
          'ราคาขาย ฿ (รวม VAT)',
        ]) {
          expect(_edit(tester, l).readOnly, isTrue, reason: l);
        }
        repo.gate!.complete();
        await _settle(tester);
        expect(_edit(tester, 'ชื่อ (EN)').readOnly, isFalse);
        await db.close();
      });
    });

    testWidgets('a brand saved here is suggested for the next product', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      await tester.runAsync(() async {
        await _pump(tester, db);
        await _openAdd(tester);
        await completeProductForm(tester);
        await _type(tester, 'รหัสสินค้า', 'NEXT-BR');
        await _type(tester, 'ชื่อ (TH)', 'หลอดไฟ');
        await _type(tester, 'แบรนด์', 'Zzlite');
        await _tapSaveNext(tester);
        await _type(tester, 'แบรนด์', 'zzl');
        expect(find.byKey(const Key('brand-option-Zzlite')), findsOneWidget);
        await db.close();
      });
    });

    testWidgets('not on the Edit dialog', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      await tester.runAsync(() async {
        await _pump(tester, db);
        final edit = find.byTooltip('แก้ไข').first;
        await tester.ensureVisible(edit);
        await _settle(tester);
        await tester.tap(edit);
        await _settle(tester);
        expect(find.text('แก้ไขสินค้า'), findsOneWidget);
        expect(_saveNext, findsNothing);
        await db.close();
      });
    });
  });

  group('scan in the Add dialog', () {
    Finder scanButton() => find.descendant(
      of: find.byType(Dialog),
      matching: find.byType(BarcodeScanButton),
    );

    testWidgets('an existing code is said at once, with a button to its Edit', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      await tester.runAsync(() async {
        final existing = await _insert(db, partNo: 'SCAN-OLD');
        barcodeScanner = (_) async => 'scan-old';
        await _pump(tester, db);
        await _openAdd(tester);
        await tester.tap(scanButton());
        await _settle(tester);
        expect(_text(tester, 'รหัสสินค้า'), 'scan-old');
        expect(
          find.descendant(
            of: find.byType(Dialog),
            matching: find.text('รหัส "scan-old" มีอยู่แล้วในระบบ'),
          ),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('product-scan-open-existing')));
        await _settle(tester);
        expect(find.text('แก้ไขสินค้า'), findsOneWidget);
        expect(find.text('เพิ่มสินค้าใหม่'), findsNothing);
        expect(_text(tester, 'รหัสสินค้า'), existing.partNo);
        await db.close();
      });
    });

    testWidgets('a new code moves the focus to ชื่อ (EN)', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      await tester.runAsync(() async {
        barcodeScanner = (_) async => '  SCAN-NEW-1 ';
        await _pump(tester, db);
        await _openAdd(tester);
        await tester.tap(scanButton());
        await _settle(tester);
        expect(_text(tester, 'รหัสสินค้า'), 'SCAN-NEW-1');
        expect(_edit(tester, 'ชื่อ (EN)').focusNode.hasFocus, isTrue);
        expect(find.textContaining('มีอยู่แล้วในระบบ'), findsNothing);
        await db.close();
      });
    });
  });

  group('search with no result', () {
    Future<void> search(WidgetTester tester, String q) async {
      await tester.enterText(
        find.widgetWithText(TextField, 'ค้นหา ชื่อ / รหัส…'),
        q,
      );
      await _settle(tester);
    }

    final addHere = find.byKey(const Key('products-add-from-search'));

    testWidgets('เพิ่มสินค้ารหัสนี้ opens Add with the code filled in', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      await tester.runAsync(() async {
        await _pump(tester, db);
        await search(tester, '  ZZ-404 ');
        expect(find.text('ไม่พบสินค้า'), findsOneWidget);
        expect(find.text('เพิ่มสินค้ารหัสนี้'), findsOneWidget);
        await tester.tap(addHere);
        await _settle(tester);
        expect(find.text('เพิ่มสินค้าใหม่'), findsOneWidget);
        expect(_text(tester, 'รหัสสินค้า'), 'ZZ-404');
        await db.close();
      });
    });

    testWidgets('not offered when products cannot be added (offline)', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      await tester.runAsync(() async {
        await _pump(tester, db, status: SyncStatus.degraded);
        await search(tester, 'ZZ-404');
        expect(find.text('ไม่พบสินค้า'), findsOneWidget);
        expect(addHere, findsNothing);
        await db.close();
      });
    });
  });

  group('price ฿0', () {
    for (final (name, size) in [('table', _landscape), ('card', _portrait)]) {
      testWidgets('$name: a ฿0 price is red with ยังไม่ตั้งราคา', (
        tester,
      ) async {
        final db = AppDatabase(NativeDatabase.memory());
        await tester.runAsync(() async {
          final free = await _insert(db, partNo: 'ZERO-1', price: 0);
          final priced = await _insert(db, partNo: 'PRICED-1', price: 99);
          await _pump(tester, db, screen: size);
          final flag = find.byKey(Key('price-unset-${free.id}'));
          final search = find.widgetWithText(TextField, 'ค้นหา ชื่อ / รหัส…');
          await tester.enterText(search, 'PRICED-1');
          await _settle(tester);
          expect(find.text('Test PRICED-1'), findsOneWidget);
          expect(find.byKey(Key('price-unset-${priced.id}')), findsNothing);
          await tester.enterText(search, 'ZERO-1');
          await _settle(tester);
          expect(flag, findsOneWidget);
          expect(
            find.descendant(of: flag, matching: find.text('ยังไม่ตั้งราคา')),
            findsOneWidget,
          );
          final price = tester.widget<Text>(
            find.descendant(of: flag, matching: find.text('฿0')),
          );
          expect(price.style?.color, AppColors.error);
          await db.close();
        });
      });
    }

    testWidgets('dialog: warns under ราคาขาย while it is 0, asks, never blocks', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      await tester.runAsync(() async {
        await _pump(tester, db);
        await _openAdd(tester);
        final warn = find.byKey(const Key('product-price-unset'));
        expect(warn, findsOneWidget, reason: 'blank = ฿0');
        await _type(tester, 'ราคาขาย ฿ (รวม VAT)', '120');
        expect(warn, findsNothing);
        await _type(tester, 'ราคาขาย ฿ (รวม VAT)', '0');
        expect(warn, findsOneWidget);
        await _type(tester, 'รหัสสินค้า', 'ZERO-SAVE');
        await _type(tester, 'ชื่อ (TH)', 'ยังไม่มีราคา');
        pickFirstCategory(tester);
        await tester.tap(find.byKey(const Key('product-save')));
        await _settle(tester);
        await tester.tap(find.text('บันทึกเลย'));
        await _settle(tester);
        expect(find.byType(Dialog), findsNothing);
        expect((await _byPartNo(db, 'ZERO-SAVE'))!.price, 0);
        await db.close();
      });
    });
  });

  group('number fields', () {
    bool allSelected(WidgetTester tester, String label) {
      final e = _edit(tester, label);
      final s = e.controller.selection;
      return e.controller.text.isNotEmpty &&
          s.start == 0 &&
          s.end == e.controller.text.length;
    }

    // iPad Safari runs the web build as iOS; the shop PC as Windows.
    final platforms = TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.windows,
    });

    testWidgets(
      'a tap selects the whole number (typing replaces 0 / 1)',
      variant: platforms,
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        await tester.runAsync(() async {
          await _pump(tester, db);
          await _openAdd(tester);
          for (final l in ['สต็อก', 'สต็อกขั้นต่ำ']) {
            await tester.ensureVisible(_field(l));
            await tester.tap(_field(l));
            await _settle(tester);
            expect(allSelected(tester, l), isTrue, reason: l);
          }
          await db.close();
        });
      },
    );

    testWidgets(
      'a slow mouse click still ends with the number selected',
      variant: platforms,
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        await tester.runAsync(() async {
          await _pump(tester, db);
          await _openAdd(tester);
          await _type(tester, 'ราคาทุน ฿', '250');
          await tester.ensureVisible(_field('สต็อก'));
          await tester.tap(_field('สต็อก'));
          await _settle(tester);
          await tester.ensureVisible(_field('ราคาทุน ฿'));
          await _settle(tester);
          final g = await tester.startGesture(
            tester.getCenter(_field('ราคาทุน ฿')),
            kind: PointerDeviceKind.mouse,
          );
          await tester.pump(const Duration(milliseconds: 120));
          await g.up();
          await _settle(tester);
          expect(_edit(tester, 'ราคาทุน ฿').focusNode.hasFocus, isTrue);
          expect(allSelected(tester, 'ราคาทุน ฿'), isTrue);
          await db.close();
        });
      },
    );

    testWidgets('Next selects the number it lands on; ค่าขนส่ง is skipped', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      await tester.runAsync(() async {
        await _pump(tester, db);
        await _openAdd(tester);
        await _type(tester, 'ราคาทุน ฿', '120');
        // Order since 2026-11-30: ราคาขาย → ราคาทุน → สต็อก → … → สต็อกขั้นต่ำ.
        await tester.ensureVisible(_field('ราคาขาย ฿ (รวม VAT)'));
        await tester.tap(_field('ราคาขาย ฿ (รวม VAT)'));
        await _settle(tester);
        await tester.testTextInput.receiveAction(TextInputAction.next);
        await _settle(tester);
        expect(_edit(tester, 'ราคาทุน ฿').focusNode.hasFocus, isTrue);
        expect(allSelected(tester, 'ราคาทุน ฿'), isTrue);
        await tester.testTextInput.receiveAction(TextInputAction.next);
        await _settle(tester);
        expect(
          _edit(tester, 'สต็อก').focusNode.hasFocus,
          isTrue,
          reason: 'Next from ราคาทุน skips ค่าขนส่ง',
        );
        expect(allSelected(tester, 'สต็อก'), isTrue);
        await tester.testTextInput.receiveAction(TextInputAction.next);
        await _settle(tester);
        await tester.testTextInput.receiveAction(TextInputAction.next);
        await _settle(tester);
        expect(allSelected(tester, 'สต็อกขั้นต่ำ'), isTrue);
        // ค่าขนส่ง itself still works and still feeds the margin.
        expect(_field('ค่าขนส่ง ฿'), findsOneWidget);
        await db.close();
      });
    });
  });

  group('แบรนด์ suggestions', () {
    testWidgets('a known brand is suggested (case-insensitive contains); '
        'free text and Next still work', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      await tester.runAsync(() async {
        await _insert(db, partNo: 'BR-1', brand: 'Denso');
        await _pump(tester, db);
        await _openAdd(tester);
        await _type(tester, 'แบรนด์', 'ens');
        final option = find.byKey(const Key('brand-option-Denso'));
        expect(option, findsOneWidget);
        // The list sits under the field, no wider than it, inside the dialog.
        final fieldRect = tester.getRect(_field('แบรนด์'));
        final optRect = tester.getRect(option);
        final dialog = tester.getRect(find.byType(Dialog));
        expect(optRect.left, greaterThanOrEqualTo(fieldRect.left - 16));
        expect(optRect.right, lessThanOrEqualTo(fieldRect.right + 16));
        expect(optRect.top, greaterThanOrEqualTo(fieldRect.bottom - 1));
        expect(optRect.right, lessThanOrEqualTo(dialog.right));

        // A refusal shown meanwhile is cleared by picking a suggestion too.
        await tester.tap(find.byKey(const Key('product-save')));
        await _settle(tester);
        final refusal = find.byKey(const Key('product-save-error'));
        expect(refusal, findsOneWidget);
        expect(option, findsOneWidget, reason: 'the list is still open');
        await tester.tap(option);
        await _settle(tester);
        expect(_text(tester, 'แบรนด์'), 'Denso');
        expect(refusal, findsNothing);

        // A new brand is kept as typed; Next goes on to ราคาขาย (the
        // owner's order since 2026-11-30).
        await _type(tester, 'แบรนด์', 'Densoo Plus');
        await tester.testTextInput.receiveAction(TextInputAction.next);
        await _settle(tester);
        expect(_text(tester, 'แบรนด์'), 'Densoo Plus');
        expect(_edit(tester, 'ราคาขาย ฿ (รวม VAT)').focusNode.hasFocus, isTrue);
        await db.close();
      });
    });
  });
}
