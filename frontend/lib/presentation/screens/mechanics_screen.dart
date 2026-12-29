// MechanicsScreen — ช่าง · Mechanics management.
//
// Ported for behaviour parity from
//   D:/Beestation/.../pos/MechanicsScreen.jsx
//
// Reproduces: mechanic registry list + search, tabs (ทั้งหมด / มียอดค้าง),
// add/edit/delete (mechanicsRepoProvider, auto M### code), credit limit +
// creditBalance display with over-limit warning, the credit-payment intake
// (addCreditPayment → reduces balance, records a CP receipt), the detail panel
// with totalSales / totalCredit (ลดให้ช่าง) / totalMarkup (ส่วนต่างช่าง) stats,
// and the merged sales + payments account history. The detail also prints the
// A4 credit statement / ใบวางบิล with debt aging (`พิมพ์ใบแจ้งยอด`,
// MechanicStatementA4View; survey 2026-10-23 §4.2).
//
// Layout: ListPage. The amount owed is the biggest thing on a row; a tap opens the
// mechanic beside the list, or instead of it on a narrow window. แก้ไข and ลบ are in there.

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../core/errors/pos_exception.dart';
import '../../core/network/server_error_resolver.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tones.dart';
import '../../core/theme/app_type.dart';
import '../../core/utils/money.dart';
import '../../data/db/database.dart';
import '../../data/repositories/mechanics_repository.dart';
import '../../data/repositories/returns_repository.dart';
import '../../data/repositories/sales_repository.dart';
import '../../data/repositories/settings_repository.dart';
import '../../domain/models/aggregates.dart';
import '../../domain/reports/credit_statement.dart';
import '../widgets/app_button.dart';
import '../widgets/bill_history_notice.dart';
import '../widgets/confirm_dialog.dart';
import '../widgets/empty_state.dart';
import '../widgets/instant_keyboard_inset.dart';
import '../widgets/lazy_data_table.dart';
import '../widgets/list_page.dart';
import '../widgets/loading_view.dart';
import '../widgets/mechanic_statement_a4.dart';
import '../widgets/page_controls.dart';
import '../widgets/search_field.dart';
import '../widgets/status_chip.dart';
import '../widgets/sync_status_builder.dart';
import '../widgets/thai_format.dart';

// Status colours, readable on both themes.
Color _green(BuildContext c) => AppTones.of(c).success; // รับชำระ / ส่วนต่าง
Color _red(BuildContext c) => AppTones.of(c).danger; // เกินวงเงิน

class MechanicsScreen extends StatefulWidget {
  const MechanicsScreen({super.key});

  @override
  State<MechanicsScreen> createState() => _MechanicsScreenState();
}

class _MechanicsScreenState extends State<MechanicsScreen> {
  final _searchText = TextEditingController();
  String _search = '';
  String? _tab; // 'all' | 'overdue'; null until one is tapped
  String? _selectedId;

  // Created in initState/_refresh — never inline in build.
  late Future<List<MechanicRow>> _mechanicsFuture;
  late Future<List<CreditPaymentRow>> _creditPaymentsFuture;
  late Future<List<SaleWithItems>> _sales;
  late Future<List<PendingCreditPaymentRow>> _pendingFuture;

  @override
  void initState() {
    super.initState();
    _mechanicsFuture = context.read<MechanicsRepository>().getMechanics();
    _creditPaymentsFuture = context
        .read<MechanicsRepository>()
        .getCreditPayments();
    _sales = context.read<SalesRepository>().getSales();
    _pendingFuture = _pendingAfter(_mechanicsFuture);
  }

  @override
  void dispose() {
    _searchText.dispose();
    super.dispose();
  }

  /// Bills have come in: only the account history changes, once they are read.
  Future<void> _showNewBills() async {
    final sales = await context.read<SalesRepository>().getSales();
    if (mounted) {
      setState(() {
        _sales = SynchronousFuture(sales);
      });
    }
  }

  /// Read after [mechanics] settles: `getMechanics` sends the queue first, so an
  /// earlier read would show payments that have just gone through.
  Future<List<PendingCreditPaymentRow>> _pendingAfter(
    Future<List<MechanicRow>> mechanics,
  ) {
    final repo = context.read<MechanicsRepository>();
    return mechanics.then(
      (_) => repo.getPendingCreditPayments(),
      onError: (Object _) => repo.getPendingCreditPayments(),
    );
  }

  void _refresh() {
    setState(() {
      _mechanicsFuture = context.read<MechanicsRepository>().getMechanics();
      _creditPaymentsFuture = context
          .read<MechanicsRepository>()
          .getCreditPayments();
      _pendingFuture = _pendingAfter(_mechanicsFuture);
    });
  }

  /// Matching the search; whoever owes comes first (largest balance on top),
  /// the rest keep the repository's order.
  List<MechanicRow> _filtered(List<MechanicRow> mechanics) {
    final q = _search.toLowerCase();
    final owing = mechanics.where((m) => m.creditBalance > 0).toList()
      ..sort((a, b) => b.creditBalance.compareTo(a.creditBalance));
    return owing.followedBy(mechanics.where((m) => m.creditBalance <= 0)).where((
      m,
    ) {
      if (q.isEmpty) return true;
      return (m.nameTH ?? '').contains(q) ||
          (m.nickname ?? '').contains(q) ||
          (m.phone ?? '').contains(q) ||
          m.code.toLowerCase().contains(q) ||
          (m.shopName ?? '').toLowerCase().contains(q);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(
        children: [
          BillHistoryNotice(
            text: mechanicBillsIncomplete,
            // Another mechanic also asks for new bills.
            period: _selectedId,
            onUpdated: _showNewBills,
          ),
          Expanded(
            child: SyncStatusBuilder(
              builder: (context, status, isDegraded) =>
                  FutureBuilder<List<MechanicRow>>(
                    future: _mechanicsFuture,
                    builder: (context, snap) {
                      if (snap.connectionState != ConnectionState.done) {
                        return const LoadingView();
                      }
                      if (snap.hasError) {
                        return Center(
                          child: Text('โหลดข้อมูลไม่สำเร็จ: ${snap.error}'),
                        );
                      }
                      return _buildPage(snap.data!, isDegraded);
                    },
                  ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPage(List<MechanicRow> mechanics, bool isDegraded) {
    final selected = _selectedId == null
        ? null
        : mechanics.where((m) => m.id == _selectedId).firstOrNull;
    // Selection may have been deleted externally.
    if (_selectedId != null && selected == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _selectedId = null);
      });
    }

    final filtered = _filtered(mechanics);
    final totalOutstanding = mechanics.fold<double>(
      0,
      (s, m) => s + m.creditBalance,
    );
    final overLimitCount = mechanics.where(_overLimit).length;
    final overdueCount = mechanics.where((m) => m.creditBalance > 0).length;
    // Opens on whoever owes. A search looks through everyone, so a mechanic who
    // owes nothing is not reported as missing.
    final tab =
        _tab ??
        (overdueCount > 0 && _search.trim().isEmpty ? 'overdue' : 'all');
    final visible = tab == 'overdue'
        ? filtered.where((m) => m.creditBalance > 0).toList()
        : filtered;
    void close() => setState(() => _selectedId = null);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FutureBuilder<List<PendingCreditPaymentRow>>(
          future: _pendingFuture,
          builder: (context, snap) {
            final rows = snap.data ?? const [];
            if (rows.isEmpty) return const SizedBox.shrink();
            return _PendingPaymentsBanner(
              rows: rows,
              onOpen: () => _openPending(rows, mechanics),
            );
          },
        ),
        Expanded(
          child: ListPage(
            controls: PageControls(
              search: SearchField(
                hint: 'ค้นหาชื่อ / ชื่อเล่น / เบอร์ / รหัส',
                controller: _searchText,
                onChanged: (v) => setState(() {
                  // A new search starts from everyone, whichever tab was tapped.
                  if (_search.trim().isEmpty) _tab = null;
                  _search = v;
                }),
              ),
              actions: [
                PageChip(
                  onTap: isDegraded ? null : _openNew,
                  child: const Text('+ เพิ่มช่าง'),
                ),
              ],
            ),
            filters: FilterRow(
              chips: [
                PageChip(
                  selected: tab == 'overdue',
                  onTap: () => setState(() => _tab = 'overdue'),
                  child: Text('มียอดค้าง ${thaiInt(overdueCount)}'),
                ),
                PageChip(
                  selected: tab == 'all',
                  onTap: () => setState(() => _tab = 'all'),
                  child: Text('ทั้งหมด ${thaiInt(mechanics.length)}'),
                ),
              ],
              summary: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: 'ยอดค้างรวม ',
                      style: TextStyle(color: AppTones.of(context).muted),
                    ),
                    TextSpan(text: baht(totalOutstanding)),
                    if (overLimitCount > 0)
                      TextSpan(
                        text: ' · เกินวงเงิน $overLimitCount คน',
                        style: TextStyle(color: _red(context)),
                      ),
                  ],
                ),
                style: AppType.name,
              ),
            ),
            list: _table(visible, selected),
            detail: selected == null
                ? null
                : _DetailPanel(
                    mechanic: selected,
                    sales: _sales,
                    paymentsFuture: _creditPaymentsFuture,
                    onClose: close,
                    onPayCredit: () => _openPayCredit(selected),
                    onEdit: isDegraded ? null : () => _openEdit(selected),
                    onDelete: isDegraded ? null : () => _remove(selected),
                  ),
            onCloseDetail: close,
          ),
        ),
      ],
    );
  }

  Widget _table(List<MechanicRow> rows, MechanicRow? selected) {
    // Every column on a wide table; without them the phone number goes under the
    // name and the limit under the debt.
    bool full(double width) => width >= 900;
    // The open mechanic has the button too: one at a time.
    bool pay(double width) => width >= 560 && selected == null;
    DataColumn number(String label, double width) => DataColumn(
      label: Text(label),
      numeric: true,
      columnWidth: lazyColumnWidth(context, width),
    );
    return SheetTable(
      empty: const EmptyState(message: 'ไม่พบช่าง'),
      columns: (width) => [
        const DataColumn(
          label: Text('ชื่อช่าง'),
          columnWidth: FlexColumnWidth(),
        ),
        if (full(width)) ...[
          DataColumn(
            label: const Text('เบอร์โทร'),
            columnWidth: lazyColumnWidth(context, 118),
          ),
          number('ยอดซื้อ', 112),
          number('วงเงิน', 104),
        ],
        number('ยอดค้าง', 146),
        if (pay(width))
          DataColumn(
            label: const SizedBox.shrink(),
            columnWidth: lazyColumnWidth(context, 128),
          ),
      ],
      rowCount: rows.length,
      row: (i, width) {
        final m = rows[i];
        final lim = m.creditLimit;
        return DataRow(
          selected: m.id == selected?.id,
          onSelectChanged: (_) => setState(() => _selectedId = m.id),
          cells: [
            DataCell(
              NameCell(
                _nameOf(m),
                second: [
                  m.code,
                  if (!full(width) && (m.phone ?? '').isNotEmpty) m.phone!,
                  if ((m.shopName ?? '').isNotEmpty) m.shopName!,
                ].join(' · '),
                marks: [
                  if (_overLimit(m))
                    const StatusChip('เกินวงเงิน', tone: StatusTone.danger),
                ],
              ),
            ),
            if (full(width)) ...[
              DataCell(QuietText(m.phone ?? '')),
              DataCell(QuietText(baht(m.totalSales))),
              DataCell(QuietText(lim > 0 ? baht(lim) : '—')),
            ],
            DataCell(
              m.creditBalance > 0
                  ? AmountCell(
                      baht(m.creditBalance),
                      color: _overLimit(m) ? _red(context) : null,
                      under: !full(width) && lim > 0
                          ? 'วงเงิน ${baht(lim)}'
                          : null,
                    )
                  : const QuietText('—'),
            ),
            if (pay(width))
              DataCell(
                m.creditBalance > 0
                    ? AppButton.secondary(
                        label: 'รับชำระ',
                        fullWidth: true,
                        onPressed: () => _openPayCredit(m),
                      )
                    : const SizedBox.shrink(),
              ),
          ],
        );
      },
    );
  }

  // ── ADD / EDIT ──────────────────────────────────────────────────────────
  Future<void> _openNew() => _openForm(null);

  Future<void> _openEdit(MechanicRow m) => _openForm(m);

  Future<void> _openForm(MechanicRow? editing) async {
    if (context.isDegraded) {
      _showDegradedWarning();
      return;
    }
    final repo = context.read<MechanicsRepository>();
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _MechanicFormDialog(editing: editing, repo: repo),
    );
    if (saved != true) return;
    if (editing == null) _tab = 'all'; // a new mechanic owes nothing
    _refresh();
  }

  Future<void> _remove(MechanicRow m) async {
    if (context.isDegraded) {
      _showDegradedWarning();
      return;
    }
    // Refuse up front (owner, 2026-10-03) — string ratified by the owner 2026-10-03 (PR #578), 02_API_SCREENS.md §8.1.
    if (m.creditBalance > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(mechanicHasBalanceMessage(m.creditBalance))),
      );
      return;
    }
    final repo = context.read<MechanicsRepository>();
    final ok = await showConfirm(
      context,
      'ลบช่าง',
      'ลบช่าง "${m.nameTH ?? ''}"?',
      danger: true,
    );
    if (!ok) return;
    try {
      await repo.deleteMechanic(m.id);
    } catch (e) {
      // A server refusal (e.g. MECHANIC_HAS_BALANCE when the cache was stale).
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(ServerErrorResolver.resolveCounterError(e))),
      );
      _refresh();
      return;
    }
    if (_selectedId == m.id) {
      setState(() => _selectedId = null);
    }
    _refresh();
  }

  void _showDegradedWarning() {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('ระบบอยู่ในสถานะออฟไลน์ ไม่สามารถดำเนินการจัดการช่างได้'),
      ),
    );
  }

  // ── CREDIT PAYMENT ────────────────────────────────────────────────────────
  Future<void> _openPayCredit(MechanicRow mechanic) async {
    final repo = context.read<MechanicsRepository>();
    final queued = _queuedCreditPaymentsFor(
      await repo.getPendingCreditPayments(),
      mechanic.id,
    );
    if (!mounted) return;
    final paid = await showDialog<bool>(
      context: context,
      builder: (_) =>
          _PayCreditDialog(mechanic: mechanic, repo: repo, queued: queued),
    );
    if (paid == true) {
      setState(() {
        _mechanicsFuture = context.read<MechanicsRepository>().getMechanics();
        _creditPaymentsFuture = context
            .read<MechanicsRepository>()
            .getCreditPayments();
        _sales = context.read<SalesRepository>().getSales();
        _pendingFuture = _pendingAfter(_mechanicsFuture);
      });
    }
  }

  Future<void> _openPending(
    List<PendingCreditPaymentRow> rows,
    List<MechanicRow> mechanics,
  ) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _PendingPaymentsDialog(
        rows: rows,
        mechanics: mechanics,
        repo: context.read<MechanicsRepository>(),
      ),
    );
    if (mounted) _refresh();
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// PENDING CREDIT PAYMENTS (#24 outbox)
// ─────────────────────────────────────────────────────────────────────────────

/// What [mechanicId] has paid at this counter that the server has not booked
/// yet: the queued rows only. A REFUSED row is not money the server will ever
/// take off the tab, so it does not count.
double _queuedCreditPaymentsFor(
  List<PendingCreditPaymentRow> rows,
  String mechanicId,
) => round2(
  rows
      .where((r) => r.mechanicId == mechanicId && r.rejectedCode == null)
      .fold<double>(0, (s, r) => s + double.parse(r.amount)),
);

bool _overLimit(MechanicRow m) =>
    m.creditLimit > 0 && m.creditBalance > m.creditLimit;

/// "ลุงมานพ (ลุงนพ)".
String _nameOf(MechanicRow m) => [
  m.nameTH ?? '',
  if ((m.nickname ?? '').isNotEmpty) '(${m.nickname})',
].join(' ');

class _PendingPaymentsBanner extends StatelessWidget {
  final List<PendingCreditPaymentRow> rows;
  final VoidCallback onOpen;
  const _PendingPaymentsBanner({required this.rows, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final rejected = rows.where((r) => r.rejectedCode != null).length;
    final queued = rows.length - rejected;
    final queuedTotal = rows
        .where((r) => r.rejectedCode == null)
        .fold<double>(0, (s, r) => s + double.parse(r.amount));
    final color = rejected > 0 ? AppColors.white : AppColors.onLow;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 0),
      child: Material(
        color: rejected > 0 ? AppColors.error : AppColors.low,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onOpen,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                Icon(
                  rejected > 0 ? Icons.error_outline : Icons.schedule,
                  size: 20,
                  color: color,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    [
                      if (queued > 0)
                        'รับชำระรอส่งเข้าระบบ $queued รายการ (${baht(queuedTotal)})',
                      if (rejected > 0)
                        'ระบบปฏิเสธ $rejected รายการ — ต้องตรวจสอบ',
                    ].join(' · '),
                    style: TextStyle(color: color, fontWeight: FontWeight.w700),
                  ),
                ),
                Text('ดูรายการ ›', style: TextStyle(color: color)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PendingPaymentsDialog extends StatefulWidget {
  final List<PendingCreditPaymentRow> rows;
  final List<MechanicRow> mechanics;
  final MechanicsRepository repo;
  const _PendingPaymentsDialog({
    required this.rows,
    required this.mechanics,
    required this.repo,
  });

  @override
  State<_PendingPaymentsDialog> createState() => _PendingPaymentsDialogState();
}

class _PendingPaymentsDialogState extends State<_PendingPaymentsDialog> {
  late List<PendingCreditPaymentRow> _rows = widget.rows;
  bool _busy = false;

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await action();
    } catch (e) {
      // Without this a failed retry/discard/flush only stopped the spinner.
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ServerErrorResolver.resolveCounterError(e))),
        );
      }
    } finally {
      final rows = await widget.repo.getPendingCreditPayments();
      if (mounted) {
        setState(() {
          _rows = rows;
          _busy = false;
        });
      }
    }
  }

  String _mechanicName(String id) {
    final m = widget.mechanics.where((m) => m.id == id).firstOrNull;
    return m == null ? id : (m.nameTH ?? m.name);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('รับชำระที่ยังไม่เข้าระบบ'),
      content: SizedBox(
        width: 460,
        child: _rows.isEmpty
            ? const Text('ส่งเข้าระบบครบแล้ว')
            : ListView.separated(
                shrinkWrap: true,
                itemCount: _rows.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (_, i) {
                  final r = _rows[i];
                  final rejected = r.rejectedCode != null;
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${_mechanicName(r.mechanicId)} · '
                          '${baht(double.parse(r.amount))} · ${r.paymentMethod}',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        Text(
                          rejected
                              ? '${r.rejectedMessage ?? r.rejectedCode}'
                              : 'รอส่ง · รับเมื่อ ${_historyDateTime(r.createdAt)}',
                          style: TextStyle(color: rejected ? _red(context) : null),
                        ),
                        if (rejected)
                          Wrap(
                            spacing: 8,
                            children: [
                              if (r.rejectedCode ==
                                  'CREDIT_PAYMENT_EXCEEDS_BALANCE')
                                TextButton(
                                  onPressed: _busy
                                      ? null
                                      : () => _run(
                                          () => widget.repo
                                              .resendRejectedAllowingOverpayment(
                                                r.id,
                                              ),
                                        ),
                                  child: const Text(
                                    'ส่งอีกครั้ง (ยืนยันจ่ายเกิน)',
                                  ),
                                ),
                              TextButton(
                                onPressed: _busy
                                    ? null
                                    : () async {
                                        final ok = await showConfirm(
                                          context,
                                          'ลบรายการ',
                                          'ระบบไม่ได้บันทึกรายการนี้ ลบออกจากเครื่อง? '
                                              '(ถ้ารับเงินไปแล้ว ต้องจัดการคืนเงินหรือบันทึกใหม่เอง)',
                                          danger: true,
                                        );
                                        if (ok) {
                                          await _run(
                                            () => widget.repo
                                                .discardRejectedCreditPayment(
                                                  r.id,
                                                ),
                                          );
                                        }
                                      },
                                child: const Text('ลบรายการ'),
                              ),
                            ],
                          ),
                      ],
                    ),
                  );
                },
              ),
      ),
      actions: [
        TextButton(
          onPressed: _busy
              ? null
              : () => _run(widget.repo.flushPendingCreditPayments),
          child: const Text('ส่งตอนนี้'),
        ),
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('ปิด'),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// DETAIL PANEL
// ─────────────────────────────────────────────────────────────────────────────
class _DetailPanel extends StatelessWidget {
  final MechanicRow mechanic;
  final Future<List<SaleWithItems>> sales;
  final Future<List<CreditPaymentRow>> paymentsFuture;
  final VoidCallback onClose;
  final VoidCallback onPayCredit;

  /// Null while the server is away.
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  const _DetailPanel({
    required this.mechanic,
    required this.sales,
    required this.paymentsFuture,
    required this.onClose,
    required this.onPayCredit,
    required this.onEdit,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final m = mechanic;
    final bal = m.creditBalance;
    final lim = m.creditLimit;
    final over = _overLimit(m);
    Widget stat(String label, double value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(child: QuietText(label)),
          Text(
            baht(value),
            style: AppType.second.copyWith(fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );

    return SidePane(
      title: _nameOf(m),
      subtitle: [
        m.code,
        if ((m.shopName ?? '').isNotEmpty) m.shopName!,
        if ((m.phone ?? '').isNotEmpty) m.phone!,
      ].join(' · '),
      onClose: onClose,
      actions: [
        IconButton(
          tooltip: 'แก้ไข',
          color: AppColors.white,
          disabledColor: AppColors.steelBlue,
          icon: const Icon(Icons.edit_outlined),
          onPressed: onEdit,
        ),
      ],
      child: ListView(
        // Another mechanic starts at the top.
        key: ValueKey(m.id),
        padding: const EdgeInsets.fromLTRB(18, 14, 18, 18),
        children: [
          PaneTotal('ยอดค้าง', baht(bal), color: over ? _red(context) : null),
          if (lim > 0)
            Row(
              children: [
                Expanded(child: QuietText('วงเงิน ${baht(lim)}')),
                // What is left to sell on credit — no mental arithmetic at the
                // counter (owner-ratified 2026-10-12).
                Text(
                  over
                      ? 'เกินวงเงิน ${baht(round2(bal - lim))}'
                      : 'ใช้ได้อีก ${baht(round2(lim - bal))}',
                  style: AppType.second.copyWith(
                    fontWeight: FontWeight.w700,
                    color: over ? _red(context) : null,
                  ),
                ),
              ],
            ),
          if (bal > 0) ...[
            const SizedBox(height: 12),
            SizedBox(
              height: MediaQuery.textScalerOf(context).scale(60),
              child: AppButton(
                label: 'รับชำระ',
                fullWidth: true,
                onPressed: onPayCredit,
              ),
            ),
          ],
          const SizedBox(height: 10),
          // Credit statement / ใบวางบิล (survey 2026-10-23 §4.2).
          _StatementButton(mechanic: m),
          if ((m.note ?? '').isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(m.note!, style: AppType.second),
            ),
          const SizedBox(height: 14),
          stat('ยอดซื้อสะสม', m.totalSales),
          stat('ลดให้ช่าง', m.totalCredit),
          stat('ส่วนต่างช่าง', m.totalMarkup),
          const SizedBox(height: 14),
          _AccountHistory(
            mechanic: m,
            sales: sales,
            paymentsFuture: paymentsFuture,
          ),
          const SizedBox(height: 14),
          TextButton(
            onPressed: onDelete,
            style: TextButton.styleFrom(foregroundColor: _red(context)),
            child: const Text('ลบช่าง'),
          ),
        ],
      ),
    );
  }
}

/// `พิมพ์ใบแจ้งยอด` — opens the A4 credit statement with debt aging
/// (MechanicStatementA4View). Reads local rows only (sales, returns, settings)
/// through the repositories, so it works while Degraded and on both builds; the
/// total is the mechanic's stored creditBalance (allocateCreditStatement).
class _StatementButton extends StatefulWidget {
  final MechanicRow mechanic;
  const _StatementButton({required this.mechanic});

  @override
  State<_StatementButton> createState() => _StatementButtonState();
}

class _StatementButtonState extends State<_StatementButton> {
  bool _busy = false;

  Future<void> _open() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final m = widget.mechanic;
      final salesRepo = context.read<SalesRepository>();
      final returnsRepo = context.read<ReturnsRepository>();
      final settingsRepo = context.read<SettingsRepository>();
      final sales = await salesRepo.getMechanicCreditSales(m.id);
      final returns = await returnsRepo.getReturnsForSales(
        sales.map((s) => s.id),
      );
      final shop = await settingsRepo.getSettings();
      final asOf = DateTime.now();
      // On the API build both lists are the local Drift copy: a credit bill
      // from another device is not here and its share of the balance lands in
      // the ยอดยกมา/ไม่มีบิลอ้างอิง line — the intended answer.
      final statement = allocateCreditStatement(
        mechanicId: m.id,
        creditBalance: m.creditBalance,
        sales: sales,
        returns: returns,
        asOf: asOf,
      );
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          fullscreenDialog: true,
          builder: (_) => Scaffold(
            appBar: AppBar(title: Text('ใบแจ้งยอด ${m.code}')),
            body: MechanicStatementA4View(
              mechanic: m,
              statement: statement,
              settings: shop,
              asOf: asOf,
            ),
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(ServerErrorResolver.resolveCounterError(e))),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppButton.secondary(
      label: 'พิมพ์ใบแจ้งยอด',
      icon: Icons.print,
      fullWidth: true,
      busy: _busy,
      onPressed: _busy ? null : _open,
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// ACCOUNT HISTORY — merged sales + payments, newest first (slice 40).
// ─────────────────────────────────────────────────────────────────────────────
class _AccountHistory extends StatelessWidget {
  final MechanicRow mechanic;
  final Future<List<SaleWithItems>> sales;
  final Future<List<CreditPaymentRow>> paymentsFuture;
  const _AccountHistory({
    required this.mechanic,
    required this.sales,
    required this.paymentsFuture,
  });

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<SaleWithItems>>(
      future: sales,
      builder: (context, salesSnap) {
        return FutureBuilder<List<CreditPaymentRow>>(
          future: paymentsFuture,
          builder: (context, paysSnap) {
            if (salesSnap.connectionState != ConnectionState.done ||
                paysSnap.connectionState != ConnectionState.done) {
              return const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              );
            }

            final sales = (salesSnap.data ?? <SaleWithItems>[])
                .where((s) => s.sale.mechanicId == mechanic.id)
                .toList();
            final pays = (paysSnap.data ?? <CreditPaymentRow>[])
                .where((p) => p.mechanicId == mechanic.id)
                .toList();

            // Merge by date, newest first.
            final merged = <_HistoryEntry>[
              ...sales.map((s) => _HistoryEntry.sale(s)),
              ...pays.map((p) => _HistoryEntry.payment(p)),
            ]..sort((a, b) => b.date.compareTo(a.date));

            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                QuietText(
                  'ประวัติเดินบัญชี (${sales.length} ขาย · ${pays.length} รับชำระ)',
                ),
                const SizedBox(height: 6),
                if (merged.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: QuietText('ยังไม่มีประวัติ')),
                  )
                else
                  for (final e in merged.take(40)) ...[
                    const Divider(),
                    e.isPayment
                        ? _PaymentRow(payment: e.payment!)
                        : _SaleRow(sale: e.sale!),
                  ],
              ],
            );
          },
        );
      },
    );
  }
}

class _HistoryEntry {
  final DateTime date;
  final bool isPayment;
  final CreditPaymentRow? payment;
  final SaleWithItems? sale;

  _HistoryEntry.payment(CreditPaymentRow p)
    : payment = p,
      sale = null,
      isPayment = true,
      date = p.date;

  _HistoryEntry.sale(SaleWithItems s)
    : sale = s,
      payment = null,
      isPayment = false,
      date = s.sale.date;
}

String _historyDateTime(DateTime d) {
  // Matches new Date(...).toLocaleString('th-TH'): d/M/พ.ศ. HH:mm:ss style.
  final be = d.year + 543;
  String two(int v) => v.toString().padLeft(2, '0');
  return '${d.day}/${d.month}/$be ${two(d.hour)}:${two(d.minute)}:${two(d.second)}';
}

/// One line of the account: what, when, how much.
class _HistoryRow extends StatelessWidget {
  final String no;
  final String when;
  final String what;
  final String amount;
  final Color? color;
  final String? under;
  const _HistoryRow({
    required this.no,
    required this.when,
    required this.what,
    required this.amount,
    this.color,
    this.under,
  });

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 10),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 10,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                what,
                style: AppType.second.copyWith(fontWeight: FontWeight.w700),
              ),
              QuietText(no),
              QuietText(when),
            ],
          ),
        ),
        AmountCell(amount, color: color, under: under),
      ],
    ),
  );
}

class _PaymentRow extends StatelessWidget {
  final CreditPaymentRow payment;
  const _PaymentRow({required this.payment});

  @override
  Widget build(BuildContext context) {
    final p = payment;
    return _HistoryRow(
      no: p.receiptNo,
      when: _historyDateTime(p.date),
      what: 'รับชำระเครดิต${(p.note ?? '').isNotEmpty ? ' · ${p.note}' : ''}',
      amount: '−${baht(p.amount)}',
      color: _green(context),
      under: 'ลดยอดค้าง',
    );
  }
}

class _SaleRow extends StatelessWidget {
  final SaleWithItems sale;
  const _SaleRow({required this.sale});

  @override
  Widget build(BuildContext context) {
    final s = sale.sale;
    final d = s.mechanicDelta ?? 0;
    final isCredit = s.paymentMethod == 'เครดิตช่าง';
    return _HistoryRow(
      no: s.receiptNo,
      when: _historyDateTime(s.date),
      what:
          '${sale.items.length} รายการ · '
          '${isCredit ? 'เครดิต' : s.paymentMethod}',
      amount: '${isCredit ? '+' : ''}${baht(s.total)}',
      under: d.abs() > 0.01
          // agent ร่าง — owner approval
          ? '${d > 0 ? '+' : '−'}${baht(d.abs())} ${d > 0 ? 'ส่วนต่าง' : 'ลดให้'}'
          : null,
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// FORM DIALOG (add / edit)
// ─────────────────────────────────────────────────────────────────────────────
class _MechanicFormDialog extends StatefulWidget {
  final MechanicRow? editing;
  final MechanicsRepository repo;
  const _MechanicFormDialog({required this.editing, required this.repo});

  @override
  State<_MechanicFormDialog> createState() => _MechanicFormDialogState();
}

class _MechanicFormDialogState extends State<_MechanicFormDialog> {
  late final TextEditingController _nameTH;
  late final TextEditingController _nickname;
  late final TextEditingController _phone;
  late final TextEditingController _shopName;
  late final TextEditingController _creditLimit;
  late final TextEditingController _note;
  String? _nameError;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final m = widget.editing;
    _nameTH = TextEditingController(text: m?.nameTH ?? '');
    _nickname = TextEditingController(text: m?.nickname ?? '');
    _phone = TextEditingController(text: m?.phone ?? '');
    _shopName = TextEditingController(text: m?.shopName ?? '');
    _creditLimit = TextEditingController(
      text: m == null ? '0' : _numText(m.creditLimit),
    );
    _note = TextEditingController(text: m?.note ?? '');
  }

  static String _numText(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toString();

  @override
  void dispose() {
    _nameTH.dispose();
    _nickname.dispose();
    _phone.dispose();
    _shopName.dispose();
    _creditLimit.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_nameTH.text.trim().isEmpty) {
      setState(() => _nameError = 'กรุณากรอกชื่อช่าง');
      return;
    }
    setState(() => _busy = true);
    final creditLimit = double.tryParse(_creditLimit.text.trim()) ?? 0;
    final patch = MechanicsCompanion(
      nameTH: Value(_nameTH.text.trim()),
      nickname: Value(_nickname.text.trim()),
      shopName: Value(_shopName.text.trim()),
      phone: Value(_phone.text.trim()),
      note: Value(_note.text.trim()),
      creditLimit: Value(creditLimit),
    );
    try {
      if (widget.editing != null) {
        await widget.repo.updateMechanic(widget.editing!.id, patch);
      } else {
        await widget.repo.addMechanic(patch);
      }
    } catch (e) {
      // Without this a refusal (mob04 2026-10-03: a 400) left the button
      // spinning forever with nothing on screen.
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(ServerErrorResolver.resolveCounterError(e))),
      );
      return;
    }
    if (mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.editing != null;
    // iPad keyboard: keep the focused field in view above it.
    return InstantKeyboardInset(child: AlertDialog(
      title: Text(editing ? 'แก้ไขข้อมูลช่าง' : 'เพิ่มช่างใหม่'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AppTextFieldLite(
                label: 'ชื่อ-สกุล (ภาษาไทย) *',
                controller: _nameTH,
                autofocus: true,
                errorText: _nameError,
                onChanged: (_) {
                  if (_nameError != null) setState(() => _nameError = null);
                },
              ),
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: AppTextFieldLite(
                      label: 'ชื่อเล่น',
                      controller: _nickname,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: AppTextFieldLite(
                      label: 'เบอร์โทร',
                      controller: _phone,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              AppTextFieldLite(
                label: 'ชื่ออู่ / ร้านซ่อม',
                controller: _shopName,
              ),
              const SizedBox(height: 12),
              AppTextFieldLite(
                label: 'วงเงินเครดิต (บาท) — 0 = ไม่ให้เครดิต',
                controller: _creditLimit,
                numeric: true,
                helperText: 'ระบบจะเตือนเมื่อยอดค้างเกินวงเงิน',
              ),
              const SizedBox(height: 12),
              AppTextFieldLite(
                label: 'หมายเหตุ',
                controller: _note,
                maxLines: 3,
              ),
            ],
          ),
        ),
      ),
      actions: [
        AppButton.secondary(
          label: 'ยกเลิก',
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
        ),
        AppButton(
          label: editing ? 'บันทึก' : 'เพิ่ม',
          busy: _busy,
          onPressed: _busy ? null : _save,
        ),
      ],
    ));
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// PAY-CREDIT DIALOG
// ─────────────────────────────────────────────────────────────────────────────
class _PayCreditDialog extends StatefulWidget {
  final MechanicRow mechanic;
  final MechanicsRepository repo;

  /// This mechanic's payments still in the outbox when the dialog opened.
  final double queued;
  const _PayCreditDialog({
    required this.mechanic,
    required this.repo,
    this.queued = 0,
  });

  @override
  State<_PayCreditDialog> createState() => _PayCreditDialogState();
}

class _PayCreditDialogState extends State<_PayCreditDialog> {
  late final TextEditingController _amount;
  String _method = 'เงินสด';
  final TextEditingController _note = TextEditingController();
  bool _busy = false;

  double get _balance => widget.mechanic.creditBalance;
  late double _queued = widget.queued;

  /// What is still owed once the payments waiting in the outbox land.
  ///
  /// 🔴 The overpayment check must use THIS, not [_balance]. The balance is the
  /// server's and deliberately does not move until a queued payment is booked
  /// (ADR-0010: no second bookkeeping), so offline — debt 1,000, take 1,000
  /// (queued), take 1,000 again — the second press saw 1,000 owed, asked
  /// nothing, and the flush later got `409 CREDIT_PAYMENT_EXCEEDS_BALANCE` with
  /// the cash already in the drawer. Only this figure moves; the row is not
  /// written.
  double get _outstanding {
    final left = round2(_balance - _queued);
    return left < 0 ? 0 : left;
  }

  static String _numText(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toString();

  @override
  void initState() {
    super.initState();
    _amount = TextEditingController(text: _numText(_outstanding));
  }

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final amt = double.tryParse(_amount.text.trim()) ?? 0;
    if (amt <= 0) {
      await showConfirm(
        context,
        'จำนวนเงินไม่ถูกต้อง',
        'กรุณากรอกจำนวนเงินที่ถูกต้อง',
        confirmLabel: 'ตกลง',
        cancelLabel: 'ปิด',
      );
      return;
    }
    // Re-read the outbox: a payment queued since the dialog opened counts too.
    final pending = await widget.repo.getPendingCreditPayments();
    if (!mounted) return;
    setState(() {
      _queued = _queuedCreditPaymentsFor(pending, widget.mechanic.id);
    });
    var allowOverpayment = false;
    if (amt > _outstanding) {
      if (!await _confirmOverpayment(amt, _outstanding)) return;
      allowOverpayment = true;
    }
    setState(() => _busy = true);
    // The Drift table has no method column, so the method is still folded into
    // the note for the account history line ("รับชำระเครดิต · <method> · <note>"),
    // matching the JSX display — and is ALSO passed on its own, because the
    // server's closing report needs it as data (#24).
    final typed = _note.text.trim();
    final combinedNote = typed.isEmpty ? _method : '$_method · $typed';
    Future<void> send(bool allow) => widget.repo.addCreditPayment(
      mechanicId: widget.mechanic.id,
      amount: amt,
      note: combinedNote,
      paymentMethod: _method,
      allowOverpayment: allow,
    );
    try {
      try {
        await send(allowOverpayment);
      } on PosException catch (e) {
        // The check above tests the balance THIS dialog was opened with; the
        // server (or local queue check) tests the tab as it is now, and another
        // counter or pending payment may have moved it. Without this branch the
        // refusal is a dead end that repeats on every press. Ask the same question
        // again with the updated numbers and resend only on a yes (#221).
        if ((e.code != 'CREDIT_PAYMENT_EXCEEDS_BALANCE' &&
                e.code != 'OVERPAYMENT_NOT_ALLOWED') ||
            allowOverpayment) {
          rethrow;
        }
        final d = e.details;
        final serverBalance = _detailMoney(
          d is Map ? d['creditBalance'] : null,
        );
        if (serverBalance == null) rethrow;
        if (!mounted) return;
        setState(() => _busy = false);
        if (!await _confirmOverpayment(amt, serverBalance)) {
          return;
        }
        setState(() => _busy = true);
        await send(true);
      }
    } on CreditPaymentQueued catch (e) {
      // Saved on this device, not yet on the server. It is done from the
      // counter's side: close and say so, or the next press is a second payment.
      if (!mounted) return;
      Navigator.of(context).pop(true);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.toString())));
      return;
    } catch (e) {
      // Before #24 this call could not fail, so it had no catch — an escaping
      // error left the button spinning with nothing on screen.
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(ServerErrorResolver.resolveCounterError(e))),
      );
      return;
    }
    if (!mounted) return;
    Navigator.of(context).pop(true);
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('รับชำระ ${baht(amt)} เรียบร้อย')));
  }

  Future<bool> _confirmOverpayment(double amt, double balance) => showConfirm(
    context,
    'ยืนยันรับเงิน',
    'จำนวนเงิน ${baht(amt)} เกินยอดค้าง ${baht(balance)}\n\nยืนยันรับเงิน?',
  );

  double? _detailMoney(Object? wire) {
    if (wire is num) return wire.toDouble();
    if (wire is String) return double.tryParse(wire);
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final amt = double.tryParse(_amount.text.trim()) ?? 0;
    final after = (_outstanding - amt).clamp(0.0, double.infinity);

    // iPad keyboard: keep the focused field in view above it.
    return InstantKeyboardInset(child: AlertDialog(
      title: Text('รับชำระเครดิต — ${widget.mechanic.nameTH ?? ''}'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Balance summary.
              _BalanceRow('ยอดค้างปัจจุบัน', _outstanding, size: 28),
              if (_queued > 0)
                Text(
                  'หักรับชำระที่รอส่งเข้าระบบแล้ว ${baht(_queued)}',
                  textAlign: TextAlign.end,
                  style: theme.textTheme.bodySmall,
                ),
              if (amt > 0) ...[
                _BalanceRow('ยอดค้างหลังรับชำระ', after, size: 20),
                // ฿0 alone read as "all good" while the counter was about to
                // take more than is owed. Display only — the confirm on submit
                // is unchanged (owner-ratified 2026-10-12).
                // round2: float noise must not show "เกิน ฿0".
                if (round2(amt - _outstanding) > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Row(
                      children: [
                        Icon(
                          Icons.warning_amber_rounded,
                          size: 18,
                          color: _red(context),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'รับเกินยอดค้าง ${baht(round2(amt - _outstanding))}',
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: _red(context),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
              const SizedBox(height: 18),
              // Amount.
              AppTextFieldLite(
                label: 'จำนวนเงินที่รับ *',
                controller: _amount,
                numeric: true,
                autofocus: true,
                textStyle: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final v in [100, 500, 1000, 2000, 5000])
                    // Sets the amount (it never added) — so no '+' on it.
                    _QuickChip(
                      label: baht(v),
                      onTap: () => setState(() => _amount.text = '$v'),
                    ),
                  _QuickChip(
                    label: 'เต็มจำนวน',
                    onTap: () =>
                        setState(() => _amount.text = _numText(_outstanding)),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              // Method.
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'วิธีชำระ',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                    color: theme.hintColor,
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Row(
                spacing: 8,
                children: [
                  for (final m in ['เงินสด', 'โอน/QR'])
                    Expanded(
                      child: ChoiceButton(
                        m,
                        selected: _method == m,
                        onTap: () => setState(() => _method = m),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              // Note.
              AppTextFieldLite(
                label: 'หมายเหตุ',
                controller: _note,
                hint: 'เช่น เคลียร์บิลเดือน ม.ค.',
              ),
            ],
          ),
        ),
      ),
      actions: [
        AppButton.secondary(
          label: 'ยกเลิก',
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
        ),
        AppButton(
          label: 'บันทึกการรับเงิน',
          icon: Icons.check,
          busy: _busy,
          onPressed: _busy ? null : _submit,
        ),
      ],
    ));
  }
}

class _BalanceRow extends StatelessWidget {
  final String label;
  final double value;
  final double size;
  const _BalanceRow(this.label, this.value, {required this.size});

  @override
  Widget build(BuildContext context) => Row(
    spacing: 8,
    children: [
      Flexible(child: QuietText(label)),
      Expanded(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerRight,
          child: Text(
            baht(value),
            style: TextStyle(fontSize: size, fontWeight: FontWeight.w700),
          ),
        ),
      ),
    ],
  );
}

class _QuickChip extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  const _QuickChip({required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) => OutlinedButton(
    onPressed: onTap,
    style: OutlinedButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 14),
    ),
    child: Text(label),
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// AppTextFieldLite — local labeled field supporting helper/error/custom style.
// (The shared AppTextField doesn't expose helperText / a custom text style, so
//  this small local widget covers the form/payment fields here.)
// ─────────────────────────────────────────────────────────────────────────────
class AppTextFieldLite extends StatelessWidget {
  final String? label;
  final String? hint;
  final String? helperText;
  final String? errorText;
  final TextEditingController? controller;
  final bool numeric;
  final bool autofocus;
  final int maxLines;
  final ValueChanged<String>? onChanged;
  final TextStyle? textStyle;

  const AppTextFieldLite({
    super.key,
    this.label,
    this.hint,
    this.helperText,
    this.errorText,
    this.controller,
    this.numeric = false,
    this.autofocus = false,
    this.maxLines = 1,
    this.onChanged,
    this.textStyle,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (label != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 5),
            child: Text(
              label!,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 13,
                color: theme.hintColor,
              ),
            ),
          ),
        TextField(
          controller: controller,
          autofocus: autofocus,
          maxLines: maxLines,
          style: textStyle,
          keyboardType: numeric
              ? const TextInputType.numberWithOptions(decimal: true)
              : TextInputType.text,
          onChanged: onChanged,
          decoration: InputDecoration(
            hintText: hint,
            helperText: helperText,
            errorText: errorText,
            isDense: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
          ),
        ),
      ],
    );
  }
}
