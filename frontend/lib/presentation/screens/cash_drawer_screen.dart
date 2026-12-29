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
import '../../core/theme/app_type.dart';
import '../../core/utils/dates.dart';
import '../../core/utils/money.dart';
import '../../data/db/database.dart';
import '../../data/repositories/shifts_repository.dart';
import '../../data/sync/sync_facade.dart';
import '../../domain/models/aggregates.dart';
import '../../domain/reports/drawer_expense.dart';
import '../widgets/amount_row.dart';
import '../widgets/app_button.dart';
import '../widgets/app_card.dart';
import '../widgets/closing_report.dart';
import '../widgets/confirm_dialog.dart';
import '../widgets/device_role_banner.dart';
import '../widgets/drawer_expense_summary.dart';
import '../widgets/money_input_formatters.dart';
import '../widgets/page_controls.dart';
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
  // The money entry in the form, until it is edited: pressed again after a lost
  // answer it is the same one, however late (`PendingWrites`).
  var _entry = Object();
  var _entryForm = ('out', '', '');
  // ปิดลิ้นชัก was pressed: the count takes the place of the money entries.
  bool _counting = false;
  bool _busy = false;
  // Created in initState/_refresh — never inline in build.
  late Future<_DrawerData> _dataFuture;
  // How many ops are still in the outbox — closing waits for zero (08 §11).
  late final Stream<int> _outboxRemaining;

  @override
  void initState() {
    super.initState();
    _amountCtl.addListener(_entryEdited);
    _noteCtl.addListener(_entryEdited);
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
      // A new shift starts on its money entries, not the last one's count.
      setState(() {
        _counting = false;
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
      await repo.addDrawerEntry(_entryType, amount, note, action: _entry);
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

  /// The fields tell of a moved cursor too; that is no edit.
  void _entryEdited() {
    final form = (_entryType, _amountCtl.text, _noteCtl.text);
    if (form == _entryForm) return;
    _entryForm = form;
    _entry = Object();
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
    _entryEdited();
  });

  /// Counted − expected: what the count, its confirm and the closed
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
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const NotPosDeviceBanner(),
          PageControls(
            actions: [
              // Monthly cash-out by category (owner 2026-10-23).
              PageChip(
                onTap: () => showDrawerExpenseSummary(context),
                child: const Text('เงินสดออกไปไหน'),
              ),
              PageChip(
                onTap: () => showClosingReport(context),
                child: const Text('สรุปยอดปิดร้าน'),
              ),
            ],
          ),
          Expanded(
            child: FutureBuilder<_DrawerData>(
              future: _dataFuture,
              builder: (context, snap) {
                if (snap.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snap.hasError) {
                  return Center(child: Text('เกิดข้อผิดพลาด: ${snap.error}'));
                }
                final d = snap.data!;
                return d.shift == null ? _noShift() : _shift(d);
              },
            ),
          ),
        ],
      ),
    );
  }

  static const _pagePadding = EdgeInsets.fromLTRB(14, 0, 14, 14);

  // ── No shift yet ───────────────────────────────────────────────────────
  Widget _noShift() => SingleChildScrollView(
    padding: _pagePadding,
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: AppCard(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'ยังไม่ได้เปิดร้านวันนี้',
                style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              _openShiftForm(label: 'เปิดร้าน'),
            ],
          ),
        ),
      ),
    ),
  );

  /// Starting cash, quick amounts and the open button. Used before the day's
  /// first shift and, once a shift is closed, to open the next one straight
  /// away (08 §11 — several shifts a day, #452).
  Widget _openShiftForm({required String label}) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text('กรอกเงินตั้งต้นในลิ้นชักก่อนเริ่มขาย', style: _mutedStyle),
      const SizedBox(height: 16),
      const Text('เงินตั้งต้น ฿', style: _labelStyle),
      const SizedBox(height: 6),
      _moneyBox(
        _startCtl,
        TextField(
          controller: _startCtl,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: moneyInputFormatters,
          textAlign: TextAlign.right,
          style: _bigInput,
          decoration: _boxed('0'),
          onSubmitted: (_) => _handleOpen(),
        ),
      ),
      const SizedBox(height: 10),
      _quickAmounts([500, 1000, 2000, 3000], _startCtl),
      const SizedBox(height: 20),
      AppButton(
        label: label,
        busy: _busy,
        big: true,
        fullWidth: true,
        onPressed: _handleOpen,
      ),
    ],
  );

  // ── A shift: the work at the left, the drawer's sum at the right ─────────
  Widget _shift(_DrawerData d) {
    final closed = d.shift!.shift.closedAt != null;
    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= 760;
        final work = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (closed) ...[
              // owner-ratified 2026-10-07 — catalogued in 02_API_SCREENS §8.1.1.
              AppCard(
                title: 'เปิดกะใหม่',
                child: _openShiftForm(label: 'เปิดกะใหม่'),
              ),
              const SizedBox(height: 10),
            ],
            if (!closed && _counting)
              _countCard(d)
            else ...[
              if (!closed) ...[_entryCard(d), const SizedBox(height: 10)],
              _entriesCard(d.shift!.entries),
            ],
          ],
        );
        final sum = _sumPane(d, fill: wide);
        if (!wide) {
          return SingleChildScrollView(
            key: ValueKey(_counting), // the count opens at its top
            padding: _pagePadding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 10,
              // Counting starts with the count.
              children: !closed && _counting ? [work, sum] : [sum, work],
            ),
          );
        }
        return Padding(
          padding: _pagePadding,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 10,
            children: [
              Expanded(child: SingleChildScrollView(child: work)),
              SizedBox(width: 400, child: sum),
            ],
          ),
        );
      },
    );
  }

  /// Is the shift open, what should be in the drawer, and the next step.
  /// [fill]: as high as the page, the sum and the button at its foot.
  Widget _sumPane(_DrawerData d, {required bool fill}) {
    final scheme = Theme.of(context).colorScheme;
    final shift = d.shift!.shift;
    final closed = shift.closedAt != null;
    final lines = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
      child: Column(
        children: [
          AmountRow('เงินตั้งต้น', baht(d.startingCash)),
          AmountRow('+ ยอดขายเงินสด', baht(d.cashSalesTotal)),
          if (d.cashCreditPaymentsToday > 0)
            AmountRow(
              '+ รับชำระเครดิต (เงินสด)',
              baht(d.cashCreditPaymentsToday),
            ),
          if (d.cashRefundsToday > 0)
            AmountRow('− คืนเงินสด', baht(d.cashRefundsToday)),
          if (d.totalIn > 0)
            AmountRow('+ เงินเพิ่มระหว่างวัน', baht(d.totalIn)),
          if (d.totalOut > 0)
            AmountRow('− เงินออกระหว่างวัน', baht(d.totalOut)),
        ],
      ),
    );
    return Material(
      color: scheme.surface,
      borderRadius: BorderRadius.circular(10),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: fill ? MainAxisSize.max : MainAxisSize.min,
        children: [
          Container(
            color: Theme.of(context).brightness == Brightness.dark
                ? AppColors.navyLight
                : AppColors.navy,
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  closed ? 'ปิดลิ้นชักแล้ว' : 'เปิดกะอยู่',
                  style: AppType.name.copyWith(color: AppColors.white),
                ),
                Text(
                  // A shift still open from an earlier day shows its open date too.
                  'เปิดร้าน ${dateKey(shift.openedAt) == todayKey() ? thaiTime(shift.openedAt) : thaiDateTime(shift.openedAt)} · ตั้งต้น ${baht(d.startingCash)}',
                  style: AppType.second.copyWith(color: AppColors.gray300),
                ),
              ],
            ),
          ),
          if (fill)
            Expanded(child: SingleChildScrollView(child: lines))
          else
            lines,
          Container(
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: scheme.primary, width: 2)),
            ),
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('เงินในลิ้นชักที่ควรมี', style: _labelStyle),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Text(
                    baht(d.expectedCash),
                    style: const TextStyle(
                      fontSize: 42,
                      height: 1.35,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (closed) ...[
                  const SizedBox(height: 8),
                  _closedBanner(d),
                ] else if (!_counting) ...[
                  const SizedBox(height: 8),
                  AppButton(
                    label: 'ปิดลิ้นชัก',
                    big: true,
                    onPressed: () => setState(() => _counting = true),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// How the closed shift ended: exact, over or short.
  Widget _closedBanner(_DrawerData d) {
    final shift = d.shift!.shift;
    final counted = shift.physicalCash;
    final variance = counted == null ? null : round2(counted - d.expectedCash);
    final color = _varianceColor(variance ?? 0);
    return Container(
      key: const Key('drawer-closed-banner'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        spacing: 10,
        children: [
          Icon(
            (variance ?? 0) == 0
                ? Icons.check_circle
                : Icons.warning_amber_rounded,
            color: color,
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (variance != null)
                  Text(
                    _varianceLabel(variance),
                    style: AppType.amount.copyWith(color: color),
                  ),
                Text(
                  'ปิดลิ้นชักแล้วเวลา ${thaiTime(shift.closedAt!)} · นับจริง ${baht(counted ?? 0)}',
                  style: AppType.second,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── รายการเงิน: money in and out while the shift is open ─────────────────
  Widget _entryCard(_DrawerData d) => AppCard(
    title: 'บันทึกการเคลื่อนเงิน',
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SegmentedButton<String>(
          style: const ButtonStyle(
            padding: WidgetStatePropertyAll(EdgeInsets.symmetric(vertical: 13)),
            visualDensity: VisualDensity.standard,
            textStyle: WidgetStatePropertyAll(
              TextStyle(
                fontFamily: 'Sarabun',
                fontSize: 17,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          segments: const [
            ButtonSegment(value: 'out', label: Text('เงินออก')),
            ButtonSegment(value: 'in', label: Text('เงินเข้า')),
          ],
          selected: {_entryType},
          onSelectionChanged: (s) => _setEntryType(s.single),
        ),
        const SizedBox(height: 12),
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
                decoration: _labelled('จำนวนเงิน'),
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
                style: const TextStyle(fontSize: 17),
                decoration: _labelled(
                  'หมายเหตุ',
                  hint: 'หมายเหตุ เช่น จ่ายซัพ / เติมทอน / ค่าน้ำมัน',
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
                spacing: 8,
                children: [
                  Row(
                    spacing: 8,
                    children: [
                      Expanded(child: amount),
                      add,
                    ],
                  ),
                  note,
                ],
              );
            }
            return Row(
              spacing: 8,
              children: [
                SizedBox(width: 150, child: amount),
                Expanded(child: note),
                add,
              ],
            );
          },
        ),
        const SizedBox(height: 10),
        _quickAmounts([100, 200, 500, 1000, 2000], _amountCtl),
        // Cash-out category chips (owner 2026-10-23): a standard
        // note prefix for the monthly "เงินสดออกไปไหน" summary.
        if (_entryType == 'out') ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final c in expenseCategories)
                _quickChip(c, () => _setCategory(c)),
            ],
          ),
        ],
      ],
    ),
  );

  Widget _entriesCard(List<DrawerEntryRow> entries) => AppCard(
    title: 'ประวัติรายการวันนี้',
    padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (entries.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            // Ratified by the owner 2026-10-03 (PR #568): only manual cash in/out entries are listed here, not sales.
            child: Text('ยังไม่มีรายการเงินเข้า/ออก', style: _mutedStyle),
          ),
        for (final e in entries)
          AmountRow(
            e.note?.isNotEmpty ?? false
                ? e.note!
                : e.type == 'out'
                ? 'เงินออก'
                : 'เงินเข้า',
            '${e.type == 'out' ? '−' : '+'}${baht(e.amount)}',
            note: thaiTime(e.createdAt),
          ),
      ],
    ),
  );

  // ── ปิดลิ้นชัก: count the cash, then close ────────────────────────────────
  Widget _countCard(_DrawerData d) {
    // A count exists only once the text is a number — a lone "." (allowed
    // mid-typing) must not read as ฿0 and show a false shortfall.
    final parsedPhys = double.tryParse(_physCtl.text);
    final hasPhys = parsedPhys != null;
    final variance = round2(round2(parsedPhys ?? 0) - d.expectedCash);
    final varColor = _varianceColor(variance);
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => setState(() => _counting = false),
              icon: const Icon(Icons.arrow_back),
              label: const Text('รายการเงิน', style: TextStyle(fontSize: 17)),
            ),
          ),
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 8),
                  const Text(
                    'นับเงินสดจริงได้ ฿',
                    style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
                  ),
                  // The commonest miss: leaving the float out (owner-ratified 2026-10-12).
                  Text(
                    'นับเงินทั้งหมดในลิ้นชัก รวมเงินตั้งต้นด้วย',
                    style: _mutedStyle,
                  ),
                  const SizedBox(height: 10),
                  _moneyBox(
                    _physCtl,
                    TextField(
                      controller: _physCtl,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      inputFormatters: moneyInputFormatters,
                      textAlign: TextAlign.right,
                      style: _bigInput,
                      decoration: _boxed('0'),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  const SizedBox(height: 14),
                  // The variance row's space is reserved before a count is typed,
                  // so it never appears above the close button and pushes it
                  // down under a click aimed at it (the #567 pay-button rule).
                  Visibility(
                    visible: hasPhys,
                    maintainSize: true,
                    maintainAnimation: true,
                    maintainState: true,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          spacing: 8,
                          children: [
                            const Text('ผลต่าง', style: _labelStyle),
                            Expanded(
                              // Fixed: a long sum that shrinks to fit must
                              // not lift the button either.
                              child: Container(
                                height: MediaQuery.textScalerOf(
                                  context,
                                ).scale(36),
                                alignment: Alignment.centerRight,
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    _varianceLabel(variance),
                                    style: TextStyle(
                                      fontSize: 26,
                                      height: 1.35,
                                      fontWeight: FontWeight.w700,
                                      color: varColor,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                        // What the number means for the counter (owner-ratified 2026-10-12).
                        Text(
                          variance == 0
                              ? 'เงินในลิ้นชักตรงกับยอดที่ควรมี'
                              : variance > 0
                              ? 'นับได้มากกว่ายอดที่ควรมี'
                              : 'นับได้น้อยกว่ายอดที่ควรมี — ลองนับใหม่อีกครั้ง',
                          textAlign: TextAlign.right,
                          style: AppType.second.copyWith(color: varColor),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  _closeButton(d, hasPhys: hasPhys),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _closeButton(
    _DrawerData d, {
    required bool hasPhys,
  }) => SyncStatusBuilder(
    builder: (context, status, isDegraded) => StreamBuilder<int>(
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
        final tones = AppTones.of(context);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AppButton(
              label: 'ยืนยันปิดลิ้นชัก',
              busy: _busy,
              big: true,
              onPressed: blocked == null
                  ? () => _handleClose(d.expectedCash)
                  : null,
            ),
            if (blocked != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  blocked,
                  style: TextStyle(
                    fontSize: 16,
                    color: hasPhys ? tones.warning : tones.muted,
                  ),
                ),
              ),
          ],
        );
      },
    ),
  );

  // ── small reusable pieces ──────────────────────────────────────────────
  static const _labelStyle = TextStyle(
    fontSize: 16,
    height: 1.35,
    fontWeight: FontWeight.w600,
  );
  static const _bigInput = TextStyle(fontSize: 30, fontWeight: FontWeight.w700);
  TextStyle get _mutedStyle =>
      TextStyle(fontSize: 16, height: 1.35, color: AppTones.of(context).muted);

  InputDecoration _boxed(String hint) => InputDecoration(
    isDense: true,
    hintText: hint,
    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
  );

  /// [_boxed] with a name that stays while something is typed.
  InputDecoration _labelled(String label, {String? hint}) =>
      _boxed(hint ?? '').copyWith(
        labelText: label,
        floatingLabelBehavior: FloatingLabelBehavior.always,
        // A floating label is drawn at three quarters of its size.
        floatingLabelStyle: const TextStyle(fontSize: 19),
      );

  Widget _quickAmounts(List<int> amounts, TextEditingController into) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final n in amounts)
        _quickChip(baht(n), () => setState(() => into.text = '$n')),
    ],
  );

  Widget _quickChip(String label, VoidCallback onTap) => OutlinedButton(
    onPressed: onTap,
    style: OutlinedButton.styleFrom(
      foregroundColor: Theme.of(context).colorScheme.onSurface,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      textStyle: const TextStyle(
        fontFamily: 'Sarabun',
        fontSize: 16,
        fontWeight: FontWeight.w600,
      ),
    ),
    child: Text(label),
  );
}
