// StockBlock — how many are left, the biggest thing on a product's row: a
// number over "เหลือ", yellow when low, red "หมด" when out ([stockLevel]).
// 58 px wide, growing with the text; as tall as its parent makes it.
//
//   SizedBox(height: 49, child: StockBlock(product))

import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tones.dart';
import '../../core/theme/app_type.dart';
import '../../data/db/database.dart';
import 'low_stock_alert.dart' show StockLevel, stockLevel;

class StockBlock extends StatelessWidget {
  const StockBlock(this.product, {super.key});

  final ProductRow product;

  @override
  Widget build(BuildContext context) {
    final level = stockLevel(product);
    final (Color fill, Color? ink) = switch (level) {
      StockLevel.out => (AppColors.error, AppColors.white),
      StockLevel.low => (AppColors.low, AppColors.onLow),
      StockLevel.ok => (AppTones.of(context).quiet, null),
    };
    return Container(
      width: MediaQuery.textScalerOf(context).scale(58),
      padding: const EdgeInsets.symmetric(horizontal: 3),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(7),
      ),
      alignment: Alignment.center,
      // Smaller rather than cut: part of a number is a wrong number.
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: level == StockLevel.out
            ? Text(
                'หมด',
                style: AppType.name.copyWith(color: ink, height: 1.2),
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${product.stock}',
                    style: AppType.stock.copyWith(color: ink),
                  ),
                  Text(
                    'เหลือ', // owner 2026-12-29 (target-sell.png)
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.35,
                      color: ink ?? AppTones.of(context).muted,
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}
