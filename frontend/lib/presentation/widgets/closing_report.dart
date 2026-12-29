// closing_report.dart — End-of-Day Closing Report dialog.
//
// Flutter port of pos/ClosingReport.jsx (the daily closing summary popup):
// revenue KPIs, payment-method breakdown, top items, and a cash-drawer
// discrepancy check (starting cash → expected vs physical → variance) plus a
// thermal print of the report. Thai UI strings are copied verbatim from the
// JSX source for behaviour parity.
//
// Shown as a dialog via [showClosingReport]. It reads sales/returns/credit-
// payments/settings/cash-drawer THROUGH the repo providers (never AppDatabase),
// computes the closing figures locally (mirroring db.js), and prints an 80mm
// receipt with the `printing` package.

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../core/theme/app_tones.dart';
import '../../core/theme/app_type.dart';
import '../../core/utils/dates.dart';
import '../../core/utils/money.dart';
import '../../core/utils/pdf_fonts.dart';
import '../../data/db/database.dart';
import '../../data/repositories/payment_accounts_repository.dart';
import '../../data/repositories/products_repository.dart';
import '../../data/repositories/returns_repository.dart';
import '../../data/repositories/sales_repository.dart';
import '../../data/repositories/settings_repository.dart';
import '../../data/repositories/shifts_repository.dart';
import '../../domain/reports/net_sales.dart';
import 'amount_row.dart';
import 'app_button.dart';
import 'bill_history_notice.dart';
import 'qr_bill_ticklist.dart';

/// Opens the daily Closing Report as a modal dialog.
Future<void> showClosingReport(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (_) => Dialog(
      insetPadding: const EdgeInsets.all(24),
      // iPad keyboard (counted-cash fields): shrink above it at once.
      insetAnimationDuration: Duration.zero,
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 940, maxHeight: 760),
        child: const ClosingReport(),
      ),
    ),
  );
}

/// Aggregated read-model for the closing report (one async load of everything).
class _ClosingData {
  /// The whole day's bills net of the whole day's credit notes — revenue,
  /// bills, payment rows, top items and profit.
  final NetSales net;

  /// The day's five best sellers, by the name the shop reads.
  final List<({String name, int qty, double revenue})> topItems;

  /// The drawer check — [ShiftsRepository.drawerCash], the same number the
  /// cash-drawer screen shows and its cash-out refusal checks (by shift).
  final DrawerCash cash;
  final bool drawerToday;
  final String shopName;
  final String shopNameEN;
  final String? address;
  final String? phone;
  final String? cashierName;

  /// The โอน/QR row split by account ([qrAccountRows]).
  final List<QrAccountRow> qrAccounts;
  const _ClosingData({
    required this.net,
    required this.topItems,
    required this.cash,
    required this.qrAccounts,
    required this.drawerToday,
    required this.shopName,
    required this.shopNameEN,
    required this.address,
    required this.phone,
    required this.cashierName,
  });

  double get drawerCashSales => cash.cashSales;
  double get cashRefundsToday => cash.cashRefunds;
  double get cashCreditPaymentsToday => cash.cashCreditPayments;
  double get drawerStarting => cash.startingCash;
  double get drawerIn => cash.totalIn;
  double get drawerOut => cash.totalOut;
}

/// One line of the โอน/QR breakdown under the closing report's QR row.
typedef QrAccountRow = ({String label, int bills, double net});

/// A bill whose account is no longer in the local cache (deleted).
const qrDeletedAccountLabel =
    'บัญชีที่ลบแล้ว'; // เจ้าของรับรอง 2026-10-10 (contract §5)

/// A โอน/QR bill with no account recorded.
const qrNoAccountLabel =
    'ไม่ระบุบัญชี'; // เจ้าของรับรอง 2026-10-10 (contract §5)

/// [NetSales.qrByAccount] as display rows: the shop's accounts in their own
/// order (by nickname), then every deleted account merged into one
/// [qrDeletedAccountLabel] row, then [qrNoAccountLabel]. Empty when there is
/// no โอน/QR money at all, so the report shows no breakdown.
List<QrAccountRow> qrAccountRows(
  Map<String?, PaymentGroup> byAccount,
  List<PaymentAccountRow> accounts,
) => [for (final g in qrAccountGroups(byAccount, accounts)) g.row];

/// One [qrAccountRows] row and the account ids it sums (null = no account;
/// the deleted row merges every id not in the local cache).
typedef QrAccountGroup = ({QrAccountRow row, Set<String?> accountIds});

/// [qrAccountRows] with each row's account ids — the โอน/QR tick list groups
/// its lines ([NetSales.qrLines]) by these.
List<QrAccountGroup> qrAccountGroups(
  Map<String?, PaymentGroup> byAccount,
  List<PaymentAccountRow> accounts,
) {
  final known = {for (final a in accounts) a.id};
  final groups = <QrAccountGroup>[
    for (final a in accounts)
      if (byAccount[a.id] case final g?)
        (
          row: (label: a.nickname, bills: g.bills, net: g.net),
          accountIds: {a.id},
        ),
  ];
  var deletedBills = 0;
  var deletedNet = 0.0;
  final deletedIds = <String?>{};
  for (final e in byAccount.entries) {
    if (e.key == null || known.contains(e.key)) continue;
    deletedIds.add(e.key);
    deletedBills += e.value.bills;
    deletedNet += e.value.net;
  }
  if (deletedIds.isNotEmpty) {
    groups.add((
      row: (label: qrDeletedAccountLabel, bills: deletedBills, net: deletedNet),
      accountIds: deletedIds,
    ));
  }
  if (byAccount[null] case final g?) {
    groups.add((
      row: (label: qrNoAccountLabel, bills: g.bills, net: g.net),
      accountIds: {null},
    ));
  }
  return groups;
}

/// Disclosure lines for [GrossProfitResult] — verbatim copy of the warning
/// `products_screen.dart`'s `_monthly` already shows under "Margin % เดือนนี้"
/// (reused, not invented, per CONTRACT.md's Thai-string-parity rule).
List<String> costDisclosureLines(GrossProfitResult r) => [
  if (r.estimatedCostLines > 0)
    '${r.estimatedCostLines} รายการคำนวณจากต้นทุนปัจจุบัน ไม่ใช่ ณ วันที่ขาย',
  if (r.unknownCostLines > 0)
    '${r.unknownCostLines} รายการไม่มีข้อมูลต้นทุน (กำไรจะสูงกว่าจริง)',
];

Future<_ClosingData> _loadClosingData(BuildContext context) async {
  final salesRepo = context.read<SalesRepository>();
  final returnsRepo = context.read<ReturnsRepository>();
  final productsRepo = context.read<ProductsRepository>();
  final settingsRepo = context.read<SettingsRepository>();
  final shiftsRepo = context.read<ShiftsRepository>();
  final accountsRepo = context.read<PaymentAccountsRepository>();

  final now = DateTime.now();
  final today = dateKey(now);
  // Only today's bills/returns/credit payments are read (#417) — the same
  // rows the old `dateKey(x) == today` in-memory filters kept.
  final day = dayBounds(now);
  // The drawer check follows the current shift — still open past midnight
  // counts (owner 2026-10-04) — not the calendar day.
  final drawer = currentShiftOf(await shiftsRepo.getCashDrawer(), today);
  final drawerToday = drawer != null;
  final salesAgg = await salesRepo.getSales(from: day.from, to: day.to);
  // The day's credit notes for the whole-day sections (revenue, bills,
  // payment rows, top items, profit).
  final dayReturns = await returnsRepo.getReturns(from: day.from, to: day.to);
  final todaySaleIds = {for (final s in salesAgg) s.sale.id};
  // A credit note today may be for an earlier day's bill: load that bill too,
  // for its lines' costAtSale.
  final originalSales = await salesRepo.getSalesByIds(
    dayReturns
        .map((r) => r.ret.saleId)
        .where((id) => !todaySaleIds.contains(id)),
  );
  final products = await productsRepo.getAll();
  final settings = await settingsRepo.getSettings();
  final accounts = await accountsRepo.getAccounts();

  final lites = toReportLites(
    sales: salesAgg,
    returns: dayReturns,
    products: products,
    originalSales: originalSales,
  );

  // The drawer check is the current shift, counted by shift exactly as the
  // cash-drawer screen counts it (owner 2026-10-03). With no current shift
  // there is no drawer: money taken outside a shift belongs to none. Revenue,
  // the payment breakdown and top items above stay the whole day — DAILY report.
  final cash = drawer != null
      ? await shiftsRepo.drawerCash(drawer)
      : DrawerCash.empty;

  final net = NetSales.of(lites.sales, lites.returns, settings.taxRate);
  // Bills store the English name, empty for a Thai-only part.
  final thaiName = {
    for (final p in products)
      if (p.nameTH.isNotEmpty) p.partNo: p.nameTH,
  };
  return _ClosingData(
    net: net,
    topItems: [
      for (final t in net.topItems.take(5))
        (
          name: thaiName[t.partNo] ?? (t.name.isEmpty ? t.partNo : t.name),
          qty: t.qty,
          revenue: t.revenue,
        ),
    ],
    cash: cash,
    qrAccounts: qrAccountRows(net.qrByAccount, accounts),
    drawerToday: drawerToday,
    shopName: settings.shopName,
    shopNameEN: settings.shopNameEN,
    address: settings.address,
    phone: settings.phone,
    cashierName: settings.cashierName,
  );
}

class ClosingReport extends StatefulWidget {
  const ClosingReport({super.key});

  @override
  State<ClosingReport> createState() => _ClosingReportState();
}

class _ClosingReportState extends State<ClosingReport> {
  final _cashCtl = TextEditingController();
  final _cashierCtl = TextEditingController();
  final _noteCtl = TextEditingController();
  bool _cashierInit = false;
  bool _printed = false;
  bool _busy = false;
  // The tick list page is open (double-tap guard, like the PO `_printing`).
  bool _qrListOpen = false;
  // Created in initState — never inline in build.
  late Future<_ClosingData> _dataFuture;

  @override
  void initState() {
    super.initState();
    _dataFuture = _loadClosingData(context);
  }

  @override
  void dispose() {
    _cashCtl.dispose();
    _cashierCtl.dispose();
    _noteCtl.dispose();
    super.dispose();
  }

  // ── Closing math (ports ClosingReport.jsx, net of credit notes) ─────────
  double _cashExpected(_ClosingData d) => d.cash.expected;

  double _cashActual() => double.tryParse(_cashCtl.text) ?? 0;

  Future<void> _openQrTickList() async {
    if (_qrListOpen) return;
    setState(() => _qrListOpen = true);
    try {
      await showQrTickList(context);
    } finally {
      if (mounted) setState(() => _qrListOpen = false);
    }
  }

  Future<void> _print(_ClosingData d) async {
    setState(() => _busy = true);
    try {
      // Thai glyphs require a Thai-capable font (helvetica has none). Match the
      // receipt_view pattern: bundled Sarabun asset, loaded async (#271 — was
      // PdfGoogleFonts, which fetched over the network).
      final font = await PosPdfFonts.sarabunRegular();
      final fontB = await PosPdfFonts.sarabunBold();
      final doc = _buildPdf(d, font, fontB);
      await Printing.layoutPdf(onLayout: (_) async => doc.save());
      if (mounted) setState(() => _printed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  pw.Document _buildPdf(_ClosingData d, pw.Font font, pw.Font fontB) {
    final doc = pw.Document();
    final now = DateTime.now();
    final totalRevenue = d.net.netRevenue;
    final cash = d.net.cash;
    final qr = d.net.qr;
    final credit = d.net.credit;
    final profitResult = d.net.profit;
    final grossProfit = profitResult.profit;
    final topItems = d.topItems;
    final cashExpected = _cashExpected(d);
    final cashActual = _cashActual();
    final diff = cashActual - cashExpected;
    final cashierName = _cashierCtl.text.isEmpty
        ? 'แคชเชียร์'
        : _cashierCtl.text;
    final note = _noteCtl.text;

    final navy = const PdfColor.fromInt(0xFF0B2444);

    pw.Widget row(String l, String r, {bool big = false}) => pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 1.5),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Text(
            l,
            style: pw.TextStyle(
              fontSize: big ? 11 : 9,
              fontWeight: big ? pw.FontWeight.bold : pw.FontWeight.normal,
            ),
          ),
          pw.Text(
            r,
            style: pw.TextStyle(
              fontSize: big ? 11 : 9,
              fontWeight: big ? pw.FontWeight.bold : pw.FontWeight.normal,
            ),
          ),
        ],
      ),
    );
    pw.Widget divider() => pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 3),
      child: pw.Divider(height: 1, thickness: 0.5),
    );
    pw.Widget sectionTitle(String t) => pw.Padding(
      padding: const pw.EdgeInsets.only(bottom: 2),
      child: pw.Text(
        t.toUpperCase(),
        style: pw.TextStyle(
          fontSize: 8,
          fontWeight: pw.FontWeight.bold,
          color: PdfColors.grey700,
        ),
      ),
    );

    final diffLabel = diff == 0
        ? 'ตรงยอด'
        : diff > 0
        ? 'เงินเกิน +${baht(diff.abs())}'
        : 'เงินขาด −${baht(diff.abs())}';

    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.roll80.copyWith(
          marginTop: 8,
          marginBottom: 8,
          marginLeft: 8,
          marginRight: 8,
        ),
        theme: pw.ThemeData.withFont(base: font, bold: fontB),
        build: (context) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            pw.Center(
              child: pw.Text(
                d.shopName,
                style: pw.TextStyle(
                  fontSize: 16,
                  fontWeight: pw.FontWeight.bold,
                  color: navy,
                ),
              ),
            ),
            pw.Center(
              child: pw.Text(
                '${d.shopNameEN} · ${d.address ?? ''}',
                style: const pw.TextStyle(
                  fontSize: 8,
                  color: PdfColors.grey700,
                ),
              ),
            ),
            if ((d.phone ?? '').isNotEmpty)
              pw.Center(
                child: pw.Text(
                  d.phone!,
                  style: const pw.TextStyle(
                    fontSize: 8,
                    color: PdfColors.grey700,
                  ),
                ),
              ),
            pw.SizedBox(height: 6),
            pw.Container(
              color: navy,
              padding: const pw.EdgeInsets.all(4),
              child: pw.Center(
                child: pw.Text(
                  'สรุปยอดประจำวัน · Daily Closing',
                  style: pw.TextStyle(
                    fontSize: 11,
                    fontWeight: pw.FontWeight.bold,
                    color: PdfColors.white,
                  ),
                ),
              ),
            ),
            pw.SizedBox(height: 6),
            row('วันที่', _thaiDateLong(now)),
            row('ปิดร้านเวลา', '${_hhmm(now)} น.'),
            row('แคชเชียร์', cashierName),
            divider(),
            row('รายได้รวม', baht(totalRevenue)),
            row('จำนวนบิล', '${d.net.billCount}'),
            row('เฉลี่ย/บิล', baht(d.net.avgPerBill.round())),
            row('กำไรประมาณ', baht(grossProfit.round())),
            for (final line in costDisclosureLines(profitResult))
              pw.Text(
                line,
                style: const pw.TextStyle(
                  fontSize: 7,
                  color: PdfColors.orange800,
                ),
              ),
            divider(),
            sectionTitle('แบ่งตามวิธีชำระเงิน'),
            row('เงินสด (${cash.bills} บิล)', baht(cash.net)),
            row('โอน/QR (${qr.bills} บิล)', baht(qr.net)),
            for (final a in d.qrAccounts)
              row('    · ${a.label} (${a.bills} บิล)', baht(a.net)),
            row('เครดิตช่าง (${credit.bills} บิล)', baht(credit.net)),
            row('รวมทั้งหมด', baht(totalRevenue), big: true),
            divider(),
            sectionTitle('ตรวจนับเงินสดในลิ้นชัก'),
            if (d.drawerToday) ...[
              row('เงินตั้งต้น', baht(d.drawerStarting)),
              row('+ ยอดขายเงินสด', baht(d.drawerCashSales)),
              if (d.cashCreditPaymentsToday > 0)
                row(
                  '+ รับชำระเครดิต (เงินสด)',
                  baht(d.cashCreditPaymentsToday),
                ),
              if (d.cashRefundsToday > 0)
                row('− คืนเงินสด', baht(d.cashRefundsToday)),
              if (d.drawerIn > 0)
                row('+ เงินเพิ่มระหว่างวัน', baht(d.drawerIn)),
              if (d.drawerOut > 0)
                row('− เงินออกระหว่างวัน', baht(d.drawerOut)),
            ],
            row('ยอดเงินสดที่ควรมี', baht(cashExpected)),
            row('นับจริงได้', baht(cashActual)),
            pw.Container(
              margin: const pw.EdgeInsets.symmetric(vertical: 4),
              padding: const pw.EdgeInsets.all(5),
              color: diff == 0
                  ? const PdfColor.fromInt(0xFFE8F5E9)
                  : diff > 0
                  ? const PdfColor.fromInt(0xFFFFF3E0)
                  : const PdfColor.fromInt(0xFFFCE4E4),
              child: pw.Center(
                child: pw.Text(
                  diffLabel,
                  style: pw.TextStyle(
                    fontSize: 11,
                    fontWeight: pw.FontWeight.bold,
                    color: diff == 0
                        ? const PdfColor.fromInt(0xFF2E7D12)
                        : diff > 0
                        ? const PdfColor.fromInt(0xFFE65100)
                        : const PdfColor.fromInt(0xFFC0392B),
                  ),
                ),
              ),
            ),
            divider(),
            sectionTitle('สินค้าขายดีวันนี้ Top ${topItems.length}'),
            if (topItems.isEmpty)
              pw.Center(
                child: pw.Text(
                  'ยังไม่มียอดขายวันนี้',
                  style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey),
                ),
              ),
            for (var i = 0; i < topItems.length; i++)
              row(
                '${i + 1}. ${topItems[i].name}',
                '${baht(topItems[i].revenue)} (${topItems[i].qty} ชิ้น)',
              ),
            divider(),
            if (note.isNotEmpty) ...[
              sectionTitle('หมายเหตุ'),
              pw.Text(note, style: const pw.TextStyle(fontSize: 9)),
              divider(),
            ],
            pw.SizedBox(height: 24),
            pw.Center(
              child: pw.Text(
                'ลายมือชื่อแคชเชียร์ / Cashier Signature',
                style: const pw.TextStyle(
                  fontSize: 8,
                  color: PdfColors.grey700,
                ),
              ),
            ),
            pw.SizedBox(height: 20),
            pw.Center(
              child: pw.Text(
                'ลายมือชื่อผู้จัดการ / Manager Signature',
                style: const pw.TextStyle(
                  fontSize: 8,
                  color: PdfColors.grey700,
                ),
              ),
            ),
            pw.SizedBox(height: 8),
            pw.Center(
              child: pw.Text(
                'พิมพ์เมื่อ ${_thaiDateLong(now)} ${_hhmm(now)} · ${d.shopNameEN}',
                style: const pw.TextStyle(fontSize: 7, color: PdfColors.grey),
              ),
            ),
          ],
        ),
      ),
    );
    return doc;
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    return Column(
      children: [
        _Header(
          title: 'สรุปยอดปิดร้าน',
          subtitle: '${_thaiDateLong(now)} · ปิดเวลา ${_hhmm(now)} น.',
          onClose: () => Navigator.of(context).pop(),
        ),
        BillHistoryNotice(
          current: true,
          onUpdated: () => setState(() {
            _dataFuture = _loadClosingData(context);
          }),
        ),
        Expanded(
          child: FutureBuilder<_ClosingData>(
            future: _dataFuture,
            builder: (context, snap) {
              if (snap.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snap.hasError) {
                return Center(child: Text('เกิดข้อผิดพลาด: ${snap.error}'));
              }
              final d = snap.data!;
              if (!_cashierInit) {
                _cashierCtl.text = d.cashierName ?? 'แคชเชียร์';
                _cashierInit = true;
              }
              return _body(context, d);
            },
          ),
        ),
      ],
    );
  }

  Widget _body(BuildContext context, _ClosingData d) {
    final totalRevenue = d.net.netRevenue;
    final cash = d.net.cash;
    final qr = d.net.qr;
    final credit = d.net.credit;
    final profitResult = d.net.profit;
    final grossProfit = profitResult.profit;
    final profitDisclosure = costDisclosureLines(profitResult);
    final topItems = d.topItems;
    final cashExpected = _cashExpected(d);
    final cashActual = _cashActual();
    final diff = cashActual - cashExpected;
    final statColor = diff == 0
        ? AppTones.of(context).success
        : diff > 0
        ? AppTones.of(context).warning
        : AppTones.of(context).danger;
    final statLabel = diff == 0
        ? 'ตรงยอด'
        : diff > 0
        ? 'เงินเกิน +${baht(diff.abs())}'
        : 'เงินขาด −${baht(diff.abs())}';

    final tones = AppTones.of(context);

    // Two scrollable panes. Side-by-side on a wide dialog; stacked vertically on
    // a narrow (phone) dialog so neither the summary nor the fixed-width cash
    // form is crushed — the old fixed 320px right pane + Expanded left overflowed
    // below ~720px (reachable on phones via Cash Drawer's สรุปยอดปิดร้าน).
    final Widget summary = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          spacing: 16,
          children: [
            _kpi('รายได้รวม', baht(totalRevenue)),
            _kpi('กำไรประมาณ', baht(grossProfit.round())),
          ],
        ),
        if (profitDisclosure.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              profitDisclosure.join('\n'),
              style: AppType.second.copyWith(color: tones.warning),
            ),
          ),
        const SizedBox(height: 8),
        AmountRow('จำนวนบิล', '${d.net.billCount} บิล'),
        AmountRow('เฉลี่ย/บิล', baht(d.net.avgPerBill.round())),
        const SizedBox(height: 24),
        const _SectionTitle('วิธีชำระเงิน'),
        AmountRow('เงินสด (${cash.bills} บิล)', baht(cash.net)),
        AmountRow('โอน/QR (${qr.bills} บิล)', baht(qr.net)),
        for (final a in d.qrAccounts)
          Padding(
            padding: const EdgeInsets.only(left: 20),
            child: AmountRow('· ${a.label} (${a.bills} บิล)', baht(a.net)),
          ),
        // Pain point 1a: the bills behind these rows, to tick against the bank
        // app (any day — so shown even with no โอน/QR today). `agent ร่าง`.
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _qrListOpen ? null : _openQrTickList,
            icon: const Icon(Icons.print_outlined, size: 18),
            label: const Text('พิมพ์รายการ โอน/QR'),
          ),
        ),
        AmountRow('เครดิตช่าง (${credit.bills} บิล)', baht(credit.net)),
        AmountRow('รวมทั้งหมด', baht(totalRevenue), total: true),
        const SizedBox(height: 24),
        const _SectionTitle('สินค้าขายดีวันนี้'),
        if (topItems.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              'ยังไม่มีรายการวันนี้',
              style: TextStyle(fontSize: 16, color: tones.muted),
            ),
          ),
        for (final (i, item) in topItems.indexed)
          AmountRow(
            '${i + 1}. ${item.name}',
            baht(item.revenue),
            note: '${item.qty} ชิ้น',
          ),
      ],
    );

    final Widget cashForm = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _SectionTitle('ตรวจนับเงินสดในลิ้นชัก'),
        if (d.drawerToday) ...[
          if (d.drawerStarting > 0)
            AmountRow('เงินตั้งต้น', baht(d.drawerStarting)),
          if (d.drawerCashSales > 0)
            AmountRow('+ ยอดขายเงินสด', baht(d.drawerCashSales)),
          if (d.cashCreditPaymentsToday > 0)
            AmountRow(
              '+ รับชำระเครดิต (เงินสด)',
              baht(d.cashCreditPaymentsToday),
            ),
          if (d.cashRefundsToday > 0)
            AmountRow('− คืนเงินสด', baht(d.cashRefundsToday)),
          if (d.drawerIn > 0)
            AmountRow('+ เงินเพิ่มระหว่างวัน', baht(d.drawerIn)),
          if (d.drawerOut > 0)
            AmountRow('− เงินออกระหว่างวัน', baht(d.drawerOut)),
        ] else
          // ฿0 below with no shift read as "the drawer is empty" (owner-ratified 2026-10-12).
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              'ยังไม่ได้เปิดกะ — ไม่มีเงินในลิ้นชักให้ตรวจนับ',
              style: TextStyle(fontSize: 16, color: tones.muted),
            ),
          ),
        AmountRow('ยอดเงินสดที่ควรมี', baht(cashExpected), total: true),
        const SizedBox(height: 12),
        const _FieldLabel('นับเงินสดจริงได้ ฿'),
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(
            'นับเงินทั้งหมดในลิ้นชัก รวมเงินตั้งต้นด้วย',
            style: AppType.second.copyWith(color: tones.muted),
          ),
        ),
        TextField(
          controller: _cashCtl,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          textAlign: TextAlign.right,
          style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
          decoration: _boxed('0'),
          onChanged: (_) => setState(() {}),
        ),
        // Only once the text is a number: a lone "." read as ฿0 and showed a
        // false shortfall (the cash-drawer screen's hasPhys rule).
        if (double.tryParse(_cashCtl.text) != null)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Row(
              spacing: 8,
              children: [
                const Text('ผลต่าง', style: AppType.name),
                Expanded(
                  child: Text(
                    statLabel,
                    textAlign: TextAlign.right,
                    style: AppType.amount.copyWith(color: statColor),
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 20),
        const _FieldLabel('ชื่อแคชเชียร์'),
        TextField(controller: _cashierCtl, decoration: _boxed(null)),
        const SizedBox(height: 14),
        const _FieldLabel('หมายเหตุ (ถ้ามี)'),
        TextField(
          controller: _noteCtl,
          maxLines: 3,
          decoration: _boxed('เช่น มีสินค้าเสียหาย, ปัญหาระบบ…'),
        ),
        const SizedBox(height: 16),
        AppButton(
          label: 'พิมพ์รายงานปิดร้าน',
          icon: Icons.print_outlined,
          busy: _busy,
          big: true,
          onPressed: () => _print(d),
        ),
        if (_printed)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'ส่งรายงานไปยังหน้าต่างพิมพ์แล้ว',
              textAlign: TextAlign.center,
              style: AppType.second.copyWith(color: tones.success),
            ),
          ),
      ],
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 720) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(20),
                  child: summary,
                ),
              ),
              const VerticalDivider(width: 1),
              SizedBox(
                width: 380,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(20),
                  child: cashForm,
                ),
              ),
            ],
          );
        }
        // Narrow (phone): stack the two panes in a single scroll view.
        return SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              summary,
              const SizedBox(height: 24),
              const Divider(height: 1),
              const SizedBox(height: 24),
              cashForm,
            ],
          ),
        );
      },
    );
  }

  Widget _kpi(String label, String value) => Expanded(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(fontSize: 16, color: AppTones.of(context).muted),
        ),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            value,
            style: const TextStyle(
              fontSize: 34,
              height: 1.35,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    ),
  );

  InputDecoration _boxed(String? hint) => InputDecoration(
    isDense: true,
    hintText: hint,
    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
  );
}

class _SectionTitle extends StatelessWidget {
  final String title;
  const _SectionTitle(this.title);
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Text(title, style: AppType.name),
  );
}

class _FieldLabel extends StatelessWidget {
  final String text;
  const _FieldLabel(this.text);
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 5),
    child: Text(
      text,
      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
    ),
  );
}

class _Header extends StatelessWidget {
  final String title;
  final String subtitle;
  final VoidCallback onClose;
  const _Header({
    required this.title,
    required this.subtitle,
    required this.onClose,
  });
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 14, 8, 10),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: theme.dividerColor)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  subtitle,
                  style: AppType.second.copyWith(
                    color: AppTones.of(context).muted,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'ปิด',
            onPressed: onClose,
            icon: const Icon(Icons.close),
          ),
        ],
      ),
    );
  }
}

// ── small date/time helpers (long Thai date used on header + print) ──────────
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
