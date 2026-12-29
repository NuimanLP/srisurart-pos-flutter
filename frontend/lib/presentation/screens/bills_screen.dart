// BillsScreen — บิลทั้งหมด: every bill of a day (or the last 7 / 30 days),
// newest first, with its lines and a copy of its receipt.
//
// Read-only. On the API build the bills are the server's, so the ones sold on
// another device are here too; when the server does not answer the list falls
// back to this device's bills and says so ([BillsRepository]).
//
// Search filters the loaded days here, not on the server: `GET /sales?search=`
// matches the receipt number and the customer, never the mechanic.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tones.dart';
import '../../core/theme/app_type.dart';
import '../../core/utils/dates.dart';
import '../../core/utils/money.dart';
import '../../data/db/database.dart';
import '../../data/repositories/bills_repository.dart';
import '../../data/repositories/settings_repository.dart';
import '../../data/sync/sync_facade.dart';
import '../widgets/app_button.dart';
import '../widgets/empty_state.dart';
import '../widgets/lazy_data_table.dart';
import '../widgets/list_page.dart';
import '../widgets/loading_view.dart';
import '../widgets/page_controls.dart';
import '../widgets/receipt_view.dart';
import '../widgets/search_field.dart';
import '../widgets/status_chip.dart';
import '../widgets/thai_format.dart';

// agent ร่าง — owner approval
enum _Period {
  today('วันนี้'),
  yesterday('เมื่อวาน'),
  week('7 วัน'),
  month('30 วัน'),
  day('เลือกวัน');

  final String label;
  const _Period(this.label);
}

class BillsScreen extends StatefulWidget {
  const BillsScreen({super.key});

  @override
  State<BillsScreen> createState() => _BillsScreenState();
}

class _BillsScreenState extends State<BillsScreen> {
  _Period _period = _Period.today;
  DateTime? _pickedDay;
  /// Kept here: turning the iPad builds the search box anew.
  final _search = TextEditingController();
  BillEntry? _selected;

  /// The days the list on screen was loaded for: a till left open past midnight
  /// still names the right day.
  late DateTime _from, _to;
  BillList? _list;
  Object? _error;
  int _loadNo = 0;
  bool _loading = false;

  SyncFacade? _sync;
  StreamSubscription<SyncStatus>? _syncSub;

  /// The server has been away since the last load.
  bool _wasAway = false;

  @override
  void initState() {
    super.initState();
    try {
      _sync = context.read<SyncFacade>();
    } on ProviderNotFoundException {
      // Screen tests.
    }
    _wasAway = _sync != null && _sync!.currentStatus != SyncStatus.online;
    _syncSub = _sync?.status.listen((status) {
      if (status == SyncStatus.degraded) _wasAway = true;
      if (status == SyncStatus.online && _wasAway) {
        _wasAway = false;
        _load(keepList: true);
      }
    });
    _load();
  }

  @override
  void dispose() {
    _syncSub?.cancel();
    _search.dispose();
    super.dispose();
  }

  ({DateTime from, DateTime to}) _bounds() {
    final now = DateTime.now();
    final today = dayBounds(now);
    DateTime back(int days) => DateTime(now.year, now.month, now.day - days);
    return switch (_period) {
      _Period.today => today,
      _Period.yesterday => dayBounds(back(1)),
      _Period.week => (from: back(6), to: today.to),
      _Period.month => (from: back(29), to: today.to),
      _Period.day => dayBounds(_pickedDay!),
    };
  }

  /// [keepList] leaves the old list on screen until the new one is here.
  Future<void> _load({bool keepList = false, bool askServer = false}) async {
    final loadNo = ++_loadNo;
    final repo = context.read<BillsRepository>();
    final days = _bounds();
    setState(() {
      _from = days.from;
      _to = days.to;
      _error = null;
      _loading = true;
      if (!keepList) _list = null;
    });
    try {
      final list = await repo.getBills(
        from: days.from,
        to: days.to,
        askServer: askServer || _sync?.currentStatus != SyncStatus.degraded,
      );
      if (!mounted || loadNo != _loadNo) return;
      setState(() {
        _loading = false;
        _list = list;
        final id = _selected?.bill.sale.id;
        _selected =
            list.bills.where((b) => b.bill.sale.id == id).firstOrNull ??
            _selected;
      });
    } catch (e) {
      if (!mounted || loadNo != _loadNo) return;
      setState(() {
        _loading = false;
        _error = e;
        _list = null;
      });
    }
  }

  Future<void> _setPeriod(_Period period) async {
    if (period == _Period.day) {
      final today = DateUtils.dateOnly(DateTime.now());
      final picked = await showDatePicker(
        context: context,
        initialDate: _pickedDay ?? today,
        firstDate: DateTime(today.year - 5),
        lastDate: today,
      );
      if (picked == null || !mounted) return;
      _pickedDay = picked;
    }
    _period = period;
    _selected = null;
    await _load();
  }

  Future<void> _reprint(BillEntry entry) async {
    final settings = await context.read<SettingsRepository>().getSettings();
    if (!mounted) return;
    await showReceiptDialog(
      context,
      ReceiptData.copy(
        entry.bill,
        settings: settings,
        hasReturns: entry.returnedQty > 0,
      ),
    );
  }

  String get _daysText {
    final last = DateTime(_to.year, _to.month, _to.day - 1);
    return last.isAfter(_from)
        ? '${thaiDate(_from)} – ${thaiDate(last)}'
        : thaiDate(_from);
  }

  List<BillEntry> _matching(List<BillEntry> bills) {
    final q = _search.text.trim().toLowerCase();
    if (q.isEmpty) return bills;
    bool has(String? v) => (v ?? '').toLowerCase().contains(q);
    return [
      for (final b in bills)
        if (has(b.bill.sale.receiptNo) ||
            has(b.bill.sale.customerName) ||
            has(b.bill.sale.mechanicName))
          b,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final selected = _selected;
    final list = _list;
    final shown = list == null ? const <BillEntry>[] : _matching(list.bills);
    void close() => setState(() => _selected = null);

    return Scaffold(
      body: ListPage(
        controls: PageControls(
          search: SearchField(
            // agent ร่าง — owner approval
            hint: 'เลขที่บิล / ชื่อลูกค้า / ชื่อช่าง',
            controller: _search,
            onChanged: (_) => setState(() {}),
          ),
        ),
        filters: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FilterRow(
              chips: [
                for (final p in _Period.values)
                  PageChip(
                    key: Key('bills-${p.name}'),
                    selected: _period == p,
                    onTap: () => _setPeriod(p),
                    trailing: p == _Period.day ? Icons.calendar_month : null,
                    child: Text(p.label),
                  ),
              ],
              summary: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      [
                        _daysText,
                        if (list != null)
                          shown.length == list.bills.length
                              ? '${thaiInt(shown.length)} บิล'
                              : 'พบ ${thaiInt(shown.length)} จาก ${thaiInt(list.bills.length)} บิล',
                      ].join(' · '),
                      key: const Key('bills-summary'),
                      style: AppType.name,
                    ),
                  ),
                  IconButton(
                    tooltip: 'โหลดใหม่', // agent ร่าง — owner approval
                    icon: const Icon(Icons.refresh),
                    onPressed: _loading
                        ? null
                        : () => _load(keepList: true, askServer: true),
                  ),
                ],
              ),
            ),
            if (list?.localOnly ?? false) _localOnlyNote(),
          ],
        ),
        list: _table(shown),
        detail: selected == null
            ? null
            : _BillDetail(
                key: ValueKey(selected.bill.sale.id),
                entry: selected,
                onClose: close,
                onReprint: () => _reprint(selected),
              ),
        onCloseDetail: close,
      ),
    );
  }

  Widget _table(List<BillEntry> shown) {
    bool full(double width) => width >= 900;
    // The day is over the table when it is only one.
    final oneDay =
        _period != _Period.week && _period != _Period.month;
    String when(DateTime d) => oneDay ? thaiTime(d) : thaiDateTime(d);
    return SheetTable(
      empty: _error != null
          ? EmptyState(
              icon: Icons.error_outline,
              message: 'โหลดข้อมูลไม่สำเร็จ: $_error',
              action: OutlinedButton.icon(
                onPressed: () => _load(askServer: true),
                icon: const Icon(Icons.refresh),
                label: const Text('ลองใหม่อีกครั้ง'),
              ),
            )
          : _list == null
          ? const LoadingView()
          : _nothing(),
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
      rowCount: shown.length,
      row: (i, width) {
        final entry = shown[i];
        final s = entry.bill.sale;
        final party = _partyOf(s);
        final items = [
          '${entry.bill.items.length} รายการ',
          entry.bill.items.map((i) => i.name).join(', '),
        ].join(' · ');
        return DataRow(
          selected: s.id == _selected?.bill.sale.id,
          onSelectChanged: (_) {
            FocusManager.instance.primaryFocus?.unfocus();
            setState(() => _selected = entry);
          },
          cells: [
            if (full(width))
              DataCell(Text(when(s.date), style: AppType.second)),
            DataCell(
              NameCell(
                key: Key('bill-${s.id}'),
                s.receiptNo,
                second: full(width)
                    ? items
                    : [when(s.date), ?party, items].join(' · '),
                secondLines: full(width) ? 1 : 2,
                marks: _marks(entry),
              ),
            ),
            if (full(width)) ...[
              DataCell(
                Text(
                  party ?? '',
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

  Widget _nothing() {
    final searching = _search.text.trim().isNotEmpty;
    // agent ร่าง — owner approval
    return EmptyState(
      icon: searching ? Icons.search_off : Icons.receipt_long,
      message: searching ? 'ไม่พบบิล' : 'ไม่มีบิลในช่วงวันที่นี้',
      hint: searching ? 'ค้นเฉพาะบิลของ $_daysText' : null,
      action: searching && _period != _Period.month
          ? OutlinedButton.icon(
              onPressed: () => _setPeriod(_Period.month),
              icon: const Icon(Icons.search),
              label: const Text('ค้นใน 30 วันล่าสุด'),
            )
          : null,
    );
  }

  Widget _localOnlyNote() => Container(
    key: const Key('bills-local-only'),
    margin: const EdgeInsets.fromLTRB(14, 0, 14, 12),
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
    decoration: BoxDecoration(
      color: AppColors.low,
      borderRadius: BorderRadius.circular(8),
    ),
    child: Text(
      // agent ร่าง — owner approval
      'ติดต่อเซิร์ฟเวอร์ไม่ได้ แสดงเฉพาะบิลที่อยู่ในเครื่องนี้ '
      'บิลจากเครื่องอื่นอาจไม่ครบ',
      style: AppType.second.copyWith(color: AppColors.onLow),
    ),
  );
}

String _mechanicLabel(String name) =>
    name.startsWith('ช่าง') ? name : 'ช่าง $name';

/// "สมชาย · ช่างเอก", or null for a walk-in.
String? _partyOf(SaleRow s) {
  final names = [
    if ((s.customerName ?? '').trim().isNotEmpty) s.customerName!.trim(),
    if ((s.mechanicName ?? '').trim().isNotEmpty)
      _mechanicLabel(s.mechanicName!.trim()),
  ];
  return names.isEmpty ? null : names.join(' · ');
}

/// What happened to the bill since it was sold; empty for an ordinary one.
List<Widget> _marks(BillEntry e) => [
  if (e.bill.sale.voided)
    const StatusChip('ยกเลิกแล้ว', tone: StatusTone.danger)
  else if (e.returnedQty > 0)
    StatusChip(
      'คืนบางส่วน ${e.returnedQty}/${e.soldQty}',
      tone: StatusTone.warning,
    ),
  // agent ร่าง — owner approval
  if (e.notOnServer)
    const StatusChip('ยังไม่ขึ้นเซิร์ฟเวอร์', tone: StatusTone.info),
];

/// The bill as it was sold. Figures are the stored ones, never today's price.
class _BillDetail extends StatelessWidget {
  final BillEntry entry;
  final VoidCallback onClose;
  final VoidCallback onReprint;
  const _BillDetail({
    super.key,
    required this.entry,
    required this.onClose,
    required this.onReprint,
  });

  @override
  Widget build(BuildContext context) {
    final tones = AppTones.of(context);
    final s = entry.bill.sale;
    final marks = _marks(entry);

    Widget row(String label, String value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          QuietText(label),
          const SizedBox(width: 16),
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

    return SidePane(
      title: s.receiptNo,
      subtitle: '${thaiDateTime(s.date)} · ${s.paymentMethod}',
      closeKey: const Key('bill-close'),
      onClose: onClose,
      child: PaneBody(
        footer: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (s.discount > 0) ...[
              row('ยอดรวม', baht(s.subtotal)),
              row('ส่วนลด', '-${baht(s.discount)}'),
            ],
            PaneTotal('รวมทั้งสิ้น', baht(s.total)),
            const SizedBox(height: 10),
            SizedBox(
              height: MediaQuery.textScalerOf(context).scale(60),
              child: AppButton(
                key: const Key('bill-reprint'),
                label: 'พิมพ์ใบเสร็จซ้ำ', // agent ร่าง — owner approval
                icon: Icons.print,
                onPressed: onReprint,
                fullWidth: true,
              ),
            ),
          ],
        ),
        children: [
          if (marks.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Wrap(spacing: 6, runSpacing: 4, children: marks),
            ),
          if (s.voided && (s.voidReason ?? '').isNotEmpty)
            // agent ร่าง — owner approval
            row('เหตุผลที่ยกเลิก', s.voidReason!),
          if ((s.customerName ?? '').trim().isNotEmpty)
            row('ลูกค้า', s.customerName!.trim()),
          if ((s.mechanicName ?? '').trim().isNotEmpty)
            row('ช่าง', s.mechanicName!.trim()),
          for (final (i, it) in entry.bill.items.indexed) ...[
            if (i > 0) const Divider(),
            _line(tones, it),
          ],
        ],
      ),
    );
  }

  Widget _line(AppTones tones, SaleItemRow it) {
    final back = entry.returned[it.productId] ?? 0;
    final under = [
      if ((it.nameTH ?? '').trim().isNotEmpty) it.nameTH!.trim(),
      if ((it.partNo ?? '').trim().isNotEmpty) it.partNo!.trim(),
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 12,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(it.name, style: AppType.name),
                if (under.isNotEmpty) QuietText(under, maxLines: 2),
                Text('${it.qty} x ${baht(it.price)}', style: AppType.second),
                if (back > 0)
                  Text(
                    'คืนแล้ว $back', // agent ร่าง — owner approval
                    style: AppType.second.copyWith(
                      fontWeight: FontWeight.w700,
                      color: tones.warning,
                    ),
                  ),
              ],
            ),
          ),
          Text(baht(it.qty * it.price), style: AppType.amount),
        ],
      ),
    );
  }
}
