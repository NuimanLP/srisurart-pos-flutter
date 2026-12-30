// CategoryLabel — a product category wherever one is named: its colour as a small
// square, then the word. The square never stands alone, so nobody has to know
// or to see the colours.
//
//   PageChip(onTap: …, child: CategoryLabel(c, categories))

import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';

class CategoryLabel extends StatelessWidget {
  const CategoryLabel(this.name, this.categories, {super.key, this.maxLines});

  final String name;

  /// All of the shop's, in their order ([AppColors.catColor]).
  final List<String> categories;
  final int? maxLines;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: 8,
    children: [
      if (name.isNotEmpty) CategoryMark(name, categories),
      Flexible(
        child: Text(
          name,
          maxLines: maxLines,
          overflow: maxLines == null ? null : TextOverflow.ellipsis,
        ),
      ),
    ],
  );
}

/// The square alone, for a menu that has its own place for the word.
class CategoryMark extends StatelessWidget {
  const CategoryMark(this.name, this.categories, {super.key});

  final String name;
  final List<String> categories;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.textScalerOf(context).scale(12);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        // The ink tells the surface: a selected chip is dark in the light theme.
        color: AppColors.catColor(
          name,
          categories,
        ).beside(DefaultTextStyle.of(context).style.color!),
        borderRadius: BorderRadius.circular(3),
      ),
    );
  }
}
