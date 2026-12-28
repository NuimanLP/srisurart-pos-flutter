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
// Layout: master list on the left, detail panel on the right when a mechanic is
// selected (wide); on narrow screens the detail opens as a full-screen sheet.

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show SynchronousFuture, ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../core/errors/pos_exception.dart';
import '../../core/network/server_error_resolver.dart';
import '../../core/theme/app_tones.dart';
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
import '../widgets/loading_view.dart';
import '../widgets/mechanic_statement_a4.dart';
import '../widgets/money_text.dart';
import '../widgets/search_field.dart';
import '../widgets/sync_status_builder.dart';

// Status colours, readable on both themes.
Color _credit(BuildContext c) => AppTones.of(c).warning; // ยอดค้าง / ลดให้ช่าง
Color _green(BuildContext c) => AppTones.of(c).success; // รับชำระ / ส่วนต่าง
Color _red(BuildContext c) => AppTones.of(c).danger; // เกินวงเงิน

Widget _underNotice(Object? period, VoidCallback onUpdated, Widget body) =>
    Column(
      children: [
        BillHistoryNotice(
          text: mechanicBillsIncomplete,
          period: period,
          onUpdated: onUpdated,
        ),
        Expanded(child: body),
      ],
    );

class MechanicsScreen extends StatefulWidget {
  const MechanicsScreen({super.key});

  @override
  State<MechanicsScreen> createState() => _MechanicsScreenState();
}

class _MechanicsScreenState extends State<MechanicsScreen> {
  String _search = '';
  String? _tab; // 'all' | 'overdue'; null until one is tapped
  String? _selectedId;

  // Created in initState/_refresh — never inline in build.
  late Future<List<MechanicRow>> _mechanicsFuture;
  late Future<List<CreditPaymentRow>> _creditPaymentsFuture;
  // A notifier: the narrow detail page is another route, and new bills must
  // reach it too.
  late final ValueNotifier<Future<List<SaleWithItems>>> _sales;
  late Future<List<PendingCreditPaymentRow>> _pendingFuture;

  @override
  void initState() {
    super.initState();
    _mechanicsFuture = context.read<MechanicsRepository>().getMechanics();
    _creditPaymentsFuture = context
        .read<MechanicsRepository>()
        .getCreditPayments();
    _sales = ValueNotifier(context.read<SalesRepository>().getSales());
    _pendingFuture = _pendingAfter(_mechanicsFuture);
  }

  @override
  void dispose() {
    _sales.dispose();
    super.dispose();
  }

  /// Bills have come in: only the account history changes, once they are read.
  Future<void> _showNewBills() async {
    final sales = await context.read<SalesRepository>().getSales();
    if (mounted) _sales.value = SynchronousFuture(sales);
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
      // Another mechanic also asks for new bills.
      body: _underNotice(_selectedId, _showNewBills, SyncStatusBuilder(
        builder: (context, status, isDegraded) {
          return FutureBuilder<List<MechanicRow>>(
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
              final mechanics = snap.data!;
              final selected = _selectedId == null
                  ? null
                  : mechanics.where((m) => m.id == _selectedId).firstOrNull;
              // Selection may have been deleted externally.
              if (_selectedId != null && selected == null) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) setState(() => _selectedId = null);
                });
              }

              final isWide = MediaQuery.of(context).size.width >= 1000;
              final list = _buildList(mechanics, selected, isDegraded);

              if (!isWide) {
                // Narrow: list only; detail opens as a route/sheet on tap.
                return list;
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: list),
                  if (selected != null)
                    SizedBox(
                      width: 420,
                      child: _DetailPanel(
                        mechanic: selected,
                        sales: _sales,
                        paymentsFuture: _creditPaymentsFuture,
                        onClose: () => setState(() => _selectedId = null),
                        onPayCredit: () => _openPayCredit(selected),
                      ),
                    ),
                ],
              );
            },
          );
        },
      )),
    );
  }

  // ── LIST ──────────────────────────────────────────────────────────────────
  Widget _buildList(
    List<MechanicRow> mechanics,
    MechanicRow? selected,
    bool isDegraded,
  ) {
    final filtered = _filtered(mechanics);
    final totalOutstanding = mechanics.fold<double>(
      0,
      (s, m) => s + m.creditBalance,
    );
    final overLimitCount = mechanics
        .where((m) => m.creditBalance > m.creditLimit && m.creditLimit > 0)
        .length;
    final overdueCount = mechanics.where((m) => m.creditBalance > 0).length;
    // Opens on whoever owes. A search looks through everyone, so a mechanic who
    // owes nothing is not reported as missing.
    final tab =
        _tab ??
        (overdueCount > 0 && _search.trim().isEmpty ? 'overdue' : 'all');
    final visible = tab == 'overdue'
        ? filtered.where((m) => m.creditBalance > 0).toList()
        : filtered;

    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Header.
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 18, 24, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'ช่าง',
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          '${mechanics.length} คน · ยอดค้างรวม ',
                          style: theme.textTheme.bodySmall,
                        ),
                        Text(
                          baht(totalOutstanding),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: _credit(context),
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (overLimitCount > 0)
                          Text(
                            ' · เกินวงเงิน $overLimitCount คน',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: _red(context),
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              AppButton(
                label: '+ เพิ่มช่าง',
                onPressed: isDegraded ? null : _openNew,
              ),
            ],
          ),
        ),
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
        // Tabs.
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _TabButton(
                  label: 'ทั้งหมด (${mechanics.length})',
                  active: tab == 'all',
                  onTap: () => setState(() => _tab = 'all'),
                ),
                _TabButton(
                  label: 'มียอดค้าง ($overdueCount)',
                  active: tab == 'overdue',
                  onTap: () => setState(() => _tab = 'overdue'),
                ),
              ],
            ),
          ),
        ),
        const Divider(height: 1),
        // Search.
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 14, 24, 8),
          child: SearchField(
            hint: 'ค้นหาชื่อ / ชื่อเล่น / เบอร์ / รหัส',
            onChanged: (v) => setState(() {
              // A new search starts from everyone, whichever tab was tapped.
              if (_search.trim().isEmpty) _tab = null;
              _search = v;
            }),
          ),
        ),
        // Rows.
        Expanded(
          child: visible.isEmpty
              ? const EmptyState(message: 'ไม่พบช่าง')
              : LayoutBuilder(
                  builder: (context, c) {
                    // The 24px list padding on each side comes off first.
                    final rowWidth = c.maxWidth - 48;
                    final compact = rowWidth < _MechanicRowTile.wideMin;
                    final phoneColumn =
                        rowWidth >= _MechanicRowTile.phoneColumnMin;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (!compact)
                          _MechanicListHeader(phoneColumn: phoneColumn),
                        Expanded(
                          child: ListView.separated(
                            padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
                            itemCount: visible.length,
                            separatorBuilder: (_, _) =>
                                const Divider(height: 1),
                            itemBuilder: (_, i) {
                              final m = visible[i];
                              return _MechanicRowTile(
                                mechanic: m,
                                selected: selected?.id == m.id,
                                compact: compact,
                                phoneColumn: phoneColumn,
                                onTap: () => _onSelect(m),
                                onEdit: isDegraded ? null : () => _openEdit(m),
                                onDelete: isDegraded ? null : () => _remove(m),
                              );
                            },
                          ),
                        ),
                      ],
                    );
                  },
                ),
        ),
      ],
    );
  }

  void _onSelect(MechanicRow m) {
    final isWide = MediaQuery.of(context).size.width >= 1000;
    setState(() => _selectedId = m.id);
    if (!isWide) {
      // Narrow: open detail as a full-screen sheet.
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => _DetailSheet(
            mechanicId: m.id,
            mechanicsFuture: _mechanicsFuture,
            sales: _sales,
            paymentsFuture: _creditPaymentsFuture,
            onPayCredit: _openPayCredit,
          ),
        ),
      );
    }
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
        _sales.value = context.read<SalesRepository>().getSales();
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
    final color = rejected > 0 ? _red(context) : _credit(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
      child: Material(
        color: color.withValues(alpha: 0.1),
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
                          style: TextStyle(color: rejected ? _red(context) : _credit(context)),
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
// TAB BUTTON
// ─────────────────────────────────────────────────────────────────────────────
class _TabButton extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;
  const _TabButton({
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Container(
        // 44 px tall with the text and the 3 px underline.
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: active
                  ? Theme.of(context).colorScheme.primary
                  : Colors.transparent,
              width: 3,
            ),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 14,
            color: active
                ? Theme.of(context).colorScheme.primary
                : AppTones.of(context).muted,
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// LIST ROW TILE
// ─────────────────────────────────────────────────────────────────────────────
/// Column headings over the wide (table) list — two unlabelled money columns
/// side by side made it easy to read ยอดซื้อ as the debt. Flexes match
/// [_MechanicRowTile]'s wide row. Headings are owner-ratified 2026-10-12.
class _MechanicListHeader extends StatelessWidget {
  final bool phoneColumn;
  const _MechanicListHeader({required this.phoneColumn});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.bodySmall?.copyWith(
      fontWeight: FontWeight.w700,
      color: theme.hintColor,
    );
    Widget cell(String t, int flex, {bool end = false}) => Expanded(
      flex: flex,
      child: Text(
        t,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textAlign: end ? TextAlign.right : TextAlign.left,
        style: style,
      ),
    );
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 24),
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 6),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: theme.dividerColor)),
      ),
      child: Row(
        children: [
          SizedBox(width: 64, child: Text('รหัส', style: style)),
          cell('ชื่อช่าง', 6),
          cell('อู่ / ร้าน', 4),
          if (phoneColumn) ...[
            const SizedBox(width: 6),
            SizedBox(
              width: _MechanicRowTile.phoneWidth,
              child: Text('เบอร์โทร', maxLines: 1, style: style),
            ),
          ],
          const SizedBox(width: _MechanicRowTile.moneyGap),
          cell('ยอดซื้อ', phoneColumn ? 4 : 5, end: true),
          const SizedBox(width: _MechanicRowTile.moneyGap),
          cell('ยอดค้าง', phoneColumn ? 4 : 5, end: true),
          const SizedBox(width: _MechanicRowTile.moneyGap),
          cell('วงเงิน', phoneColumn ? 4 : 5, end: true),
          // The two action icons.
          const SizedBox(width: 96),
        ],
      ),
    );
  }
}

class _MechanicRowTile extends StatelessWidget {
  final MechanicRow mechanic;
  final bool selected;

  /// Two-line phone layout instead of the 7-column table row.
  final bool compact;

  /// Table row only: the phone number in its own column, or under the name so
  /// the money columns get its width (iPad portrait).
  final bool phoneColumn;
  final VoidCallback onTap;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  /// Below this row width the table columns are crushed (~15px each at 390).
  static const double wideMin = 640;

  /// Below this row width a phone column leaves under 100 px for a money
  /// column, and six-figure amounts with satang shrank to about 9 px.
  static const double phoneColumnMin = 840;
  static const double moneyGap = 8;

  /// A phone number on one line; a share of the row broke it on the iPad.
  static const double phoneWidth = 100;

  const _MechanicRowTile({
    required this.mechanic,
    required this.selected,
    this.compact = false,
    this.phoneColumn = true,
    required this.onTap,
    this.onEdit,
    this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final m = mechanic;
    final theme = Theme.of(context);
    final bal = m.creditBalance;
    final lim = m.creditLimit;
    final overLimit = lim > 0 && bal > lim;
    final ratio = lim > 0 ? (bal / lim).clamp(0.0, 1.0) : 0.0;

    Color rowBg = Colors.transparent;
    if (overLimit) {
      rowBg = _red(context).withValues(alpha: 0.06);
    } else if (selected) {
      rowBg = theme.colorScheme.primary.withValues(alpha: 0.08);
    }

    final barColor = overLimit ? _red(context) : (ratio > 0.8 ? _credit(context) : _green(context));
    final actions = [
      IconButton(
        tooltip: 'แก้ไข',
        icon: const Icon(Icons.edit_outlined, size: 20),
        onPressed: onEdit,
      ),
      IconButton(
        tooltip: 'ลบ',
        icon: const Icon(Icons.delete_outline, size: 20),
        onPressed: onDelete,
      ),
    ];

    if (compact) {
      final sub = [
        m.code,
        if ((m.shopName ?? '').isNotEmpty) m.shopName!,
        if ((m.phone ?? '').isNotEmpty) m.phone!,
      ].join(' · ');
      return InkWell(
        onTap: onTap,
        child: Container(
          color: rowBg,
          padding: const EdgeInsets.fromLTRB(8, 10, 0, 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    RichText(
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      text: TextSpan(
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                          color: theme.colorScheme.onSurface,
                        ),
                        children: [
                          TextSpan(text: m.nameTH ?? ''),
                          if ((m.nickname ?? '').isNotEmpty)
                            TextSpan(
                              text: '  (${m.nickname})',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.hintColor,
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      sub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.hintColor,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              // The debt is the number that matters on this list.
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 120),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (bal > 0)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (overLimit)
                            Padding(
                              padding: const EdgeInsets.only(right: 4),
                              child: Icon(
                                Icons.warning_amber_rounded,
                                size: 18,
                                color: _red(context),
                              ),
                            ),
                          Flexible(
                            child: MoneyText(
                              bal,
                              color: overLimit ? _red(context) : _credit(context),
                              scaleDown: true,
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 16,
                              ),
                            ),
                          ),
                        ],
                      )
                    else
                      Text('—', style: TextStyle(color: theme.hintColor)),
                    if (lim > 0 && bal > 0) ...[
                      const SizedBox(height: 4),
                      SizedBox(
                        width: 80,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(2),
                          child: LinearProgressIndicator(
                            value: ratio,
                            minHeight: 4,
                            backgroundColor: theme.dividerColor,
                            color: barColor,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              ...actions,
            ],
          ),
        ),
      );
    }

    final moneyFlex = phoneColumn ? 4 : 5;
    final name = RichText(
      text: TextSpan(
        style: theme.textTheme.titleSmall?.copyWith(
          fontWeight: FontWeight.w700,
          color: theme.colorScheme.onSurface,
        ),
        children: [
          TextSpan(text: m.nameTH ?? ''),
          if ((m.nickname ?? '').isNotEmpty)
            TextSpan(
              text: '  (${m.nickname})',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.hintColor,
              ),
            ),
        ],
      ),
    );
    final phone = FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: Text(
        m.phone ?? '',
        style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
      ),
    );

    return InkWell(
      onTap: onTap,
      child: Container(
        color: rowBg,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            // Code.
            SizedBox(
              width: 64,
              child: Text(
                m.code,
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 13,
                  color: AppTones.of(context).muted,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            // Name + nickname.
            Expanded(
              flex: 6,
              child: phoneColumn
                  ? name
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [name, phone],
                    ),
            ),
            // Shop / phone.
            Expanded(
              flex: 4,
              child: Text(
                (m.shopName ?? '').isNotEmpty ? m.shopName! : '—',
                style: theme.textTheme.bodyMedium,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (phoneColumn) ...[
              const SizedBox(width: 6),
              SizedBox(width: phoneWidth, child: phone),
            ],
            // Without the gap two long amounts read as one number.
            const SizedBox(width: moneyGap),
            // ยอดซื้อ.
            Expanded(
              flex: moneyFlex,
              child: Align(
                alignment: Alignment.centerRight,
                child: MoneyText(m.totalSales, scaleDown: true),
              ),
            ),
            const SizedBox(width: moneyGap),
            // ยอดค้าง.
            Expanded(
              flex: moneyFlex,
              child: Align(
                alignment: Alignment.centerRight,
                child: bal > 0
                    ? Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: MoneyText(
                              bal,
                              scaleDown: true,
                              color: _credit(context),
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if (overLimit)
                            Padding(
                              padding: const EdgeInsets.only(left: 2),
                              child: Icon(
                                Icons.warning_amber_rounded,
                                size: 16,
                                color: _red(context),
                              ),
                            ),
                        ],
                      )
                    : Text('—', style: TextStyle(color: theme.hintColor)),
              ),
            ),
            const SizedBox(width: moneyGap),
            // วงเงิน + bar.
            Expanded(
              flex: moneyFlex,
              child: lim > 0
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(baht(lim), style: theme.textTheme.bodySmall),
                        // A short bar under the amount — full column width
                        // read as an input underline. None when nothing is
                        // owed: an empty one looked like a used-up limit.
                        if (bal > 0) ...[
                          const SizedBox(height: 3),
                          SizedBox(
                            width: 80,
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(2),
                              child: LinearProgressIndicator(
                                value: ratio,
                                minHeight: 4,
                                backgroundColor: theme.dividerColor,
                                color: barColor,
                              ),
                            ),
                          ),
                        ],
                      ],
                    )
                  : Align(
                      alignment: Alignment.centerRight,
                      child: Text(
                        '—',
                        style: TextStyle(color: theme.hintColor),
                      ),
                    ),
            ),
            // Actions.
            ...actions,
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// DETAIL SHEET (narrow) — watches the live mechanic by id.
// ─────────────────────────────────────────────────────────────────────────────
class _DetailSheet extends StatelessWidget {
  final String mechanicId;
  final Future<List<MechanicRow>> mechanicsFuture;
  final ValueListenable<Future<List<SaleWithItems>>> sales;
  final Future<List<CreditPaymentRow>> paymentsFuture;
  final Future<void> Function(MechanicRow) onPayCredit;
  const _DetailSheet({
    required this.mechanicId,
    required this.mechanicsFuture,
    required this.sales,
    required this.paymentsFuture,
    required this.onPayCredit,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('รายละเอียดช่าง')),
      // The list's own notice, still there under this page, hands on the bills.
      body: _underNotice(null, () {}, FutureBuilder<List<MechanicRow>>(
        future: mechanicsFuture,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const LoadingView();
          }
          if (snap.hasError) {
            return Center(child: Text('${snap.error}'));
          }
          final m = snap.data!.where((x) => x.id == mechanicId).firstOrNull;
          if (m == null) {
            return const EmptyState(message: 'ไม่พบช่าง');
          }
          return _DetailPanel(
            mechanic: m,
            sales: sales,
            paymentsFuture: paymentsFuture,
            onPayCredit: () => onPayCredit(m),
          );
        },
      )),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// DETAIL PANEL
// ─────────────────────────────────────────────────────────────────────────────
class _DetailPanel extends StatelessWidget {
  final MechanicRow mechanic;
  final ValueListenable<Future<List<SaleWithItems>>> sales;
  final Future<List<CreditPaymentRow>> paymentsFuture;

  /// Null on the narrow page, whose app bar already has a back button.
  final VoidCallback? onClose;
  final VoidCallback onPayCredit;

  const _DetailPanel({
    required this.mechanic,
    required this.sales,
    required this.paymentsFuture,
    this.onClose,
    required this.onPayCredit,
  });

  @override
  Widget build(BuildContext context) {
    final m = mechanic;
    final theme = Theme.of(context);
    final bal = m.creditBalance;
    final lim = m.creditLimit;
    final overLimit = lim > 0 && bal > lim;
    final ratio = lim > 0 ? (bal / lim).clamp(0.0, 1.0) : 0.0;

    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        border: Border(left: BorderSide(color: theme.dividerColor)),
      ),
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          // Header.
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      m.nameTH ?? '',
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${m.code} · ${(m.shopName ?? '').isNotEmpty ? m.shopName : (m.phone ?? '')}',
                      style: theme.textTheme.bodySmall,
                    ),
                    if ((m.note ?? '').isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          '"${m.note}"',
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontStyle: FontStyle.italic,
                            color: theme.hintColor,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (onClose != null)
                IconButton(
                  tooltip: 'ปิด',
                  icon: const Icon(Icons.close),
                  onPressed: onClose,
                ),
            ],
          ),
          const SizedBox(height: 16),
          // Credit card.
          if (bal > 0 || lim > 0)
            _CreditCard(
              bal: bal,
              lim: lim,
              overLimit: overLimit,
              ratio: ratio,
              onPay: bal > 0 ? onPayCredit : null,
            ),
          // Stats grid.
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(
                child: _StatBox(label: 'ยอดซื้อสะสม', value: m.totalSales),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _StatBox(
                  label: 'ลดให้ช่าง',
                  value: m.totalCredit,
                  color: _credit(context),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _StatBox(
                  label: 'ส่วนต่างช่าง',
                  value: m.totalMarkup,
                  color: _green(context),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          // Credit statement / ใบวางบิล (survey 2026-10-23 §4.2).
          Align(
            alignment: Alignment.centerRight,
            child: _StatementButton(mechanic: m),
          ),
          const SizedBox(height: 12),
          // History.
          _AccountHistory(
            mechanic: m,
            sales: sales,
            paymentsFuture: paymentsFuture,
          ),
        ],
      ),
    );
  }
}

class _CreditCard extends StatelessWidget {
  final double bal;
  final double lim;
  final bool overLimit;
  final double ratio;
  final VoidCallback? onPay;

  const _CreditCard({
    required this.bal,
    required this.lim,
    required this.overLimit,
    required this.ratio,
    required this.onPay,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accent = overLimit ? _red(context) : _credit(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: overLimit ? 0.10 : 0.08),
        border: Border.all(color: accent, width: 2),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      // agent ร่าง — owner approval
                      'ยอดเครดิตค้างชำระ${overLimit ? ' · เกินวงเงิน' : ''}',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                        color: accent,
                      ),
                    ),
                    const SizedBox(height: 2),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        baht(bal),
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 32,
                          height: 1,
                          color: accent,
                        ),
                      ),
                    ),
                    if (lim > 0)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Wrap(
                          spacing: 10,
                          children: [
                            Text(
                              'วงเงิน ${baht(lim)}',
                              style: theme.textTheme.bodySmall,
                            ),
                            // What is left to sell on credit — no mental
                            // arithmetic at the counter (owner-ratified 2026-10-12).
                            Text(
                              overLimit
                                  ? 'เกินวงเงิน ${baht(round2(bal - lim))}'
                                  : 'ใช้ได้อีก ${baht(round2(lim - bal))}',
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontWeight: FontWeight.w700,
                                color: overLimit ? _red(context) : _green(context),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              if (onPay != null)
                FilledButton.icon(
                  onPressed: onPay,
                  icon: const Icon(Icons.payments_outlined),
                  label: const Text('รับชำระ'),
                ),
            ],
          ),
          if (lim > 0)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: LinearProgressIndicator(
                  value: ratio,
                  minHeight: 6,
                  backgroundColor: theme.dividerColor,
                  color: overLimit ? _red(context) : (ratio > 0.8 ? _credit(context) : _green(context)),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _StatBox extends StatelessWidget {
  final String label;
  final double value;
  final Color? color;
  const _StatBox({required this.label, required this.value, this.color});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = color;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: c == null
            ? theme.colorScheme.surface
            : c.withValues(alpha: 0.06),
        border: Border.all(
          color: c == null ? theme.dividerColor : c.withValues(alpha: 0.3),
        ),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 13,
              color: c ?? theme.hintColor,
            ),
          ),
          const SizedBox(height: 4),
          // Three boxes share a phone-width row: shrink, never wrap a digit.
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              baht(value),
              maxLines: 1,
              style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 22,
                color: c ?? theme.colorScheme.onSurface,
              ),
            ),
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
  final ValueListenable<Future<List<SaleWithItems>>> sales;
  final Future<List<CreditPaymentRow>> paymentsFuture;
  const _AccountHistory({
    required this.mechanic,
    required this.sales,
    required this.paymentsFuture,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ValueListenableBuilder(
      valueListenable: sales,
      builder: (context, salesFuture, _) => FutureBuilder<List<SaleWithItems>>(
      future: salesFuture,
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
            final shown = merged.take(40).toList();

            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'ประวัติเดินบัญชี (${sales.length} ขาย · ${pays.length} รับชำระ)',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                          color: theme.hintColor,
                        ),
                      ),
                      const Divider(height: 12),
                    ],
                  ),
                ),
                if (merged.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Center(
                      child: Text(
                        'ยังไม่มีประวัติ',
                        style: TextStyle(color: theme.hintColor),
                      ),
                    ),
                  )
                else
                  ...shown.map(
                    (e) => Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: e.isPayment
                          ? _PaymentRow(payment: e.payment!)
                          : _SaleRow(sale: e.sale!),
                    ),
                  ),
              ],
            );
          },
        );
      },
      ),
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

class _PaymentRow extends StatelessWidget {
  final CreditPaymentRow payment;
  const _PaymentRow({required this.payment});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = payment;
    final note = (p.note ?? '').isNotEmpty ? ' · ${p.note}' : '';
    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(6),
        border: Border(left: BorderSide(color: _green(context), width: 3)),
      ),
      padding: const EdgeInsets.fromLTRB(9, 10, 12, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  p.receiptNo,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 13,
                    color: _green(context),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _historyDateTime(p.date),
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 2),
                Text(
                  'รับชำระเครดิต$note',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.hintColor,
                  ),
                ),
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '−${baht(p.amount)}',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 18,
                  color: _green(context),
                ),
              ),
              Text(
                'ลดยอดค้าง',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.hintColor,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SaleRow extends StatelessWidget {
  final SaleWithItems sale;
  const _SaleRow({required this.sale});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = sale.sale;
    final d = s.mechanicDelta ?? 0;
    final isCredit = s.paymentMethod == 'เครดิตช่าง';
    final itemCount = sale.items.length;

    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(6),
        border: isCredit
            ? Border(left: BorderSide(color: _credit(context), width: 3))
            : null,
      ),
      padding: isCredit
          ? const EdgeInsets.fromLTRB(9, 10, 12, 10)
          : const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  s.receiptNo,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 13,
                    color: AppTones.of(context).muted,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _historyDateTime(s.date),
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 2),
                Text(
                  '$itemCount รายการ${isCredit ? ' · เครดิต' : ' · ${s.paymentMethod}'}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.hintColor,
                  ),
                ),
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '${isCredit ? '+' : ''}${baht(s.total)}',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 18,
                  color: isCredit ? _credit(context) : theme.colorScheme.onSurface,
                ),
              ),
              if (d.abs() > 0.01)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    // agent ร่าง — owner approval
                    '${d > 0 ? '+' : '−'}${baht(d.abs())} ${d > 0 ? 'ส่วนต่าง' : 'ลดให้'}',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                      color: d > 0 ? _green(context) : _credit(context),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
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
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: _credit(context).withValues(alpha: 0.08),
                  border: Border.all(color: _credit(context).withValues(alpha: 0.3)),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Column(
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Flexible(
                          child: Text(
                            'ยอดค้างปัจจุบัน',
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerRight,
                            child: Text(
                              baht(_outstanding),
                              style: TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 24,
                                height: 1,
                                color: _credit(context),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (_queued > 0)
                      Align(
                        alignment: Alignment.centerRight,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            'หักรับชำระที่รอส่งเข้าระบบแล้ว ${baht(_queued)}',
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                      ),
                    if (amt > 0) ...[
                      const Divider(height: 16),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Flexible(
                            child: Text(
                              'ยอดค้างหลังรับชำระ',
                              style: theme.textTheme.bodySmall,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerRight,
                              child: Text(
                                baht(after),
                                style: TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 20,
                                  color: after == 0 ? _green(context) : _credit(context),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      // A green ฿0 alone read as "all good" while the counter
                      // was about to take more than is owed. Display only —
                      // the confirm on submit is unchanged (owner-ratified 2026-10-12).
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
                  ],
                ),
              ),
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
                children: [
                  for (final m in ['เงินสด', 'โอน/QR'])
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: _MethodButton(
                          label: m,
                          active: _method == m,
                          onTap: () => setState(() => _method = m),
                        ),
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

class _QuickChip extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  const _QuickChip({required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return OutlinedButton(
      onPressed: onTap,
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        minimumSize: const Size(0, 44),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        foregroundColor: theme.hintColor,
        side: BorderSide(color: theme.dividerColor),
      ),
      child: Text(
        label,
        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
      ),
    );
  }
}

class _MethodButton extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;
  const _MethodButton({
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        constraints: const BoxConstraints(minHeight: 48),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active ? theme.colorScheme.primary : Colors.transparent,
          border: Border.all(
            color: active ? theme.colorScheme.primary : theme.dividerColor,
          ),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 14,
            color: active ? theme.colorScheme.onPrimary : theme.hintColor,
          ),
        ),
      ),
    );
  }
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
