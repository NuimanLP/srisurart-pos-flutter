// A category has one colour, the same on every screen, and keeps it.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:srisurart_pos/core/theme/app_colors.dart';
import 'package:srisurart_pos/core/theme/app_theme.dart';
import 'package:srisurart_pos/presentation/widgets/category_label.dart';
import 'package:srisurart_pos/presentation/widgets/page_controls.dart';

/// The shop's own (docs/ai-form-fill/instructions.md).
const _shop = [
  'เครื่องยนต์',
  'ไฟฟ้า',
  'น้ำมัน',
  'เบรก',
  'ตัวถัง',
  'น้ำยาหล่อเย็น',
  'น้ำยาอเนกประสงค์',
];

Map<String, Hue> _colours(List<String> categories) => {
  for (final c in categories) c: AppColors.catColor(c, categories),
};

void main() {
  test('ten categories have ten colours, any number has one each', () {
    final ten = [..._shop, 'ช่วงล่าง', 'เกียร์', 'ยาง'];
    expect(_colours(ten).values.toSet(), hasLength(10));
    final many = [for (var i = 0; i < 35; i++) 'ประเภท $i'];
    expect(_colours(many).values.toSet(), hasLength(10));
  });

  test('a new category changes no other', () {
    final before = _colours(_shop);
    final after = _colours([..._shop, 'ช่วงล่าง', 'เกียร์', 'ยาง']);
    for (final c in _shop) {
      expect(after[c], before[c], reason: c);
    }
  });

  test('deleting one of the shop\'s changes no other, nor its own', () {
    final before = _colours(_shop);
    for (final gone in _shop) {
      final left = [..._shop]..remove(gone);
      expect(
        {..._colours(left), gone: AppColors.catColor(gone, left)},
        before,
        reason: gone,
      );
    }
  });

  test('an unknown category, an empty name or list: a colour, no crash', () {
    final used = _colours(_shop).values;
    expect(used, isNot(contains(AppColors.catColor('ไม่รู้จัก', _shop))));
    expect(AppColors.catPalette, contains(AppColors.catColor('', _shop)));
    expect(AppColors.catPalette, contains(AppColors.catColor('เบรก', [])));
  });

  // The mark finds its shade by the text beside it.
  for (final (name, theme) in [
    ('light', AppTheme.light),
    ('dark', AppTheme.dark),
  ]) {
    testWidgets('the mark on a chip, selected or not, $name', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: Row(
              children: [
                for (final on in [true, false])
                  PageChip(
                    selected: on,
                    onTap: () {},
                    child: const CategoryLabel('เบรก', _shop),
                  ),
              ],
            ),
          ),
        ),
      );
      final hue = AppColors.catColor('เบรก', _shop);
      final marks = tester
          .widgetList<Container>(
            find.descendant(
              of: find.byType(CategoryMark),
              matching: find.byType(Container),
            ),
          )
          .map((c) => (c.decoration! as BoxDecoration).color);
      expect(
        marks,
        name == 'light' ? [hue.bright, hue.deep] : [hue.deep, hue.bright],
      );
      expect(find.text('เบรก'), findsNWidgets(2));
    });
  }

  testWidgets('a product without a category has no mark', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Material(child: CategoryLabel('', _shop))),
    );
    expect(find.byType(CategoryMark), findsNothing);
  });
}
