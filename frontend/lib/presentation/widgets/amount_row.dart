// AmountRow — one line of a money list: what it is at the left, how much at the
// right. Used by the drawer, the closing report, the reports and the tax page.

import 'package:flutter/material.dart';

import '../../core/theme/app_tones.dart';
import '../../core/theme/app_type.dart';

///   AmountRow('+ ยอดขายเงินสด', baht(d.cashSales))
///   AmountRow('รวมทั้งหมด', baht(total), total: true)
class AmountRow extends StatelessWidget {
  const AmountRow(
    this.label,
    this.value, {
    super.key,
    this.note,
    this.total = false,
  });

  final String label;
  final String value;

  /// A second line under [label].
  final String? note;

  /// The sum under the lines: larger, a dark line above it, none below.
  final bool total;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 9),
      decoration: BoxDecoration(
        border: total
            ? Border(
                top: BorderSide(color: theme.colorScheme.primary, width: 2),
              )
            : Border(bottom: BorderSide(color: theme.dividerColor)),
      ),
      child: Row(
        children: [
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: total
                      ? AppType.name
                      : const TextStyle(fontSize: 16, height: 1.35),
                ),
                if (note != null)
                  Text(
                    note!,
                    style: AppType.second.copyWith(
                      color: AppTones.of(context).muted,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            flex: 2,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Text(value, style: total ? AppType.amount : AppType.name),
            ),
          ),
        ],
      ),
    );
  }
}
