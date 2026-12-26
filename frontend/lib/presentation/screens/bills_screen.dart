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

import '../../core/theme/app_tones.dart';
import '../../core/utils/dates.dart';
import '../../core/utils/money.dart';
import '../../data/db/database.dart';
import '../../data/repositories/bills_repository.dart';
import '../../data/repositories/settings_repository.dart';
import '../../data/sync/sync_facade.dart';
import '../widgets/app_button.dart';
import '../widgets/empty_state.dart';
import '../widgets/loading_view.dart';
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
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final selected = _selected;
    final detail = selected == null
        ? null
        : _BillDetail(
            key: ValueKey(selected.bill.sale.id),
            entry: selected,
            onClose: () => setState(() => _selected = null),
            onReprint: () => _reprint(selected),
          );
    return Scaffold(
      body: wide
          ? Row(
              children: [
                SizedBox(width: 460, child: _listPane()),
                VerticalDivider(
                  width: 1,
                  thickness: 1,
                  color: Theme.of(context).dividerColor,
                ),
                Expanded(
                  child:
                      detail ??
                      const EmptyState(
                        icon: Icons.receipt_long,
                        // agent ร่าง — owner approval
                        message: 'แตะบิลเพื่อดูรายการและพิมพ์ใบเสร็จซ้ำ',
                      ),
                ),
              ],
            )
          // The list stays built behind the bill, so going back finds the same
          // search and the same place in the list.
          : IndexedStack(
              index: detail == null ? 0 : 1,
              children: [_listPane(), detail ?? const SizedBox.shrink()],
            ),
    );
  }

  Widget _listPane() {
    final theme = Theme.of(context);
    final list = _list;
    final shown = list == null ? const <BillEntry>[] : _matching(list.bills);

    // Everything scrolls together: on a small (zoomed) screen the controls
    // alone are taller than the window.
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
          sliver: SliverList.list(
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'บิลทั้งหมด',
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'โหลดใหม่', // agent ร่าง — owner approval
                    icon: const Icon(Icons.refresh),
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
                    ),
                    onPressed: _loading
                        ? null
                        : () => _load(keepList: true, askServer: true),
                  ),
                ],
              ),
              Wrap(
                spacing: 6,
                children: [
                  for (final p in _Period.values)
                    ChoiceChip(
                      key: Key('bills-${p.name}'),
                      avatar: p == _Period.day
                          ? const Icon(Icons.calendar_month, size: 18)
                          : null,
                      label: Text(p.label),
                      labelStyle: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: _period == p
                            ? theme.colorScheme.onSecondaryContainer
                            : AppTones.of(context).muted,
                      ),
                      showCheckmark: false,
                      // 48 px to touch; Safari on an iPad says it is a Mac.
                      materialTapTargetSize: MaterialTapTargetSize.padded,
                      selected: _period == p,
                      onSelected: (_) => _setPeriod(p),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              SearchField(
                // agent ร่าง — owner approval
                hint: 'เลขที่บิล / ชื่อลูกค้า / ชื่อช่าง',
                controller: _search,
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 8),
              Text(
                [
                  _daysText,
                  if (list != null)
                    shown.length == list.bills.length
                        ? '${thaiInt(shown.length)} บิล'
                        : 'พบ ${thaiInt(shown.length)} จาก ${thaiInt(list.bills.length)} บิล',
                ].join(' · '),
                key: const Key('bills-summary'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: AppTones.of(context).muted,
                ),
              ),
              if (list?.localOnly ?? false) _localOnlyNote(),
            ],
          ),
        ),
        if (_error != null)
          SliverFillRemaining(
            hasScrollBody: false,
            child: EmptyState(
              icon: Icons.error_outline,
              message: 'โหลดข้อมูลไม่สำเร็จ: $_error',
              action: OutlinedButton.icon(
                onPressed: () => _load(askServer: true),
                icon: const Icon(Icons.refresh),
                label: const Text('ลองใหม่อีกครั้ง'),
              ),
            ),
          )
        else if (list == null)
          const SliverFillRemaining(
            hasScrollBody: false,
            child: Padding(padding: EdgeInsets.all(24), child: LoadingView()),
          )
        else if (shown.isEmpty)
          SliverFillRemaining(hasScrollBody: false, child: _nothing())
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            sliver: SliverList.builder(
              itemCount: shown.length,
              itemBuilder: (_, i) => _BillCard(
                entry: shown[i],
                active: shown[i].bill.sale.id == _selected?.bill.sale.id,
                onTap: () {
                  FocusManager.instance.primaryFocus?.unfocus();
                  setState(() => _selected = shown[i]);
                },
              ),
            ),
          ),
      ],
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

  Widget _localOnlyNote() {
    final tones = AppTones.of(context);
    return Padding(
      key: const Key('bills-local-only'),
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: [
          Icon(Icons.cloud_off, size: 20, color: tones.warning),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              // agent ร่าง — owner approval
              'ติดต่อเซิร์ฟเวอร์ไม่ได้ แสดงเฉพาะบิลที่อยู่ในเครื่องนี้ '
              'บิลจากเครื่องอื่นอาจไม่ครบ',
              style: TextStyle(color: tones.warning, fontSize: 14),
            ),
          ),
        ],
      ),
    );
  }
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

class _BillCard extends StatelessWidget {
  final BillEntry entry;
  final bool active;
  final VoidCallback onTap;
  const _BillCard({
    required this.entry,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = AppTones.of(context).muted;
    final s = entry.bill.sale;
    final party = _partyOf(s);
    final marks = _marks(entry);

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(
          color: active ? theme.colorScheme.primary : theme.dividerColor,
          width: active ? 2 : 1,
        ),
      ),
      child: InkWell(
        key: Key('bill-${s.id}'),
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          s.receiptNo,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          thaiDateTime(s.date),
                          style: TextStyle(fontSize: 14, color: muted),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        baht(s.total),
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                          color: s.voided ? muted : null,
                          decoration: s.voided
                              ? TextDecoration.lineThrough
                              : null,
                        ),
                      ),
                      Text(
                        s.paymentMethod,
                        style: TextStyle(fontSize: 14, color: muted),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '${entry.bill.items.length} รายการ · '
                '${entry.bill.items.map((i) => i.name).join(', ')}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 14),
              ),
              if (party != null)
                Text(
                  party,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              if (marks.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Wrap(spacing: 6, runSpacing: 4, children: marks),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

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
    final theme = Theme.of(context);
    final tones = AppTones.of(context);
    final s = entry.bill.sale;
    final marks = _marks(entry);

    Widget row(String label, String value, {bool big = false, Color? color}) {
      final style = TextStyle(
        fontSize: big ? 20 : 15,
        fontWeight: big ? FontWeight.w800 : FontWeight.w500,
        color: color,
      );
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: style.copyWith(color: big ? null : tones.muted)),
            const SizedBox(width: 16),
            Expanded(
              child: Text(value, textAlign: TextAlign.end, style: style),
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
            children: [
              Row(
                children: [
                  IconButton(
                    key: const Key('bill-close'),
                    tooltip: 'ปิด',
                    icon: const Icon(Icons.arrow_back),
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
                    ),
                    onPressed: onClose,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      s.receiptNo,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ],
              ),
              if (marks.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Wrap(spacing: 6, runSpacing: 4, children: marks),
                ),
              const SizedBox(height: 4),
              row('วันที่', thaiDateTime(s.date)),
              if ((s.customerName ?? '').trim().isNotEmpty)
                row('ลูกค้า', s.customerName!.trim()),
              if ((s.mechanicName ?? '').trim().isNotEmpty)
                row('ช่าง', s.mechanicName!.trim()),
              row('ชำระ', s.paymentMethod),
              if (s.voided && (s.voidReason ?? '').isNotEmpty)
                // agent ร่าง — owner approval
                row('เหตุผลที่ยกเลิก', s.voidReason!),
              const Divider(height: 24),
              for (final it in entry.bill.items) _line(context, it),
              const Divider(height: 24),
              row('ยอดรวม', baht(s.subtotal)),
              if (s.discount > 0)
                row('ส่วนลด', '-${baht(s.discount)}', color: tones.danger),
              row('รวมทั้งสิ้น', baht(s.total), big: true),
            ],
          ),
        ),
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.all(16),
          child: AppButton(
            key: const Key('bill-reprint'),
            label: 'พิมพ์ใบเสร็จซ้ำ', // agent ร่าง — owner approval
            icon: Icons.print,
            onPressed: onReprint,
            fullWidth: true,
          ),
        ),
      ],
    );
  }

  Widget _line(BuildContext context, SaleItemRow it) {
    final tones = AppTones.of(context);
    final back = entry.returned[it.productId] ?? 0;
    final under = [
      if ((it.nameTH ?? '').trim().isNotEmpty) it.nameTH!.trim(),
      if ((it.partNo ?? '').trim().isNotEmpty) '[${it.partNo!.trim()}]',
    ].join(' ');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  it.name,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (under.isNotEmpty)
                  Text(
                    under,
                    style: TextStyle(fontSize: 14, color: tones.muted),
                  ),
                Text(
                  '${it.qty} x ${baht(it.price)}',
                  style: const TextStyle(fontSize: 14),
                ),
                if (back > 0)
                  Text(
                    'คืนแล้ว $back', // agent ร่าง — owner approval
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: tones.warning,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Text(
            baht(it.qty * it.price),
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }
}
