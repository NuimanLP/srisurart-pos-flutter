// The page of a list of people or papers (บิล, คืนสินค้า, ใบเสนอราคา, ช่าง, ลูกค้า): the
// row of controls, a row of filters, a white table, and the selected row open
// beside it.
//
//   ListPage(
//     controls: PageControls(search: SearchField(…)),
//     filters: FilterRow(chips: […], summary: Text('12 บิล')),
//     list: SheetTable(…),
//     detail: selected == null ? null : SidePane(…),
//   )

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tones.dart';
import '../../core/theme/app_type.dart';
import 'lazy_data_table.dart';

const double sidePaneWidth = 420;

/// The window is wide enough for the list and the open row side by side;
/// narrower, the open row takes the place of the page.
bool showsSidePane(BuildContext context) =>
    MediaQuery.sizeOf(context).width >= 900;

/// A message that stays over the list: the buttons of the open row are at the
/// bottom, and after an error they are pressed again.
SnackBar listSnackBar(BuildContext context, String message) {
  final wide = showsSidePane(context);
  return SnackBar(
    content: Text(message),
    behavior: wide ? SnackBarBehavior.floating : null,
    margin: wide
        ? const EdgeInsets.fromLTRB(14, 0, sidePaneWidth + 28, 14)
        : null,
  );
}

class ListPage extends StatelessWidget {
  const ListPage({
    super.key,
    required this.controls,
    this.filters,
    required this.list,
    this.detail,
    this.onCloseDetail,
  });

  final Widget controls;
  final Widget? filters;
  final Widget list;

  /// The open row, a [SidePane].
  final Widget? detail;

  /// The device's back button on a narrow window.
  final VoidCallback? onCloseDetail;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Theme(
      // Button labels as on the target; elsewhere they are still Material's 14 px.
      data: theme.copyWith(
        textTheme: theme.textTheme.copyWith(
          labelLarge: theme.textTheme.labelLarge!.copyWith(
            fontSize: 16,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      child: _build(context),
    );
  }

  Widget _build(BuildContext context) {
    final wide = showsSidePane(context);
    final page = LayoutBuilder(
      builder: (context, box) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // On a window lower than its controls (3x zoom, the keyboard up) they
          // scroll and the list keeps two rows. One tree for every height, or
          // the keyboard would take the focus from the field it opened for.
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: math.max(0, box.maxHeight - 128),
            ),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [controls, ?filters],
              ),
            ),
          ),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: list),
                if (wide && detail != null)
                  Padding(
                    padding: const EdgeInsets.only(right: 14),
                    child: SizedBox(width: sidePaneWidth, child: detail),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    if (wide) return page;
    // The list stays built behind the open row, so going back finds the same
    // search and the same place in it.
    return PopScope(
      canPop: detail == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) onCloseDetail?.call();
      },
      child: IndexedStack(
        index: detail == null ? 0 : 1,
        children: [page, detail ?? const SizedBox.shrink()],
      ),
    );
  }
}

/// [chips] in one row that scrolls sideways, [summary] at its right end or,
/// where there is no room, under it.
class FilterRow extends StatelessWidget {
  const FilterRow({super.key, required this.chips, this.summary});

  final List<Widget> chips;
  final Widget? summary;

  @override
  Widget build(BuildContext context) {
    final row = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(spacing: 8, children: chips),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
      child: LayoutBuilder(
        builder: (context, box) =>
            box.maxWidth / MediaQuery.textScalerOf(context).scale(1) >= 800
            ? Row(
                spacing: 16,
                children: [
                  Expanded(flex: 3, child: row),
                  if (summary != null)
                    Expanded(
                      flex: 2,
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: summary,
                      ),
                    ),
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 8,
                children: [row, ?summary],
              ),
      ),
    );
  }
}

/// The white table: rows of 64 px, only the ones on screen built. [columns] and
/// [row] get the width there is at text size 1, to leave a column out.
class SheetTable extends StatelessWidget {
  const SheetTable({
    super.key,
    required this.columns,
    required this.rowCount,
    required this.row,
    required this.empty,
  });

  final List<DataColumn> Function(double width) columns;
  final int rowCount;
  final DataRow Function(int index, double width) row;

  /// Instead of the table when there are no rows.
  final Widget empty;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 14),
    child: Material(
      color: Theme.of(context).colorScheme.surface,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(10)),
      clipBehavior: Clip.antiAlias,
      child: rowCount == 0
          ? empty
          : LayoutBuilder(
              builder: (context, box) {
                final width =
                    box.maxWidth / MediaQuery.textScalerOf(context).scale(1);
                return LazyDataTable(
                  minWidth: 0,
                  dataRowMinHeight: 64,
                  horizontalMargin: 12,
                  columnSpacing: 16,
                  columns: columns(width),
                  rowCount: rowCount,
                  rowBuilder: (i) => row(i, width),
                );
              },
            ),
    ),
  );
}

/// What a row is about: a name, what became of it as words, a quiet line.
class NameCell extends StatelessWidget {
  const NameCell(
    this.name, {
    super.key,
    this.second = '',
    this.secondLines = 1,
    this.marks = const [],
  });

  final String name;
  final String second;
  final int secondLines;
  final List<Widget> marks;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: AppType.name,
            ),
            ...marks,
          ],
        ),
        if (second.isNotEmpty) QuietText(second, maxLines: secondLines),
      ],
    ),
  );
}

/// The amount of a row: never cut, smaller when it does not fit.
class AmountCell extends StatelessWidget {
  const AmountCell(
    this.amount, {
    super.key,
    this.under,
    this.color,
    this.struck = false,
  });

  final String amount;
  final String? under;
  final Color? color;

  /// Of a voided bill.
  final bool struck;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.end,
    children: [
      FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          amount,
          style: AppType.amount.copyWith(
            color: struck ? AppTones.of(context).muted : color,
            decoration: struck ? TextDecoration.lineThrough : null,
          ),
        ),
      ),
      if (under != null) QuietText(under!),
    ],
  );
}

/// A muted line.
class QuietText extends StatelessWidget {
  const QuietText(this.text, {super.key, this.maxLines = 1});

  final String text;
  final int maxLines;

  @override
  Widget build(BuildContext context) => Text(
    text,
    maxLines: maxLines,
    overflow: TextOverflow.ellipsis,
    style: AppType.second.copyWith(color: AppTones.of(context).muted),
  );
}

/// The open row, like the bill on the sell screen: a navy head that says what
/// it is, and [child] on white under it.
class SidePane extends StatelessWidget {
  const SidePane({
    super.key,
    required this.title,
    this.subtitle = '',
    this.closeKey,
    required this.onClose,
    this.actions = const [],
    required this.child,
  });

  final String title;
  final String subtitle;
  final Key? closeKey;
  final VoidCallback onClose;

  /// In the head, before the close button.
  final List<Widget> actions;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final wide = showsSidePane(context);
    final theme = Theme.of(context);
    final close = IconButton(
      key: closeKey,
      tooltip: 'ปิด',
      color: AppColors.white,
      icon: Icon(wide ? Icons.close : Icons.arrow_back),
      onPressed: onClose,
    );
    return Material(
      color: theme.colorScheme.surface,
      borderRadius: wide
          ? const BorderRadius.vertical(top: Radius.circular(10))
          : null,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ColoredBox(
            color: theme.brightness == Brightness.dark
                ? AppColors.navyDeep
                : AppColors.navy,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 72),
              child: Padding(
                padding: EdgeInsets.fromLTRB(wide ? 18 : 4, 10, 8, 10),
                child: Row(
                  spacing: 6,
                  children: [
                    if (!wide) close,
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: AppType.amount.copyWith(
                              color: AppColors.white,
                            ),
                          ),
                          if (subtitle.isNotEmpty)
                            Text(
                              subtitle,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: AppType.second.copyWith(
                                color: AppColors.gray300,
                              ),
                            ),
                        ],
                      ),
                    ),
                    ...actions,
                    if (wide) close,
                  ],
                ),
              ),
            ),
          ),
          Expanded(child: child),
        ],
      ),
    );
  }
}

/// The work of a [SidePane], and [footer] (the total, the button) always in sight
/// under it. On a low window both scroll; one tree, as in [ListPage].
class PaneBody extends StatelessWidget {
  const PaneBody({super.key, required this.children, required this.footer});

  final List<Widget> children;
  final Widget footer;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
            children: children,
          ),
        ),
        Divider(
          height: 2,
          thickness: 2,
          color: Theme.of(context).colorScheme.primary,
        ),
        ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: math.max(box.maxHeight - 200, box.maxHeight * .4),
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(18, 10, 18, 18),
            child: footer,
          ),
        ),
      ],
    ),
  );
}

/// "ลูกค้า ........ สมชาย" in a [SidePane].
class PaneRow extends StatelessWidget {
  const PaneRow(this.label, this.value, {super.key});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 16,
      children: [
        QuietText(label),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.end,
            style: AppType.second.copyWith(fontWeight: FontWeight.w600),
          ),
        ),
      ],
    ),
  );
}

/// One product on a paper, as on the sell bill.
class PaneLine extends StatelessWidget {
  const PaneLine(this.name, {super.key, this.under = const [], this.amount});

  final String name;
  final List<Widget> under;
  final String? amount;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 10),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 12,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [Text(name, style: AppType.name), ...under],
          ),
        ),
        if (amount != null) Text(amount!, style: AppType.amount),
      ],
    ),
  );
}

/// The total of a [SidePane]: a word, and the biggest number on the screen.
class PaneTotal extends StatelessWidget {
  const PaneTotal(this.label, this.amount, {super.key, this.color});

  final String label;
  final String amount;
  final Color? color;

  @override
  Widget build(BuildContext context) => Row(
    spacing: 12,
    children: [
      Text(label, style: AppType.name),
      Expanded(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerRight,
          child: Text(
            amount,
            style: TextStyle(
              fontSize: 42,
              height: 1.2,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ),
      ),
    ],
  );
}

/// One of a few answers (cash, transfer): navy when it is the one.
class ChoiceButton extends StatelessWidget {
  const ChoiceButton(
    this.label, {
    super.key,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return OutlinedButton(
      onPressed: onTap,
      style: OutlinedButton.styleFrom(
        backgroundColor: selected ? scheme.primary : null,
        foregroundColor: selected ? scheme.onPrimary : scheme.onSurface,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 12),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(label),
      ),
    );
  }
}
