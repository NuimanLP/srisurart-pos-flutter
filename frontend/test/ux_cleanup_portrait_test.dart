// iPad portrait (834x1194) and dark mode, UX stage E: controls that ran off
// the edge and text that vanished on the dark page.

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:srisurart_pos/presentation/widgets/list_page.dart';
import 'package:srisurart_pos/core/theme/app_theme.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/sync/sync_facade.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/screens/customers_screen.dart';
import 'package:srisurart_pos/presentation/screens/mechanics_screen.dart';
import 'package:srisurart_pos/presentation/screens/products_screen.dart';
import 'package:srisurart_pos/presentation/screens/vehicle_search_screen.dart';

/// Content width of a screen beside the menu rail, iPad portrait.
const _portrait = Size(746, 1000);

Future<void> _pump(
  WidgetTester tester,
  Widget screen, {
  ThemeData? theme,
  Size size = _portrait,
  double textScale = 1,
  Future<void> Function(AppDatabase db)? seed,
}) async {
  tester.view.physicalSize = size;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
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
      child: MaterialApp(theme: theme ?? AppTheme.light, home: screen),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('ลูกค้า: แก้ไข and ลบ are on screen in portrait', (tester) async {
    await _pump(tester, const CustomersScreen());
    await tester.tap(find.byType(NameCell).first); // they are in the open row
    await tester.pumpAndSettle();
    for (final label in ['แก้ไข', 'ลบลูกค้า']) {
      expect(find.text(label), findsOneWidget);
      for (final e in find.text(label).evaluate()) {
        final box = e.renderObject! as RenderBox;
        final right = box.localToGlobal(box.size.topRight(Offset.zero)).dx;
        expect(right, lessThanOrEqualTo(_portrait.width), reason: label);
      }
    }
  });

  testWidgets('ช่าง: a phone number stays on one line in portrait', (
    tester,
  ) async {
    await _pump(tester, const MechanicsScreen());
    final phone = find.textContaining('081-555-1111');
    expect(phone, findsOneWidget);
    expect(tester.getSize(phone).height, lessThan(26));
  });

  testWidgets('ช่าง: a six-figure debt over the limit stays in its column', (
    tester,
  ) async {
    await _pump(
      tester,
      const MechanicsScreen(),
      seed: (db) => db
          .update(db.mechanics)
          .write(
            const MechanicsCompanion(
              totalSales: Value(125430.75),
              creditBalance: Value(125000.75),
              creditLimit: Value(100000),
            ),
          ),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('เกินวงเงิน'), findsWidgets);
  });

  // iPad landscape, 1.25x text, both banners up and the keyboard open leaves
  // about this much under the top bar: the search part alone was taller.
  testWidgets('ค้นหารุ่น: no overflow above the keyboard', (tester) async {
    await _pump(
      tester,
      const VehicleSearchScreen(),
      size: const Size(1122, 200),
      textScale: 1.25,
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Toyota Hilux'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('พบ', findRichText: true), findsOneWidget);
  });

  // The category colours are dark (navy, purple …), and so is the page.
  testWidgets('สินค้า, dark mode: category chips and buttons are readable', (
    tester,
  ) async {
    await _pump(tester, const ProductsScreen(), theme: AppTheme.dark);
    final page = AppTheme.dark.colorScheme.surface;
    double contrast(Color a, Color b) {
      final x = a.computeLuminance() + 0.05, y = b.computeLuminance() + 0.05;
      return x > y ? x / y : y / x;
    }

    for (final label in [
      'เครื่องยนต์',
      'ไฟฟ้า',
      'น้ำมัน',
      'เบรก',
      'ตัวถัง',
      'ตรวจนับสต็อก',
      'เลือกเพื่อลบ',
    ]) {
      final button = find.ancestor(
        of: find.text(label),
        matching: find.bySubtype<OutlinedButton>(),
      );
      final style = tester.widget<OutlinedButton>(button.first).style!;
      final color = style.foregroundColor!.resolve({})!;
      expect(contrast(color, page), greaterThan(4.5), reason: label);
    }
    // The filled print button has to stand out from the page, not only its label.
    final print = tester.widget<FilledButton>(
      find
          .ancestor(
            of: find.text('พิมพ์ป้าย'),
            matching: find.bySubtype<FilledButton>(),
          )
          .first,
    );
    final fill = print.style!.backgroundColor!.resolve({})!;
    expect(contrast(fill, page), greaterThan(3));
  });

  // Last: it loads the real font, whose widths decide what fits.
  for (final scale in [1.0, 1.25]) {
    testWidgets('สินค้า: all four tabs fit in portrait, text x$scale', (
      tester,
    ) async {
      final font = FontLoader('Sarabun');
      for (final weight in ['Regular', 'Bold']) {
        font.addFont(rootBundle.load('assets/fonts/Sarabun-$weight.ttf'));
      }
      await font.load();
      await _pump(tester, const ProductsScreen(), textScale: scale);
      final search = tester.getRect(
        find
            .ancestor(
              of: find.text('ค้นหาตามรุ่นรถ'),
              matching: find.bySubtype<FilledButton>(),
            )
            .first,
      );
      for (final label in [
        'สต็อก',
        'คำนวณราคา',
        'ซัพพลายเออร์',
        'รายงานสต็อก',
      ]) {
        final tab = tester.getRect(find.widgetWithText(Tab, label));
        expect(tab.right, lessThan(search.left), reason: label);
      }
    });
  }
}
