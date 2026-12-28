// LazyDataTable — a DataTable for thousands of rows. DataTable builds and
// measures every row before the first frame; this one builds only the rows on
// screen: a ListView in which the heading and each row are a DataTable of
// their own, so the look stays DataTable's.
//
// No row can see the others, so columns line up only because every column has
// a [DataColumn.columnWidth] that does not depend on its content.

import 'dart:math' as math;

import 'package:flutter/material.dart';

/// A column width: [min] pixels (scaled with the text size), or [fraction] of
/// the table when that is more.
TableColumnWidth lazyColumnWidth(
  BuildContext context,
  double min, [
  double fraction = 0,
]) => MaxColumnWidth(
  FixedColumnWidth(MediaQuery.textScalerOf(context).scale(min)),
  FractionColumnWidth(fraction),
);

class LazyDataTable extends StatefulWidget {
  const LazyDataTable({
    super.key,
    required this.columns,
    required this.rowCount,
    required this.rowBuilder,
    required this.minWidth,
    this.dataRowMinHeight,
    this.horizontalMargin,
    this.columnSpacing,
    this.headingTextStyle,
  });

  final List<DataColumn> columns;
  final int rowCount;
  final DataRow Function(int index) rowBuilder;

  /// Narrower than this (scaled with the text size), it scrolls sideways.
  final double minWidth;
  final double? dataRowMinHeight;
  final double? horizontalMargin;
  final double? columnSpacing;
  final TextStyle? headingTextStyle;

  Widget heading() => _table(
    // A label longer than its column is cut, not an overflow.
    [
      for (final c in columns)
        DataColumn(
          label: Flexible(child: c.label),
          columnWidth: c.columnWidth,
          numeric: c.numeric,
        ),
    ],
    const [],
  );

  Widget row(int index) => _table(
    [
      for (final c in columns)
        DataColumn(
          label: const SizedBox.shrink(),
          columnWidth: c.columnWidth,
          numeric: c.numeric,
        ),
    ],
    [rowBuilder(index)],
    headingRowHeight: 0,
  );

  Widget _table(
    List<DataColumn> columns,
    List<DataRow> rows, {
    double? headingRowHeight,
  }) => DataTable(
    showCheckboxColumn: false,
    headingRowHeight: headingRowHeight,
    dataRowMinHeight: dataRowMinHeight,
    dataRowMaxHeight: double.infinity,
    horizontalMargin: horizontalMargin,
    columnSpacing: columnSpacing,
    headingTextStyle: headingTextStyle,
    columns: columns,
    rows: rows,
  );

  @override
  State<LazyDataTable> createState() => _LazyDataTableState();
}

class _LazyDataTableState extends State<LazyDataTable> {
  final _sideways = ScrollController();

  @override
  void dispose() {
    _sideways.dispose();
    super.dispose();
  }

  /// Items built since the last frame.
  int _built = 0;

  /// A drag of the scrollbar jumps over thousands of rows, and the list wants
  /// each of them built to know its height. After [enough] (more than fit on
  /// the screen) it gets blanks; the ones still there after the frame are then
  /// built for real.
  Widget _item(int i, double minHeight, int enough) {
    if (_built++ == 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final blanks = _built > enough;
        _built = 0;
        if (blanks && mounted) setState(() {});
      });
    }
    if (_built > enough) return SizedBox(height: minHeight);
    return i == 0 ? widget.heading() : widget.row(i - 1);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final minHeight = widget.dataRowMinHeight ?? kMinInteractiveDimension;
      // Twice what fits, with the 250 px the list keeps on either side.
      final enough = 2 * ((constraints.maxHeight + 500) / minHeight).ceil() + 4;
      // Always there when the table is wider than the screen, and never else.
      return Scrollbar(
        controller: _sideways,
        thumbVisibility: true,
        child: SingleChildScrollView(
          controller: _sideways,
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: math.max(
              constraints.maxWidth,
              MediaQuery.textScalerOf(context).scale(widget.minWidth),
            ),
            child: ListView.builder(
              itemCount: widget.rowCount + 1,
              itemBuilder: (_, i) => _item(i, minHeight, enough),
            ),
          ),
        ),
      );
    },
  );
}
