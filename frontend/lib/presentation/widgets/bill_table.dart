// BillTable — the bills of บิลทั้งหมด and of คืนสินค้า: time, number with its state and
// goods, for whom, how paid, how much. Without room for all that, the time and
// the name go into the second line.

import 'package:flutter/material.dart';

import '../../core/theme/app_type.dart';
import '../../core/utils/money.dart';
import '../../data/db/database.dart';
import '../../domain/models/aggregates.dart';
import 'checkout_cart_line.dart' show thaiNameFirst;
import 'lazy_data_table.dart';
import 'list_page.dart';
import 'status_chip.dart';
import 'thai_format.dart';

/// Many mechanics are saved with ช่าง in the name already.
String mechanicLabel(String name) =>
    name.startsWith('ช่าง') ? name : 'ช่าง $name';

/// "สมชาย · ช่างเอก", or null for a walk-in.
String? _partyOf(SaleRow s) {
  final names = [
    if ((s.customerName ?? '').trim().isNotEmpty) s.customerName!.trim(),
    if ((s.mechanicName ?? '').trim().isNotEmpty)
      mechanicLabel(s.mechanicName!.trim()),
  ];
  return names.isEmpty ? null : names.join(' · ');
}

/// What happened to a bill since it was sold; empty for an ordinary one.
List<Widget> billMarks(SaleWithItems bill, int returnedQty) => [
  if (bill.sale.voided)
    const StatusChip('ยกเลิกแล้ว', tone: StatusTone.danger)
  else if (returnedQty > 0)
    StatusChip(
      'คืนบางส่วน $returnedQty/${bill.items.fold(0, (a, i) => a + i.qty)}',
      tone: StatusTone.warning,
    ),
];

class BillTable extends StatelessWidget {
  const BillTable({
    super.key,
    required this.bills,
    required this.marks,
    required this.selectedId,
    required this.onTap,
    this.oneDay = false,
    required this.empty,
  });

  final List<SaleWithItems> bills;
  final List<Widget> Function(int index) marks;

  final String? selectedId;

  /// Null for a bill that cannot be opened.
  final VoidCallback? Function(int index) onTap;

  /// The day is said over the table: only the time in it.
  final bool oneDay;
  final Widget empty;

  @override
  Widget build(BuildContext context) {
    bool full(double width) => width >= 900;
    return SheetTable(
      empty: empty,
      columns: (width) => [
        if (full(width))
          DataColumn(
            label: const Text('เวลา'), // agent ร่าง — owner approval
            columnWidth: lazyColumnWidth(context, oneDay ? 72 : 158),
          ),
        const DataColumn(label: Text('บิล'), columnWidth: FlexColumnWidth(3)),
        if (full(width)) ...[
          const DataColumn(
            label: Text('ลูกค้า·ช่าง'),
            columnWidth: FlexColumnWidth(2),
          ),
          DataColumn(
            label: const Text('ชำระ'),
            columnWidth: lazyColumnWidth(context, 106),
          ),
        ],
        DataColumn(
          label: const Text('รวม'),
          numeric: true,
          columnWidth: lazyColumnWidth(context, 146),
        ),
      ],
      rowCount: bills.length,
      row: (i, width) {
        final s = bills[i].sale;
        final when = oneDay ? thaiTime(s.date) : thaiDateTime(s.date);
        final who = _partyOf(s);
        final goods = [
          '${bills[i].items.length} รายการ',
          bills[i].items.map((i) => thaiNameFirst(i.nameTH, i.name)).join(', '),
        ].join(' · ');
        final open = onTap(i);
        return DataRow(
          selected: s.id == selectedId,
          onSelectChanged: open == null ? null : (_) => open(),
          cells: [
            if (full(width)) DataCell(Text(when, style: AppType.second)),
            DataCell(
              NameCell(
                key: Key('bill-${s.id}'),
                s.receiptNo,
                second: full(width) ? goods : [when, ?who, goods].join(' · '),
                secondLines: full(width) ? 1 : 2,
                marks: marks(i),
              ),
            ),
            if (full(width)) ...[
              DataCell(
                Text(
                  who ?? '',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppType.second,
                ),
              ),
              DataCell(QuietText(s.paymentMethod)),
            ],
            DataCell(
              AmountCell(
                baht(s.total),
                struck: s.voided,
                under: full(width) ? null : s.paymentMethod,
              ),
            ),
          ],
        );
      },
    );
  }
}
