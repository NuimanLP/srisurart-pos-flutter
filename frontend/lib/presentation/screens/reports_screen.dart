// ReportsScreen — Sales Dashboard. Port of pos/ReportsScreen.jsx.
//
// The two biggest numbers are net revenue and estimated gross profit (the
// closing report's figure, with its cost warnings). Net revenue = counted sales in range MINUS credit notes (returns) in
// range — the closing report's rule (`domain/reports/net_sales.dart`): a
// manual void is dropped, an auto-void stays and its credit note subtracts.
// Bills, avg/bill (net ÷ bills, like the server's avgTicket), items and top
// products by net qty use the same set. Also revenue by category, recent
// sales, low-stock alert — with a today/7-day/month/all range
// selector. Data pulled through salesRepoProvider.getSales +
// returnsRepoProvider.getReturns (bounded to the selected range at the query,
// #417) + productsRepoProvider.getAll.

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../core/theme/app_tones.dart';
import '../../core/theme/app_type.dart';
import '../../core/utils/dates.dart';
import '../../core/utils/money.dart';
import '../../data/db/database.dart';
import '../../data/repositories/products_repository.dart';
import '../../data/repositories/returns_repository.dart';
import '../../data/repositories/sales_repository.dart';
import '../../data/repositories/settings_repository.dart';
import '../../domain/models/aggregates.dart';
import '../../domain/reports/net_sales.dart'
    show NetSales, ReturnLite, toReportLites;
import '../repositories/repository_providers.dart';
import '../widgets/app_button.dart';
import '../widgets/app_card.dart';
import '../widgets/bill_history_notice.dart';
import '../widgets/category_label.dart';
import '../widgets/closing_report.dart' show costDisclosureLines;
import '../widgets/empty_state.dart';
import '../widgets/loading_view.dart';
import '../widgets/page_controls.dart';
import '../widgets/sale_photo_strip.dart';
import '../widgets/status_chip.dart';
import '../widgets/stock_block.dart';
import '../widgets/thai_format.dart';

enum ReportRange { today, week, month, all }

/// Query bounds for [range] ([from] inclusive, [to] exclusive; null = open).
/// Selects exactly the rows the JS `inRange(iso)` bucketed: today = this
/// calendar day; week = from midnight 7 days ago with NO upper bound (the JS
/// never capped it, so future-dated rows count); month = this calendar month;
/// all = everything.
({DateTime? from, DateTime? to}) reportRangeBounds(
  ReportRange range,
  DateTime now,
) {
  switch (range) {
    case ReportRange.today:
      final d = dayBounds(now);
      return (from: d.from, to: d.to);
    case ReportRange.week:
      final weekAgo = DateTime(
        now.year,
        now.month,
        now.day,
      ).subtract(const Duration(days: 7));
      return (from: weekAgo, to: null);
    case ReportRange.month:
      return (
        from: DateTime(now.year, now.month, 1),
        to: DateTime(now.year, now.month + 1, 1),
      );
    case ReportRange.all:
      return (from: null, to: null);
  }
}

/// Revenue per category over [sales]' lines: product matched by partNo →
/// category, else its zone, else อื่นๆ (first catalogue match wins, like the
/// original linear scan). The lookup map is built once, not per line.
///
/// [returns] (the period's credit notes, from `toReportLites`) subtract each
/// returned line's qty × price from the category of its product — the same
/// per-line rule as [NetSales.topItems] and the server's `byCategory`
/// (`return_events`) — so a fully returned bill leaves no revenue behind.
/// A category whose net is 0 drops out (the server's `HAVING`).
Map<String, double> revenueByCategory(
  List<SaleWithItems> sales,
  List<ProductRow> products, {
  List<ReturnLite> returns = const [],
}) {
  final byPartNo = <String, ProductRow>{};
  for (final p in products) {
    byPartNo.putIfAbsent(p.partNo, () => p);
  }
  final zoneMap = <String, double>{};
  void add(String? partNo, int qty, double price, int sign) {
    final p = byPartNo[partNo];
    final z = (p?.category.isNotEmpty ?? false)
        ? p!.category
        : (p?.zone ?? 'อื่นๆ');
    zoneMap[z] = (zoneMap[z] ?? 0) + sign * qty * price;
  }

  for (final t in sales) {
    for (final item in t.items) {
      add(item.partNo, item.qty, item.price, 1);
    }
  }
  for (final r in returns) {
    for (final i in r.items) {
      add(i.partNo, i.qty, i.price, -1);
    }
  }
  zoneMap.removeWhere((_, v) => v.abs() < 0.005);
  return zoneMap;
}

/// Bundled data the reports screen needs in one async pass. [sales] and
/// [returns] are already limited to the selected range.
class _ReportsData {
  final List<SaleWithItems> sales;
  final List<ReturnWithItems> returns;

  /// Bills outside the range that [returns] refer to: their lines hold the
  /// cost at sale.
  final List<SaleWithItems> originalSales;
  final List<ProductRow> products;
  final List<String> categories;
  final double taxRate;
  const _ReportsData({
    required this.sales,
    required this.returns,
    required this.originalSales,
    required this.products,
    required this.categories,
    required this.taxRate,
  });
}

class ReportsScreen extends StatefulWidget {
  const ReportsScreen({super.key});

  @override
  State<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends State<ReportsScreen> {
  ReportRange _range = ReportRange.today;
  // Created in initState — never inline in build — so it doesn't refetch on
  // every rebuild (e.g. every range-selector tap).
  late Future<_ReportsData> _dataFuture;

  @override
  void initState() {
    super.initState();
    _dataFuture = _loadData(_range);
  }

  Future<_ReportsData> _loadData(ReportRange range) async {
    final salesRepo = context.read<SalesRepository>();
    final returnsRepo = context.read<ReturnsRepository>();
    final productsRepo = context.read<ProductsRepository>();
    final settingsRepo = context.read<SettingsRepository>();

    final bounds = reportRangeBounds(range, DateTime.now());
    final sales = await salesRepo.getSales(from: bounds.from, to: bounds.to);
    final returns = await returnsRepo.getReturns(
      from: bounds.from,
      to: bounds.to,
    );
    final inRange = {for (final s in sales) s.sale.id};
    return _ReportsData(
      sales: sales,
      returns: returns,
      originalSales: await salesRepo.getSalesByIds(
        returns.map((r) => r.ret.saleId).where((id) => !inRange.contains(id)),
      ),
      products: await productsRepo.getAll(),
      categories: await productsRepo.getCachedCategories(),
      taxRate: (await settingsRepo.getSettings()).taxRate,
    );
  }

  @override
  Widget build(BuildContext context) {
    // The range bar stays put while a new range loads — only the body below
    // it waits — so a tap never blanks the whole page.
    return Scaffold(
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageControls(
            actions: [
              for (final (range, label) in _ranges)
                PageChip(
                  selected: range == _range,
                  onTap: () => setState(() {
                    _range = range;
                    _dataFuture = _loadData(range);
                  }),
                  child: Text(label),
                ),
            ],
          ),
          BillHistoryNotice(
            period: _range,
            onUpdated: () => setState(() {
              _dataFuture = _loadData(_range);
            }),
          ),
          Expanded(
            child: FutureBuilder<_ReportsData>(
              future: _dataFuture,
              builder: (context, snap) {
                if (snap.connectionState != ConnectionState.done) {
                  return const LoadingView();
                }
                if (snap.hasError) {
                  return EmptyState(
                    icon: Icons.error_outline,
                    message: 'เกิดข้อผิดพลาด: ${snap.error}',
                    action: AppButton.secondary(
                      label: 'ลองใหม่อีกครั้ง',
                      icon: Icons.refresh,
                      onPressed: () => setState(() {
                        _dataFuture = _loadData(_range);
                      }),
                    ),
                  );
                }
                return _ReportsView(data: snap.data!, range: _range);
              },
            ),
          ),
        ],
      ),
    );
  }
}

const _ranges = [
  (ReportRange.today, 'วันนี้'),
  (ReportRange.week, '7 วัน'),
  (ReportRange.month, 'เดือนนี้'),
  (ReportRange.all, 'ทั้งหมด'),
];

/// The dates the selected range covers, from the same [reportRangeBounds]
/// the query uses — display only. Numeric (`thaiDateSlash`): it needs no
/// intl locale data, so the page renders even before any is loaded.
String _periodLabel(ReportRange range, DateTime now) {
  final b = reportRangeBounds(range, now);
  return switch (range) {
    ReportRange.today => thaiDateSlash(b.from!),
    // owner-ratified 2026-10-12
    ReportRange.week => '${thaiDateSlash(b.from!)} – วันนี้',
    ReportRange.month =>
      '${thaiDateSlash(b.from!)} – '
          '${thaiDateSlash(b.to!.subtract(const Duration(days: 1)))}',
    // owner-ratified 2026-10-12
    ReportRange.all => 'ทุกรายการที่บันทึกไว้',
  };
}

class _ReportsView extends StatelessWidget {
  final _ReportsData data;
  final ReportRange range;
  const _ReportsView({required this.data, required this.range});

  @override
  Widget build(BuildContext context) {
    // Rows arrive already bounded to [range] by the repository query. Every
    // range reaches up to now, as [countedSales] needs.
    final lites = toReportLites(
      sales: data.sales,
      returns: data.returns,
      products: data.products,
      originalSales: data.originalSales,
    );
    // The closing report's rule ([NetSales]): manual voids dropped, auto-voids
    // kept with their credit notes subtracted.
    final net = NetSales.of(lites.sales, lites.returns, data.taxRate);
    final countedIds = {for (final s in net.counted) s.id};
    final counted = data.sales
        .where((s) => countedIds.contains(s.sale.id))
        .toList();

    // Top products by net qty sold (keyed by partNo, like the JS).
    final top = ([
      ...net.topItems,
    ]..sort((a, b) => b.qty - a.qty)).take(8).toList();
    // Bills store the English name; the shop reads the Thai one.
    final thaiName = {
      for (final p in data.products)
        if (p.nameTH.isNotEmpty) p.partNo: p.nameTH,
    };

    // Recent transactions (getSales is newest-first) — every bill, voids too.
    final recent = data.sales.take(10).toList();

    // Category revenue (match product by partNo → category/zone, else อื่นๆ)
    // over the counted bills, net of the period's credit notes.
    final zones = revenueByCategory(
      counted,
      data.products,
      returns: lites.returns,
    ).entries.toList()..sort((a, b) => b.value.compareTo(a.value));

    final lowStock = data.products.where((p) => p.stock <= p.minStock).toList();

    final lists = [
      _ReportCard(
        title: 'สินค้าขายดี',
        empty: 'ยังไม่มีข้อมูลการขาย',
        children: [
          for (final (i, t) in top.indexed)
            _ReportRow(
              leading: Text('${i + 1}', style: AppType.name),
              name: thaiName[t.partNo] ?? t.name,
              below: [Text(t.partNo, style: AppType.partNo)],
              amount: baht(t.revenue),
              amountNote: '${t.qty} ชิ้น',
            ),
        ],
      ),
      _ReportCard(
        title: 'รายการล่าสุด',
        empty: 'ยังไม่มีรายการ',
        children: [for (final s in recent) _recentRow(context, s)],
      ),
    ];
    final sides = [
      _ReportCard(
        title: 'รายได้ตามประเภท',
        empty: 'ยังไม่มีข้อมูล',
        children: [
          for (final z in zones)
            _CategoryBar(
              // The colour is a category's; อื่นๆ and an old zone are none.
              data.categories.contains(z.key)
                  ? CategoryLabel(z.key, data.categories, maxLines: 1)
                  : Text(
                      z.key,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
              z.value,
              of: zones.first.value,
            ),
        ],
      ),
      if (lowStock.isNotEmpty)
        _ReportCard(
          title: 'สต็อกต่ำ (${lowStock.length})',
          children: [
            for (final p in lowStock.take(5))
              _ReportRow(
                leading: SizedBox(height: 49, child: StockBlock(p)),
                name: p.nameTH.isNotEmpty ? p.nameTH : p.name,
                below: [Text(p.partNo, style: AppType.partNo)],
              ),
          ],
        ),
    ];

    Widget stack(List<Widget> cards) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: cards,
    );
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
        child: stack([
          _figures(context, net),
          if (box.maxWidth >= 900)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 10,
              children: [
                Expanded(flex: 3, child: stack(lists)),
                Expanded(flex: 2, child: stack(sides)),
              ],
            )
          else
            stack([...lists, ...sides]),
        ]),
      ),
    );
  }

  // ── The period in numbers ─────────────────────────────────────────────────
  Widget _figures(BuildContext context, NetSales net) {
    final tones = AppTones.of(context);
    final sold = net.counted.fold<double>(0, (s, t) => s + t.total);
    final refunds = data.returns.fold<double>(
      0,
      (s, r) => s + r.ret.refundTotal,
    );
    final warnings = costDisclosureLines(net.profit);
    final note = AppType.second.copyWith(color: tones.muted);
    return AppCard(
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
      child: LayoutBuilder(
        key: const Key('reports-kpis'),
        builder: (context, box) {
          // Two seven-digit sums side by side on a phone.
          final size = box.maxWidth < 500 ? 32.0 : 42.0;
          final big = [
            _Figure(
              'รายได้สุทธิ',
              baht(net.netRevenue),
              size: size,
              below: [
                Text(_periodLabel(range, DateTime.now()), style: note),
                if (refunds > 0)
                  Text('ขาย ${baht(sold)} − คืน ${baht(refunds)}', style: note),
              ],
            ),
            _Figure(
              'กำไรประมาณ',
              baht(net.profit.profit.round()),
              size: size,
              below: [
                for (final w in warnings)
                  Text(w, style: AppType.second.copyWith(color: tones.warning)),
              ],
            ),
          ];
          final small = [
            _Figure('จำนวนบิล', thaiInt(net.billCount)),
            _Figure('ยอดเฉลี่ย/บิล', baht(net.avgPerBill.round())),
            _Figure('ชิ้นสินค้าที่ขาย', thaiInt(net.netItems)),
          ];
          Widget row(List<Widget> figures) => Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 14,
            children: [for (final f in figures) Expanded(child: f)],
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: [
              if (box.maxWidth >= 900)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 14,
                  children: [
                    Expanded(flex: 3, child: row(big)),
                    Expanded(flex: 2, child: row(small)),
                  ],
                )
              else ...[
                row(big),
                row(small),
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _recentRow(BuildContext context, SaleWithItems sale) {
    final s = sale.sale;
    // Photo evidence (API build only): tap opens the minimal bill sheet.
    final hasPhotos = salePhotosRepositoryOf(context) != null;
    return InkWell(
      onTap: !hasPhotos
          ? null
          : () => showSaleBillSheet(
              context,
              saleId: s.id,
              receiptNo: s.receiptNo,
              date: s.date,
              paymentMethod: s.paymentMethod,
              totalText: baht(s.total),
            ),
      child: _ReportRow(
        name: s.receiptNo,
        below: [
          Text(thaiDateTime(s.date)),
          Text(s.paymentMethod),
          Text('${sale.items.length} รายการ'),
          // A voided bill (manual, or auto-voided by a full return)
          // must not read like a live sale.
          if (s.voided) StatusChip.of('voided'),
        ],
        amount: baht(s.total),
      ),
    );
  }
}

/// A number under its name.
class _Figure extends StatelessWidget {
  final String label;
  final String value;
  final double size;
  final List<Widget> below;
  const _Figure(
    this.label,
    this.value, {
    this.size = 26,
    this.below = const [],
  });

  @override
  Widget build(BuildContext context) => Column(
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
          style: TextStyle(
            fontSize: size,
            height: 1.35,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      ...below,
    ],
  );
}

/// A sheet of rows with a line between them.
class _ReportCard extends StatelessWidget {
  final String title;

  /// Said when there are no rows.
  final String empty;
  final List<Widget> children;
  const _ReportCard({
    required this.title,
    this.empty = '',
    required this.children,
  });

  @override
  Widget build(BuildContext context) => AppCard(
    title: title,
    padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (children.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(
              empty,
              style: TextStyle(fontSize: 16, color: AppTones.of(context).muted),
            ),
          ),
        for (final (i, c) in children.indexed) ...[
          if (i > 0) const Divider(height: 1),
          c,
        ],
      ],
    ),
  );
}

class _ReportRow extends StatelessWidget {
  final Widget? leading;
  final String name;
  final List<Widget> below;
  final String? amount;
  final String? amountNote;
  const _ReportRow({
    this.leading,
    required this.name,
    required this.below,
    this.amount,
    this.amountNote,
  });

  @override
  Widget build(BuildContext context) {
    final muted = AppType.second.copyWith(color: AppTones.of(context).muted);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        spacing: 12,
        children: [
          if (leading != null)
            ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 20),
              child: leading,
            ),
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppType.name,
                ),
                // Wrap: a long payment method drops to its own line on a
                // phone instead of overflowing (#477).
                DefaultTextStyle.merge(
                  style: muted,
                  child: Wrap(
                    spacing: 12,
                    runSpacing: 2,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: below,
                  ),
                ),
              ],
            ),
          ),
          if (amount != null)
            // A bounded share of the row; the amount shrinks to fit, never
            // cut: a million-baht bill read "฿1,234,56…" (#477).
            Expanded(
              flex: 2,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(amount!, style: AppType.amount),
                  ),
                  if (amountNote != null) Text(amountNote!, style: muted),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// A category's revenue over a bar as long as its share of the largest one's.
class _CategoryBar extends StatelessWidget {
  final Widget label;
  final double value;
  final double of;
  const _CategoryBar(this.label, this.value, {required this.of});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 10),
    child: Column(
      spacing: 6,
      children: [
        Row(
          spacing: 12,
          children: [
            Expanded(
              child: DefaultTextStyle.merge(
                style: const TextStyle(fontSize: 16, height: 1.35),
                child: label,
              ),
            ),
            Text(baht(value), style: AppType.name),
          ],
        ),
        ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: LinearProgressIndicator(
            value: of <= 0 ? 0 : (value / of).clamp(0, 1),
            minHeight: 6,
            color: Theme.of(context).colorScheme.primary,
            backgroundColor: AppTones.of(context).quiet,
          ),
        ),
      ],
    ),
  );
}
