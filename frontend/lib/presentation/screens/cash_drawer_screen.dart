// CashDrawerScreen — Cash Drawer Management (เปิด-ปิดลิ้นชัก).
//
// Flutter port of pos/CashDrawer.jsx. Reproduces:
//   • open shift (starting cash, with quick-amount chips),
//   • cash in / out entries (shiftsRepoProvider.addDrawerEntry),
//   • the expected-cash summary (starting + cash sales + cash credit payments
//     − cash refunds − cash out + cash in),
//   • close shift (physical cash count + variance vs expected),
//   • blocks new money entries after close (addDrawerEntry throws the Thai
//     message once the shift is closed — we surface it),
//   • once closed, open the next shift the same day (08 §11, #452); each
//     shift counts only its own money — by shift, owner 2026-10-03
//     (`ShiftsRepository.drawerCash`).
// Plus a button to open the daily ClosingReport popup, category chips on a
// cash-out note and the monthly "เงินสดออกไปไหน" popup (owner 2026-10-23).
//
// State is read THROUGH the repo providers (never AppDatabase). The cash-drawer
// math mirrors db.js exactly; Thai strings are copied verbatim from the JSX.

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';

import '../../core/network/server_error_resolver.dart';
import '../../core/router/app_router.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tones.dart';
import '../../core/utils/dates.dart';
import '../../core/utils/money.dart';
import '../../data/db/database.dart';
import '../../data/repositories/shifts_repository.dart';
import '../../data/sync/sync_facade.dart';
import '../../domain/models/aggregates.dart';
import '../../domain/reports/drawer_expense.dart';
import '../widgets/app_button.dart';
import '../widgets/closing_report.dart';
import '../widgets/confirm_dialog.dart';
import '../widgets/device_role_banner.dart';
import '../widgets/drawer_expense_summary.dart';
import '../widgets/empty_state.dart';
import '../widgets/money_input_formatters.dart';
import '../widgets/scan_guard.dart';
import '../widgets/sync_status_builder.dart';
import '../widgets/thai_format.dart';

/// Aggregated read-model for the cash-drawer screen.
class _DrawerData {
  /// The current shift ([currentShiftOf]), or null.
  final ShiftWithEntries? shift;

  /// Its expected cash, piece by piece — [ShiftsRepository.drawerCash], the
  /// same number the repository's cash-out refusal checks, counted by shift
  /// (owner 2026-10-03).
  final DrawerCash cash;
  const _DrawerData({required this.shift, required this.cash});

  double get cashSalesTotal => cash.cashSales;
  double get cashRefundsToday => cash.cashRefunds;
  double get cashCreditPaymentsToday => cash.cashCreditPayments;
  double get totalOut => cash.totalOut;
  double get totalIn => cash.totalIn;
  double get startingCash => cash.startingCash;
  double get expectedCash => cash.expected;
}

/// An opening float the counter must confirm. A shop float is ฿500–5,000, so
/// ฿10,000 — twice the top of that — is never a normal day's amount, and one
/// zero too many on ฿1,000 or more always lands here.
bool isImplausibleFloat(double amount) => amount >= 10000;

class CashDrawerScreen extends StatefulWidget {
  const CashDrawerScreen({super.key});

  @override
  State<CashDrawerScreen> createState() => _CashDrawerScreenState();
}

class _CashDrawerScreenState extends State<CashDrawerScreen> {
  final _startCtl = TextEditingController();
  final _amountCtl = TextEditingController();
  final _noteCtl = TextEditingController();
  final _physCtl = TextEditingController();
  String _entryType = 'out'; // 'out' | 'in'
  // A category chip was tapped for the entry being typed — only then is the
  // note normalised on save (no chip = the note goes exactly as typed).
  bool _chipUsed = false;
  int _tab = 0; // 0 = รายการเงิน, 1 = ปิดลิ้นชัก
  bool _busy = false;
  // Created in initState/_refresh — never inline in build.
  late Future<_DrawerData> _dataFuture;
  // How many ops are still in the outbox — closing waits for zero (08 §11).
  late final Stream<int> _outboxRemaining;

  @override
  void initState() {
    super.initState();
    _dataFuture = _loadData();
    Stream<int> remaining;
    try {
      remaining = context.read<SyncFacade>().outboxRemaining;
    } catch (_) {
      remaining = Stream.value(0);
    }
    _outboxRemaining = remaining;
  }

  Future<_DrawerData> _loadData() async {
    final shiftsRepo = context.read<ShiftsRepository>();
    // An open shift shows whatever day it was opened; a closed one only if
    // it was opened or closed today (owner 2026-10-04 — db.js kept only
    // today's).
    final shift = currentShiftOf(await shiftsRepo.getCashDrawer(), todayKey());
    // No current shift → the screen shows only the open form; nothing to count.
    final cash = shift == null
        ? DrawerCash.empty
        : await shiftsRepo.drawerCash(shift);
    return _DrawerData(shift: shift, cash: cash);
  }

  @override
  void dispose() {
    _startCtl.dispose();
    _amountCtl.dispose();
    _noteCtl.dispose();
    _physCtl.dispose();
    super.dispose();
  }

  void _refresh() => setState(() {
    _dataFuture = _loadData();
  });

  Future<void> _handleOpen() async {
    if (_busy) return;
    final v = double.tryParse(_startCtl.text) ?? 0;
    if (!(v > 0)) {
      _toast('กรุณากรอกเงินตั้งต้นให้ถูกต้อง');
      return;
    }
    // #476: only a `pos` session may open a shift — say so before asking.
    if (isNotPosSession(context)) {
      _toast(notPosDeviceMessage);
      return;
    }
    final repo = context.read<ShiftsRepository>();
    // Before the question, so a second press cannot ask or open again.
    setState(() => _busy = true);
    try {
      // No button has the focus, so a scanner's Enter cannot confirm.
      if (isImplausibleFloat(v) &&
          !await showConfirm(
            context,
            'ตรวจเงินตั้งต้น', // agent ร่าง — owner approval
            // agent ร่าง — owner approval
            'เงินตั้งต้น ${baht(v)} มากกว่าปกติ เปิดกะด้วยยอดนี้ไหม',
            confirmLabel: 'ยืนยัน',
            cancelLabel: 'แก้ไข', // agent ร่าง — owner approval
          )) {
        return;
      }
      if (!mounted) return;
      await repo.openShift(v);
      _startCtl.clear();
      // A new shift starts on its money tab, not the closed count.
      setState(() {
        _tab = 0;
        _dataFuture = _loadData();
      });
    } catch (e) {
      // Opening the drawer could not fail while ShiftsRepository was Drift-only,
      // so this had no catch. ApiShiftsRepository (#56) makes it a network call,
      // and an uncaught error in an async handler shows the counter nothing at
      // all — the drawer silently stays shut. Same shape as _handleAddEntry.
      _toast(_clean(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _handleAddEntry(_DrawerData d) async {
    if (d.shift?.shift.closedAt != null) {
      _toast('ปิดลิ้นชักแล้ว — ไม่สามารถบันทึกรายการเงินเพิ่มได้');
      return;
    }
    final amount = double.tryParse(_amountCtl.text) ?? 0;
    if (amount <= 0) return;
    // Owner 2026-10-03: a cash-out larger than the drawer holds is refused —
    // up front, against the number on this screen. The repository/server
    // refuse it too (a stale screen), and that refusal is shown below.
    if (_entryType == 'out' && exceedsDrawer(amount, d.expectedCash)) {
      _toast(drawerInsufficientCashMessage(d.expectedCash));
      return;
    }
    final repo = context.read<ShiftsRepository>();
    setState(() => _busy = true);
    try {
      // After a chip, an out note is saved in its standard shape
      // (`ค่าไฟ` / `ค่าไฟ: text`); without one it goes exactly as typed.
      final note = _entryType == 'out' && _chipUsed
          ? normaliseExpenseNote(_noteCtl.text)
          : _noteCtl.text;
      await repo.addDrawerEntry(_entryType, amount, note);
      _amountCtl.clear();
      _noteCtl.clear();
      _chipUsed = false;
      _refresh();
    } catch (e) {
      _toast(_clean(e));
      // A refusal means this screen's count was stale — re-read it.
      if (mounted) _refresh();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// A category chip: put its prefix in the note, keep any free text typed,
  /// and leave the cursor at the end so typing continues after it.
  void _setCategory(String category) {
    final text = withExpenseCategory(category, _noteCtl.text);
    setState(() {
      _chipUsed = true;
      _setNote(text);
    });
  }

  void _setNote(String text) => _noteCtl.value = TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(offset: text.length),
  );

  /// The out/in toggle. Leaving เงินออก after a chip drops its prefix (a
  /// cash-in has no category) and forgets the chip.
  void _setEntryType(String value) => setState(() {
    if (value != _entryType && _chipUsed) {
      _setNote(withoutExpenseCategory(_noteCtl.text));
      _chipUsed = false;
    }
    _entryType = value;
  });

  /// Counted − expected: what the close tab, its confirm and the closed
  /// banner all call short, over or exact.
  Color _varianceColor(double v) => v == 0
      ? AppTones.of(context).success
      : v > 0
      ? AppTones.of(context).warning
      : AppTones.of(context).danger;

  static String _varianceLabel(double v) => v == 0
      ? 'ตรงยอด'
      : v > 0
      ? 'เงินเกิน +${baht(v.abs())}'
      : 'เงินขาด −${baht(v.abs())}';

  /// [shownExpected] is what the screen shows; money may have moved since.
  Future<void> _handleClose(double shownExpected) async {
    if (context.isDegraded) {
      _toast('ระบบอยู่ในสถานะออฟไลน์ ไม่สามารถปิดกะได้');
      return;
    }
    final v = double.tryParse(_physCtl.text) ?? -1;
    if (!(v >= 0)) return;
    var expected = shownExpected;
    setState(() => _busy = true);
    try {
      final fresh = await _loadData();
      if (fresh.shift != null) expected = fresh.expectedCash;
    } catch (_) {
      // Never block closing on this read: ask about the amount on screen.
    }
    if (!mounted) return;
    setState(() => _busy = false);
    final variance = round2(round2(v) - expected);
    if (variance != 0) {
      final ok = await showConfirm(
        context,
        _varianceLabel(variance),
        // agent ร่าง — owner approval
        'ควรมี ${baht(expected)} · นับได้ ${baht(v)}\n\nปิดลิ้นชักด้วยยอดนี้เลยไหม',
        danger: variance < 0,
        confirmLabel: 'ปิดลิ้นชักเลย', // agent ร่าง — owner approval
        cancelLabel: 'กลับไปนับใหม่', // agent ร่าง — owner approval
      );
      if (!mounted || _busy) return;
      if (!ok) {
        // Back to counting against the amount the question named.
        if (expected != shownExpected) _refresh();
        return;
      }
    }
    final repo = context.read<ShiftsRepository>();
    setState(() => _busy = true);
    try {
      await repo.closeShift(v);
      _physCtl.clear();
      _refresh();
    } catch (e) {
      // Same reason as _handleOpen: closing is a network call now, and closing
      // the day is the one moment the counter must not be left guessing.
      _toast(_clean(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _clean(Object e) => isDeviceRoleRefusal(e)
      // #476: the server's 403 gets the sentence that says what to do.
      ? notPosDeviceMessage
      : ServerErrorResolver.resolveCounterError(e);

  /// A money box that a barcode scan cannot fill or submit.
  Widget _moneyBox(TextEditingController controller, Widget field) =>
      // agent ร่าง — owner approval
      _scanSafe(controller, 'นี่คือบาร์โค้ด ไม่ใช่จำนวนเงิน', field);

  Widget _scanSafe(
    TextEditingController controller,
    String notice,
    Widget field,
  ) => ScanGuard(
    controller: controller,
    onScan: (_) {
      setState(() {}); // whatever is computed from the amount, back too
      _toast(notice);
    },
    child: field,
  );

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg),
          // #476: the device-role refusal carries its next step.
          action: msg == notPosDeviceMessage
              ? SnackBarAction(
                  label: goToDevicesLabel,
                  // The snackbar can outlive this screen.
                  onPressed: () {
                    if (mounted) context.go(AppRoutes.devices);
                  },
                )
              : null,
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: FutureBuilder<_DrawerData>(
        future: _dataFuture,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snap.hasError) {
            return Center(child: Text('เกิดข้อผิดพลาด: ${snap.error}'));
          }
          return _content(context, snap.data!);
        },
      ),
    );
  }

  Widget _content(BuildContext context, _DrawerData d) {
    final theme = Theme.of(context);
    final now = DateTime.now();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const NotPosDeviceBanner(),
        // Header
        Container(
          padding: const EdgeInsets.fromLTRB(24, 18, 16, 14),
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            border: Border(bottom: BorderSide(color: theme.dividerColor)),
          ),
          // Wrap so the title and the closing-report action reflow onto two
          // lines on narrow (phone) widths instead of a horizontal overflow.
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            runSpacing: 10,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'ลิ้นชักเงินสด',
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    _thaiDateLong(now),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: AppTones.of(context).muted,
                    ),
                  ),
                ],
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  AppButton.secondary(
                    label: 'สรุปยอดปิดร้าน',
                    icon: Icons.summarize_outlined,
                    onPressed: () => showClosingReport(context),
                  ),
                  // Monthly cash-out by category (owner 2026-10-23).
                  AppButton.secondary(
                    label: 'เงินสดออกไปไหน',
                    icon: Icons.receipt_long_outlined,
                    onPressed: () => showDrawerExpenseSummary(context),
                  ),
                ],
              ),
            ],
          ),
        ),
        Expanded(
          child: d.shift == null ? _noShift(context) : _shiftOpen(context, d),
        ),
      ],
    );
  }

  // ── No shift yet ───────────────────────────────────────────────────────
  Widget _noShift(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.point_of_sale,
              size: 48,
              color: AppTones.of(context).muted,
            ),
            const SizedBox(height: 12),
            Text(
              'ยังไม่ได้เปิดร้านวันนี้',
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'กรอกเงินตั้งต้นในลิ้นชักก่อนเริ่มขาย',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: AppTones.of(context).muted,
              ),
            ),
            const SizedBox(height: 20),
            _openShiftForm(context, label: 'เปิดร้าน'),
          ],
        ),
      ),
    );
  }

  /// Starting cash + the open button + quick amounts. Used before the day's
  /// first shift and, once a shift is closed, to open the next one straight
  /// away (08 §11 — several shifts a day, #452).
  Widget _openShiftForm(BuildContext context, {required String label}) {
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 10,
          runSpacing: 10,
          children: [
            Text(
              'เงินตั้งต้น ฿',
              style: theme.textTheme.labelLarge?.copyWith(
                color: AppTones.of(context).muted,
              ),
            ),
            SizedBox(
              width: 160,
              child: _moneyBox(
                _startCtl,
                TextField(
                  controller: _startCtl,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  inputFormatters: moneyInputFormatters,
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                  ),
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: '0',
                  ),
                  onSubmitted: (_) => _handleOpen(),
                ),
              ),
            ),
            AppButton(label: label, busy: _busy, onPressed: _handleOpen),
          ],
        ),
        const SizedBox(height: 12),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          runSpacing: 8,
          children: [500, 1000, 2000, 3000]
              .map(
                (n) => _quickChip(
                  baht(n),
                  () => setState(() => _startCtl.text = '$n'),
                ),
              )
              .toList(),
        ),
      ],
    );
  }

  /// Shown on both tabs once the current shift is closed: the next shift can be
  /// opened at once, no need to wait for tomorrow (08 §11).
  Widget _reopenCard(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: Border.all(color: AppColors.orange.withValues(alpha: 0.4)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // owner-ratified 2026-10-07 — catalogued in 02_API_SCREENS §8.1.1.
          _sectionTitle('เปิดกะใหม่'),
          Text(
            'กรอกเงินตั้งต้นในลิ้นชักก่อนเริ่มขาย',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: AppTones.of(context).muted,
            ),
          ),
          const SizedBox(height: 12),
          _openShiftForm(context, label: 'เปิดกะใหม่'),
        ],
      ),
    );
  }

  // ── Shift open: tabs ───────────────────────────────────────────────────
  Widget _shiftOpen(BuildContext context, _DrawerData d) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Tab bar
        Container(
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            border: Border(bottom: BorderSide(color: theme.dividerColor)),
          ),
          child: Row(
            children: [
              _tabButton('รายการเงิน', Icons.payments_outlined, 0),
              _tabButton('ปิดลิ้นชัก', Icons.lock_outline, 1),
            ],
          ),
        ),
        Expanded(
          child: _tab == 0 ? _drawerTab(context, d) : _closeTab(context, d),
        ),
      ],
    );
  }

  Widget _tabButton(String label, IconData icon, int index) {
    final active = _tab == index;
    final primary = Theme.of(context).colorScheme.primary;
    final color = active ? primary : AppTones.of(context).muted;
    return Expanded(
      child: InkWell(
        onTap: () => setState(() => _tab = index),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: active ? primary : Colors.transparent,
                width: 3,
              ),
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 18, color: color),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontWeight: FontWeight.w700, color: color),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Tab 1: รายการเงิน ──────────────────────────────────────────────────
  Widget _drawerTab(BuildContext context, _DrawerData d) {
    final shift = d.shift!;
    final closed = shift.shift.closedAt != null;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 760;
          final left = _drawerLeft(context, d, closed);
          final right = _drawerRight(context, d);
          if (wide) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: left),
                const SizedBox(width: 24),
                SizedBox(width: 300, child: right),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [left, const SizedBox(height: 24), right],
          );
        },
      ),
    );
  }

  Widget _drawerLeft(BuildContext context, _DrawerData d, bool closed) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (closed) _reopenCard(context),
        // Summary cards — fixed pixel height (was childAspectRatio:2.8, whose
        // width-derived height clipped the baht value + label under text scale).
        GridView(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            mainAxisSpacing: 10,
            crossAxisSpacing: 10,
            mainAxisExtent: 78,
          ),
          children: [
            _summCard('เงินตั้งต้น', d.startingCash, AppTones.of(context).muted),
            _summCard(
              'ยอดขายเงินสด',
              d.cashSalesTotal,
              AppTones.of(context).success,
            ),
            _summCard(
              'รับชำระเครดิต (สด)',
              d.cashCreditPaymentsToday,
              AppTones.of(context).success,
            ),
            _summCard(
              'คืนเงินสด',
              d.cashRefundsToday,
              AppTones.of(context).danger,
            ),
            _summCard('เงินออก', d.totalOut, AppTones.of(context).danger),
            _summCard(
              'เงินเข้า (เพิ่ม)',
              d.totalIn,
              AppTones.of(context).warning,
            ),
          ],
        ),
        const SizedBox(height: 14),
        // Expected
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: AppColors.orange.withValues(alpha: 0.08),
            border: Border.all(color: AppColors.orange.withValues(alpha: 0.3)),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(
                child: Text(
                  'เงินในลิ้นชักที่ควรมี',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: AppTones.of(context).muted,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Text(
                    baht(d.expectedCash),
                    maxLines: 1,
                    softWrap: false,
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        // Add entry form (dimmed + disabled when closed)
        Opacity(
          opacity: closed ? 0.45 : 1,
          child: IgnorePointer(
            ignoring: closed,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _sectionTitle(
                  'บันทึกการเคลื่อนเงิน${closed ? ' — ปิดลิ้นชักแล้ว' : ''}',
                ),
                Row(
                  children: [
                    Expanded(child: _typeButton('เงินออก', 'out')),
                    const SizedBox(width: 8),
                    Expanded(child: _typeButton('เงินเข้า', 'in')),
                  ],
                ),
                const SizedBox(height: 8),
                LayoutBuilder(
                  builder: (context, c) {
                    final amount = _moneyBox(
                      _amountCtl,
                      TextField(
                        controller: _amountCtl,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        inputFormatters: moneyInputFormatters,
                        textAlign: TextAlign.right,
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                        decoration: const InputDecoration(
                          isDense: true,
                          hintText: 'จำนวนเงิน',
                        ),
                        onSubmitted: (_) => _handleAddEntry(d),
                      ),
                    );
                    // A scan ends in Enter, which would save the entry.
                    final note = _scanSafe(
                      _noteCtl,
                      // agent ร่าง — owner approval
                      'นี่คือบาร์โค้ด ไม่ใช่หมายเหตุ',
                      TextField(
                        controller: _noteCtl,
                        decoration: const InputDecoration(
                          isDense: true,
                          hintText:
                              'หมายเหตุ เช่น จ่ายซัพ / เติมทอน / ค่าน้ำมัน',
                        ),
                        onSubmitted: (_) => _handleAddEntry(d),
                      ),
                    );
                    final add = AppButton.secondary(
                      label: '+ เพิ่ม',
                      onPressed: () => _handleAddEntry(d),
                    );
                    // Narrow (phone / zoomed): one row left the note field
                    // ~110px wide — give it its own full-width line.
                    if (c.maxWidth < 480) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(child: amount),
                              const SizedBox(width: 8),
                              add,
                            ],
                          ),
                          const SizedBox(height: 8),
                          note,
                        ],
                      );
                    }
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(width: 130, child: amount),
                        const SizedBox(width: 8),
                        Expanded(child: note),
                        const SizedBox(width: 8),
                        add,
                      ],
                    );
                  },
                ),
                // Cash-out category chips (owner 2026-10-23): a standard
                // note prefix for the monthly "เงินสดออกไปไหน" summary.
                if (_entryType == 'out') ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final c in expenseCategories)
                        _quickChip(c, () => _setCategory(c)),
                    ],
                  ),
                ],
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [100, 200, 500, 1000, 2000]
                      .map(
                        (n) => _quickChip(
                          baht(n),
                          () => setState(() => _amountCtl.text = '$n'),
                        ),
                      )
                      .toList(),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _drawerRight(BuildContext context, _DrawerData d) {
    final theme = Theme.of(context);
    final shift = d.shift!;
    final entries = shift.entries;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionTitle('ประวัติรายการวันนี้'),
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            // A shift still open from an earlier day shows its open date too.
            'เปิดร้าน ${dateKey(shift.shift.openedAt) == todayKey() ? thaiTime(shift.shift.openedAt) : thaiDateTime(shift.shift.openedAt)} · ตั้งต้น ${baht(d.startingCash)}',
            style: theme.textTheme.bodySmall?.copyWith(
              color: AppTones.of(context).muted,
            ),
          ),
        ),
        if (entries.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 20),
            // Ratified by the owner 2026-10-03 (PR #568): only manual cash in/out entries are listed here, not sales.
            child: EmptyState(message: 'ยังไม่มีรายการเงินเข้า/ออก'),
          ),
        for (final e in entries) _entryRow(context, e),
      ],
    );
  }

  Widget _entryRow(BuildContext context, DrawerEntryRow e) {
    final theme = Theme.of(context);
    final isOut = e.type == 'out';
    final accent = isOut
        ? AppTones.of(context).danger
        : AppTones.of(context).success;
    final note = (e.note == null || e.note!.isEmpty)
        ? (isOut ? 'เงินออก' : 'เงินเข้า')
        : e.note!;
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(6),
        border: Border(left: BorderSide(color: accent, width: 3)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  note,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  _hhmm(e.createdAt),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: AppTones.of(context).muted,
                  ),
                ),
              ],
            ),
          ),
          Text(
            '${isOut ? '−' : '+'}${baht(e.amount)}',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
              color: accent,
            ),
          ),
        ],
      ),
    );
  }

  // ── Tab 2: ปิดลิ้นชัก ──────────────────────────────────────────────────
  Widget _closeTab(BuildContext context, _DrawerData d) {
    final theme = Theme.of(context);
    final shift = d.shift!;
    final closed = shift.shift.closedAt != null;
    // A count exists only once the text is a number — a lone "." (allowed
    // mid-typing) must not read as ฿0 and show a false shortfall.
    final parsedPhys = double.tryParse(_physCtl.text);
    final phys = round2(parsedPhys ?? 0);
    final variance = round2(phys - d.expectedCash);
    final hasPhys = parsedPhys != null;
    final varColor = _varianceColor(variance);
    final varLabel = _varianceLabel(variance);
    final counted = shift.shift.physicalCash;
    final closedVariance = counted == null
        ? null
        : round2(counted - d.expectedCash);
    final closedColor = _varianceColor(closedVariance ?? 0);

    // The breakdown rows (label, value, alwaysShow) — filter like the JSX.
    final rows = <List<Object>>[
      ['เงินตั้งต้น', d.startingCash, true],
      ['+ ยอดขายเงินสด', d.cashSalesTotal, true],
      ['+ รับชำระเครดิต (เงินสด)', d.cashCreditPaymentsToday, false],
      ['− คืนเงินสด', d.cashRefundsToday, false],
      ['+ เงินเพิ่มระหว่างวัน', d.totalIn, false],
      ['− เงินออกระหว่างวัน', d.totalOut, false],
    ].where((r) => (r[2] as bool) || (r[1] as double) > 0).toList();

    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (closed)
                Container(
                  key: const Key('drawer-closed-banner'),
                  margin: const EdgeInsets.only(bottom: 16),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: closedColor.withValues(alpha: 0.12),
                    border: Border.all(
                      color: closedColor.withValues(alpha: 0.4),
                    ),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        (closedVariance ?? 0) == 0
                            ? Icons.check_circle
                            : Icons.warning_amber_rounded,
                        color: closedColor,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (closedVariance != null)
                              Text(
                                _varianceLabel(closedVariance),
                                style: theme.textTheme.titleLarge?.copyWith(
                                  color: closedColor,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            Text(
                              'ปิดลิ้นชักแล้วเวลา ${_hhmm(shift.shift.closedAt!)} · นับจริง ${baht(counted ?? 0)}',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: closedColor,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              if (closed) _reopenCard(context),
              _sectionTitle('สรุปยอดเงินสด'),
              for (final r in rows)
                Container(
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(color: theme.dividerColor),
                    ),
                  ),
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          r[0] as String,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: AppTones.of(context).muted,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          baht(r[1] as double),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.right,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              Container(
                decoration: BoxDecoration(
                  border: Border(
                    top: BorderSide(color: theme.dividerColor, width: 2),
                  ),
                ),
                margin: const EdgeInsets.only(top: 4),
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Text(
                        'เงินที่ควรมีในลิ้นชัก',
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        baht(d.expectedCash),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.right,
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              _fieldLabel('นับเงินสดจริงได้ ฿'),
              // The commonest miss: leaving the float out (owner-ratified 2026-10-12).
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  'นับเงินทั้งหมดในลิ้นชัก รวมเงินตั้งต้นด้วย',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: AppTones.of(context).muted,
                  ),
                ),
              ),
              _moneyBox(
                _physCtl,
                TextField(
                  controller: _physCtl,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  inputFormatters: moneyInputFormatters,
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                    fontSize: 26,
                    fontWeight: FontWeight.w700,
                  ),
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: '0',
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(height: 10),
              // The variance row's space is reserved before a count is typed,
              // so it never appears above the close button and pushes it
              // down under a click aimed at it (the #567 pay-button rule).
              Visibility(
                visible: hasPhys,
                maintainSize: true,
                maintainAnimation: true,
                maintainState: true,
                child: Container(
                  margin: const EdgeInsets.only(bottom: 14),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: varColor.withValues(alpha: 0.12),
                    border: Border.all(color: varColor, width: 2),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'ผลต่าง',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (variance == 0) ...[
                                  Icon(
                                    Icons.check_circle,
                                    size: 20,
                                    color: varColor,
                                  ),
                                  const SizedBox(width: 6),
                                ],
                                Flexible(
                                  child: Text(
                                    varLabel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.right,
                                    style: theme.textTheme.titleLarge?.copyWith(
                                      fontWeight: FontWeight.w800,
                                      color: varColor,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      // What the number means for the counter (owner-ratified 2026-10-12).
                      Text(
                        variance == 0
                            ? 'เงินในลิ้นชักตรงกับยอดที่ควรมี'
                            : variance > 0
                            ? 'นับได้มากกว่ายอดที่ควรมี'
                            : 'นับได้น้อยกว่ายอดที่ควรมี — ลองนับใหม่อีกครั้ง',
                        textAlign: TextAlign.right,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: varColor,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SyncStatusBuilder(
                builder: (context, status, isDegraded) {
                  return StreamBuilder<int>(
                    stream: _outboxRemaining,
                    initialData: 0,
                    builder: (context, snap) {
                      final remaining = snap.data ?? 0;
                      final queued = remaining > 0;
                      // Why the button is greyed out — the same three
                      // conditions, shown UNDER the button so it never moves.
                      // owner-ratified 2026-10-12.
                      final String? blocked = !hasPhys
                          ? 'กรอกยอดเงินที่นับได้ก่อน จึงจะปิดลิ้นชักได้'
                          : isDegraded
                          ? 'ระบบออฟไลน์อยู่ — เชื่อมต่ออินเทอร์เน็ตก่อนจึงจะปิดลิ้นชักได้'
                          : queued
                          ? 'มีรายการรอส่งเข้าระบบ $remaining รายการ — รอให้ส่งครบก่อนปิดลิ้นชัก'
                          : null;
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          AppButton(
                            label: 'ยืนยันปิดลิ้นชัก',
                            icon: Icons.lock_outline,
                            busy: _busy,
                            fullWidth: true,
                            onPressed: (hasPhys && !isDegraded && !queued)
                                ? () => _handleClose(d.expectedCash)
                                : null,
                          ),
                          if (blocked != null && !closed)
                            Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Icon(
                                    Icons.info_outline,
                                    size: 18,
                                    color: hasPhys
                                        ? AppTones.of(context).warning
                                        : AppTones.of(context).muted,
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      blocked,
                                      style: theme.textTheme.bodyMedium
                                          ?.copyWith(
                                            color: hasPhys
                                                ? AppTones.of(context).warning
                                                : AppTones.of(context).muted,
                                          ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      );
                    },
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── small reusable widgets ─────────────────────────────────────────────
  Widget _summCard(String label, double value, Color color) {
    return Builder(
      builder: (context) {
        final theme = Theme.of(context);
        return Container(
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            border: Border.all(color: theme.dividerColor),
            borderRadius: BorderRadius.circular(8),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  baht(value),
                  maxLines: 1,
                  softWrap: false,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: color,
                    height: 1,
                  ),
                ),
              ),
              const SizedBox(height: 3),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: AppTones.of(context).muted,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _typeButton(String label, String value) {
    final active = _entryType == value;
    final isOut = value == 'out';
    Color? bg;
    Color? border;
    if (active) {
      if (isOut) {
        bg = AppColors.error.withValues(alpha: 0.15);
        border = AppColors.error;
      } else {
        bg = AppColors.successLight.withValues(alpha: 0.15);
        border = AppColors.successLight;
      }
    }
    return Builder(
      builder: (context) {
        final theme = Theme.of(context);
        // The palette red/green read on the light surface but fall below 3:1
        // on the dark navy one — keep the lighter tones there.
        final dark = theme.brightness == Brightness.dark;
        final Color? fg = !active
            ? null
            : isOut
            ? (dark ? _outOnDark : AppColors.error)
            : (dark ? _inOnDark : AppColors.successLight);
        return InkWell(
          onTap: () => _setEntryType(value),
          borderRadius: BorderRadius.circular(8),
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 8),
            decoration: BoxDecoration(
              color: bg ?? theme.colorScheme.surface,
              border: Border.all(
                color: border ?? theme.dividerColor,
                width: active ? 2 : 1,
              ),
              borderRadius: BorderRadius.circular(8),
            ),
            alignment: Alignment.center,
            // The active choice also carries a check, not colour alone.
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (active) ...[
                  Icon(Icons.check_circle, size: 18, color: fg),
                  const SizedBox(width: 6),
                ],
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: fg ?? AppTones.of(context).muted,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _quickChip(String label, VoidCallback onTap) {
    return Builder(
      builder: (context) {
        final theme = Theme.of(context);
        return InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(6),
          // 44 px tall: the touch minimum.
          // IntrinsicWidth: `alignment` alone makes the Container fill the
          // Wrap's full width.
          child: IntrinsicWidth(
            child: Container(
              constraints: const BoxConstraints(minHeight: 44),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: theme.colorScheme.surface,
                border: Border.all(color: theme.dividerColor),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                label,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: AppTones.of(context).muted,
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _sectionTitle(String title) => Builder(
    builder: (context) {
      final theme = Theme.of(context);
      return Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.only(bottom: 6),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: theme.dividerColor)),
        ),
        child: Text(
          title,
          style: theme.textTheme.labelMedium?.copyWith(
            fontWeight: FontWeight.w700,
            color: AppTones.of(context).muted,
          ),
        ),
      );
    },
  );

  Widget _fieldLabel(String text) => Builder(
    builder: (context) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 5),
        child: Text(
          text,
          style: Theme.of(context).textTheme.labelMedium?.copyWith(
            fontWeight: FontWeight.w700,
            color: AppTones.of(context).muted,
          ),
        ),
      );
    },
  );
}

// Active cash-out / cash-in toggle text on the dark navy surface (the light
// theme uses AppColors.error / successLight).
const Color _outOnDark = Color(0xFFE57373);
const Color _inOnDark = Color(0xFF81C784);

// ── date/time helpers (long Thai date for the header) ────────────────────────
const _thMonths = [
  'มกราคม',
  'กุมภาพันธ์',
  'มีนาคม',
  'เมษายน',
  'พฤษภาคม',
  'มิถุนายน',
  'กรกฎาคม',
  'สิงหาคม',
  'กันยายน',
  'ตุลาคม',
  'พฤศจิกายน',
  'ธันวาคม',
];

String _thaiDateLong(DateTime d) =>
    '${d.day} ${_thMonths[d.month - 1]} ${d.year + 543}';

String _hhmm(DateTime d) =>
    '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
