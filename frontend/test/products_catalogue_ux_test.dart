// Catalogue UX polish (2026-10-11): presentation only — these pin the new
// affordances, not any data rule.
//  • 390 px shows product cards instead of a sideways-scrolling table.
//  • "ล้างตัวกรอง" brings a filtered list back to everything.
//  • The adjust-stock ± steps write the same signed text a user would type,
//    and บันทึก stays disabled until there is a whole number.

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/products_repository.dart';
import 'package:srisurart_pos/presentation/blocs/cart_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/pending_quote_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/ui_zoom_cubit.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/screens/products_screen.dart';
import 'package:srisurart_pos/presentation/widgets/lazy_data_table.dart';
import 'package:srisurart_pos/presentation/widgets/ui_zoom.dart';

import 'support/real_fonts.dart';
import 'support/stock_tasks.dart';

void main() {
  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  Future<void> pumpScreen(
    WidgetTester tester,
    AppDatabase db, {
    double zoom = 1,
    double textScale = 1,
  }) async {
    await tester.pumpWidget(
      MultiRepositoryProvider(
        providers: repositoryProviders(db, useApiRepositories: false),
        child: MultiBlocProvider(
          providers: [
            BlocProvider<UiZoomCubit>(create: (_) => UiZoomCubit()),
            BlocProvider<PendingQuoteCubit>(create: (_) => PendingQuoteCubit()),
            BlocProvider<CartCubit>(create: (_) => CartCubit()),
          ],
          child: MaterialApp(
            home: const Scaffold(body: ProductsScreen()),
            builder: (context, child) => MediaQuery.withClampedTextScaling(
              minScaleFactor: textScale,
              maxScaleFactor: textScale,
              child: UiZoom(zoom: zoom, child: child!),
            ),
          ),
        ),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
  }

  void setSize(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets('390 px: cards, filter count, clear filters', (tester) async {
    setSize(tester, const Size(390, 844));
    final db = AppDatabase(NativeDatabase.memory());
    await tester.runAsync(() async {
      await pumpScreen(tester, db);
      expect(find.byKey(const Key('products-card-list')), findsOneWidget);
      expect(find.byType(DataTable), findsNothing);
      expect(find.byKey(const Key('products-clear-filters')), findsNothing);

      final all = await ProductsRepository(db).getAll();
      await tester.enterText(find.byType(TextField).first, all.first.partNo);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('products-clear-filters')), findsOneWidget);
      expect(find.textContaining('จาก ${all.length} รายการ'), findsOneWidget);

      await tester.tap(find.byKey(const Key('products-clear-filters')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('products-clear-filters')), findsNothing);
      final field = tester.widget<TextField>(find.byType(TextField).first);
      expect(field.controller!.text, isEmpty);
      expect(tester.takeException(), isNull);
      await db.close();
    });
  });

  testWidgets('tablet keeps the table', (tester) async {
    setSize(tester, const Size(1280, 900));
    final db = AppDatabase(NativeDatabase.memory());
    await tester.runAsync(() async {
      await pumpScreen(tester, db);
      expect(find.byType(LazyDataTable), findsOneWidget);
      expect(find.byKey(const Key('products-card-list')), findsNothing);
      await db.close();
    });
  });

  testWidgets('adjust stock: ± steps fill the signed amount', (tester) async {
    // Wide enough that the test font (every glyph a full square) still
    // keeps the row actions on screen.
    setSize(tester, const Size(2000, 1200));
    final db = AppDatabase(NativeDatabase.memory());
    await tester.runAsync(() async {
      await pumpScreen(tester, db);
      await tester.tap(find.text('ปรับสต็อก').first);
      await tester.pumpAndSettle();

      ButtonStyleButton save() => tester.widget<ButtonStyleButton>(
        find.ancestor(
          of: find.descendant(
            of: find.byType(Dialog),
            matching: find.text('บันทึก'),
          ),
          matching: find.bySubtype<ButtonStyleButton>(),
        ),
      );
      expect(save().onPressed, isNull);

      TextField delta() => tester.widget<TextField>(
        find.descendant(
          of: find.byType(Dialog),
          matching: find.byType(TextField),
        ).first,
      );

      await tester.tap(find.byKey(const Key('adjust-step-5')));
      await tester.pump();
      expect(delta().controller!.text, '+5');
      await tester.tap(find.byKey(const Key('adjust-step--10')));
      await tester.pump();
      expect(delta().controller!.text, '-5');
      expect(save().onPressed, isNotNull);

      await tester.tap(find.text('ยกเลิก').last);
      await tester.pumpAndSettle();
      await db.close();
    });
  });

  // The suppliers tab's "ตามสินค้า" view stacks its product picker above the
  // detail on a narrow logical screen; it must not overflow at whole-screen
  // zoom or 390 px. (The default supplier-first view: suppliers_tab_test.dart.)
  for (final (label, size, zoom) in const [
    ('zoom3x-fullhd', Size(1920, 1080), 3.0),
    ('zoom2x-laptop', Size(1366, 768), 2.0),
    // Narrow AND short: the stacked layout under the tightest zoom.
    ('zoom3x-laptop', Size(1366, 768), 3.0),
    ('phone390', Size(390, 844), 1.0),
  ]) {
    testWidgets('suppliers tab at $label renders without exception', (
      tester,
    ) async {
      setSize(tester, size);
      final db = AppDatabase(NativeDatabase.memory());
      Object? caught;
      await tester.runAsync(() async {
        await pumpScreen(tester, db, zoom: zoom);
        await tapStockTask(tester, find.text('ซัพพลายเออร์'));
        for (var i = 0; i < 3; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await tester.pumpAndSettle(const Duration(milliseconds: 100));
        }
        await tester.tap(find.text('ตามสินค้า'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('suppliers-product-list')), findsOneWidget);
        caught = tester.takeException();
        await db.close();
      });
      expect(caught, isNull, reason: 'suppliers tab threw at $label');
    });
  }

  testWidgets('label printer: quick chips say they act on every product '
      'while a search is on', (tester) async {
    setSize(tester, const Size(1280, 900));
    final db = AppDatabase(NativeDatabase.memory());
    await tester.runAsync(() async {
      await pumpScreen(tester, db);
      final total = (await ProductsRepository(db).getAll()).length;
      await tapStockTask(tester, find.text('พิมพ์ป้าย'));
      await tester.pumpAndSettle();
      expect(find.text('เลือกทั้งหมด'), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('label-printer-search')),
        'zz',
      );
      await tester.pump();
      expect(find.text('เลือกทั้งหมด (ทั้งหมด $total)'), findsOneWidget);
      expect(find.textContaining('สต็อกต่ำ (ทั้งหมด '), findsOneWidget);
      await db.close();
    });
  });

  for (final (size, textScale) in [
    (const Size(320, 568), 1.5),
    (const Size(375, 667), 2.0),
    (const Size(667, 375), 1.0),
    (const Size(820, 1180), 1.5),
  ]) {
    testWidgets('จัดการประเภท with 30 categories fits $size at $textScale', (
      tester,
    ) async {
      await loadRealFonts();
      setSize(tester, size);
      final db = AppDatabase(NativeDatabase.memory());
      await tester.runAsync(() async {
        final repo = ProductsRepository(db);
        for (var i = 0; i < 25; i++) {
          await repo.addCategory('ประเภทสินค้า $i');
        }
        await pumpScreen(tester, db, textScale: textScale);
        await tapStockTask(tester, find.text('จัดการประเภท'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final close = find.byTooltip('ปิด');
        expect(close.hitTestable(), findsOneWidget, reason: 'opened in sight');

        final field = find.widgetWithText(TextField, 'ประเภทใหม่…');
        await tester.ensureVisible(field);
        await tester.pumpAndSettle();
        await tester.enterText(field, 'ใหม่');
        await tester.ensureVisible(find.text('+ เพิ่ม'));
        await tester.tap(find.text('+ เพิ่ม'));
        await tester.pumpAndSettle();
        expect(await repo.getCategories(), contains('ใหม่'));

        await tester.ensureVisible(close);
        await tester.pumpAndSettle();
        await tester.tap(close);
        await tester.pumpAndSettle();
        expect(field, findsNothing);
        expect(tester.takeException(), isNull);
        await db.close();
      });
    });
  }
}
