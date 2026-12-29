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
import 'package:srisurart_pos/presentation/widgets/app_button.dart';
import 'package:srisurart_pos/presentation/widgets/page_controls.dart';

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

  testWidgets('สินค้า, dark mode: the filters and the งานสต็อก menu are readable', (
    tester,
  ) async {
    await _pump(tester, const ProductsScreen(), theme: AppTheme.dark);
    double contrast(Color a, Color b) {
      final x = a.computeLuminance() + 0.05, y = b.computeLuminance() + 0.05;
      return x > y ? x / y : y / x;
    }

    void readable(Finder button) {
      final text = tester.widget<RichText>(
        find.descendant(of: button, matching: find.byType(RichText)).first,
      );
      final fill = tester
          .widgetList<Material>(
            find.ancestor(
              of: find.descendant(of: button, matching: find.byType(InkWell)),
              matching: find.byType(Material),
            ),
          )
          .map((m) => m.color)
          .firstWhere((c) => c != null && c.a == 1)!;
      expect(
        contrast(text.text.style!.color!, fill),
        greaterThan(4.5),
        reason: text.text.toPlainText(),
      );
    }

    final chips = find.byType(PageChip);
    expect(chips, findsNWidgets(5));
    for (var i = 0; i < 5; i++) {
      readable(chips.at(i));
    }
    await tester.tap(find.byKey(const Key('products-tasks')));
    await tester.pumpAndSettle();
    final items = find.byType(MenuItemButton);
    expect(items, findsNWidgets(9));
    for (var i = 0; i < 9; i++) {
      readable(items.at(i));
    }
  });

  // Last: it loads the real font, whose widths decide what fits.
  for (final scale in [1.0, 1.25]) {
    testWidgets('สินค้า: search, งานสต็อก and เพิ่มสินค้า fit in portrait, '
        'text x$scale', (tester) async {
      final font = FontLoader('Sarabun');
      for (final weight in ['Regular', 'Bold']) {
        font.addFont(rootBundle.load('assets/fonts/Sarabun-$weight.ttf'));
      }
      await font.load();
      await _pump(tester, const ProductsScreen(), textScale: scale);
      final search = tester.getRect(find.byType(TextField));
      final menu = tester.getRect(find.byKey(const Key('products-tasks')));
      final add = tester.getRect(find.widgetWithText(AppButton, 'เพิ่มสินค้า'));
      if (scale == 1) {
        expect(search.right, lessThan(menu.left)); // one row
      } else {
        expect(search.bottom, lessThan(menu.top)); // the search gets its own
      }
      expect(menu.right, lessThan(add.left));
      expect(menu.center.dy, moreOrLessEquals(add.center.dy, epsilon: 6));
      expect(add.right, lessThanOrEqualTo(_portrait.width));
      expect(search.width, greaterThan(250));
    });
  }
}
