// low_stock_alert.dart — once-per-session low-stock alert (port of
// pos/LowStockAlert.jsx).
//
// JS behaviour parity:
//  • Lists OUT-of-stock (stock == 0) then LOW (0 < stock <= minStock) products,
//    each row showing how many are left, the name, the part number and the
//    minimum, with a per-row "handled" toggle (○ / ✓).
//  • A running "ยังมี N รายการที่ยังไม่ได้จัดการ" counter in the footer (or
//    "✓ จัดการทุกรายการแล้ว" once every row is ticked).
//  • A "🖨 พิมพ์ใบสั่งซื้อ" action that emits the same 80mm supplier order list
//    as the JS print popup (out-of-stock then low-stock sections, name + partNo
//    + stock/min), via the `printing` package.
//  • Shown once per app session — controlled by [lowStockShownThisSession], a
//    module-level flag the host screen checks (mirrors the JS
//    sessionStorage `sa_lowstock_dismissed` once-per-session rule, NOT per day).
//  • Provides a "ไปหน้าสั่งซื้อ" action (navigates to /purchase-orders).

import 'package:flutter/material.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tones.dart';
import '../../core/theme/app_type.dart';
import '../../core/utils/pdf_fonts.dart';
import '../../data/db/database.dart';
import 'checkout_cart_line.dart' show englishNameUnder, thaiNameFirst;
import 'stock_block.dart';
import 'thai_format.dart';

/// Session flag: true once the alert has been shown/dismissed this app run.
/// The checkout screen flips this so the banner appears at most once per session.
bool lowStockShownThisSession = false;

enum StockLevel { out, low, ok }

/// THE stock-level rule (owner 2026-10-12): out = nothing (or less) left,
/// low = at or under its minimum, else ok. Every "what needs reordering" view
/// uses it — the low-stock banner, the Stock tab, the Suppliers tab and the
/// create-PO dialog — so their counts always agree.
StockLevel stockLevel(ProductRow p) => p.stock <= 0
    ? StockLevel.out
    : p.stock <= p.minStock
    ? StockLevel.low
    : StockLevel.ok;

/// Splits products into out-of-stock and low-stock buckets ([stockLevel]).
({List<ProductRow> out, List<ProductRow> low}) lowStockBuckets(
  List<ProductRow> products,
) {
  final out = products.where((p) => stockLevel(p) == StockLevel.out).toList();
  final low = products.where((p) => stockLevel(p) == StockLevel.low).toList();
  return (out: out, low: low);
}

class LowStockBanner extends StatefulWidget {
  final List<ProductRow> outOfStock;
  final List<ProductRow> lowStock;
  final VoidCallback onClose;
  final VoidCallback onOrder;

  const LowStockBanner({
    super.key,
    required this.outOfStock,
    required this.lowStock,
    required this.onClose,
    required this.onOrder,
  });

  @override
  State<LowStockBanner> createState() => _LowStockBannerState();
}

class _LowStockBannerState extends State<LowStockBanner> {
  /// Part numbers ticked as handled (the JS `dismissed` array).
  final _done = <String>{};

  /// One slim line with both counts; ดูรายการ opens the list, ปิด dismisses the
  /// alert for this session.
  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.fromLTRB(14, 0, 12, 12),
    padding: const EdgeInsets.only(left: 14),
    decoration: BoxDecoration(
      color: AppColors.low,
      borderRadius: BorderRadius.circular(8),
    ),
    child: TextButtonTheme(
      data: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: AppColors.onLow,
        ).merge(TextButtonTheme.of(context).style),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              _counts,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: AppColors.onLow,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          TextButton(onPressed: _openList, child: const Text('ดูรายการ')),
          TextButton(onPressed: widget.onClose, child: const Text('ปิด')),
        ],
      ),
    ),
  );

  String get _counts =>
      'พบ ${widget.outOfStock.length} รายการหมด + '
      '${widget.lowStock.length} รายการต่ำกว่าขั้นต่ำ';

  Future<void> _openList() async {
    final order = await showDialog<bool>(
      context: context,
      builder: (_) => _LowStockDialog(
        outOfStock: widget.outOfStock,
        lowStock: widget.lowStock,
        done: _done,
      ),
    );
    if (order != true || !mounted) return;
    widget.onOrder();
    widget.onClose();
  }
}

class _LowStockDialog extends StatefulWidget {
  const _LowStockDialog({
    required this.outOfStock,
    required this.lowStock,
    required this.done,
  });

  final List<ProductRow> outOfStock;
  final List<ProductRow> lowStock;

  /// The banner's: the ticks stay when the list is closed and opened again.
  final Set<String> done;

  @override
  State<_LowStockDialog> createState() => _LowStockDialogState();
}

class _LowStockDialogState extends State<_LowStockDialog> {
  bool _busy = false;
  bool _printed = false;

  // ── 80mm supplier-order print (ports LowStockAlert.jsx handlePrint) ────────
  Future<void> _print() async {
    setState(() => _busy = true);
    try {
      final font = await PosPdfFonts.sarabunRegular();
      final fontB = await PosPdfFonts.sarabunBold();
      final doc = _buildPdf(font, fontB);
      await Printing.layoutPdf(onLayout: (_) async => doc.save());
      if (mounted) setState(() => _printed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  pw.Document _buildPdf(pw.Font font, pw.Font fontB) {
    final doc = pw.Document();
    final now = DateTime.now();

    pw.Widget sectionTitle(String t) => pw.Padding(
      padding: const pw.EdgeInsets.only(top: 6, bottom: 2),
      child: pw.Text(
        t,
        style: pw.TextStyle(
          fontSize: 8,
          fontWeight: pw.FontWeight.bold,
          color: PdfColors.grey700,
        ),
      ),
    );

    pw.Widget row(ProductRow p, {required bool isOut}) {
      final color = isOut
          ? const PdfColor.fromInt(0xFFC0392B)
          : const PdfColor.fromInt(0xFFD4820A);
      return pw.Container(
        decoration: const pw.BoxDecoration(
          border: pw.Border(
            bottom: pw.BorderSide(width: 0.5, color: PdfColors.grey300),
          ),
        ),
        padding: const pw.EdgeInsets.symmetric(vertical: 2),
        child: pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Expanded(
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text(
                    p.name,
                    style: pw.TextStyle(fontSize: 9, color: color),
                  ),
                  pw.Text(
                    p.partNo,
                    style: const pw.TextStyle(
                      fontSize: 7,
                      color: PdfColor.fromInt(0xFFE8601C),
                    ),
                  ),
                ],
              ),
            ),
            pw.SizedBox(
              width: 22,
              child: pw.Text(
                '${p.stock}',
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(
                  fontSize: 9,
                  fontWeight: pw.FontWeight.bold,
                  color: const PdfColor.fromInt(0xFFC0392B),
                ),
              ),
            ),
            pw.SizedBox(
              width: 24,
              child: pw.Text(
                '/${p.minStock}',
                textAlign: pw.TextAlign.center,
                style: const pw.TextStyle(
                  fontSize: 9,
                  color: PdfColors.grey700,
                ),
              ),
            ),
          ],
        ),
      );
    }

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
            pw.Container(
              decoration: const pw.BoxDecoration(
                border: pw.Border(
                  bottom: pw.BorderSide(width: 2, color: _navyPdf),
                ),
              ),
              padding: const pw.EdgeInsets.only(bottom: 4),
              child: pw.Center(
                child: pw.Text(
                  'แจ้งเตือนสต็อกต่ำ',
                  style: pw.TextStyle(
                    fontSize: 14,
                    fontWeight: pw.FontWeight.bold,
                    color: _navyPdf,
                  ),
                ),
              ),
            ),
            pw.SizedBox(height: 4),
            pw.Center(
              child: pw.Text(
                'Low Stock Alert · ${thaiDateTime(now)} · ศรีสุราษฎร์เจริญยนต์',
                textAlign: pw.TextAlign.center,
                style: const pw.TextStyle(
                  fontSize: 7,
                  color: PdfColors.grey700,
                ),
              ),
            ),
            if (widget.outOfStock.isNotEmpty) ...[
              sectionTitle('หมดสต็อก (${widget.outOfStock.length} รายการ)'),
              for (final p in widget.outOfStock) row(p, isOut: true),
            ],
            if (widget.lowStock.isNotEmpty) ...[
              sectionTitle('สต็อกต่ำ (${widget.lowStock.length} รายการ)'),
              for (final p in widget.lowStock) row(p, isOut: false),
            ],
            pw.SizedBox(height: 10),
            pw.Center(
              child: pw.Text(
                'พิมพ์เพื่อส่งซัพพลายเออร์ · Print for supplier order',
                style: const pw.TextStyle(fontSize: 7, color: PdfColors.grey),
              ),
            ),
          ],
        ),
      ),
    );
    return doc;
  }

  static const PdfColor _navyPdf = PdfColor.fromInt(0xFF0B2444);

  @override
  Widget build(BuildContext context) {
    final items = [...widget.outOfStock, ...widget.lowStock];
    final visible = items.where((p) => !widget.done.contains(p.partNo)).length;
    return AlertDialog(
      title: const Text('แจ้งเตือนสต็อก'),
      content: SizedBox(
        width: 620,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              visible > 0
                  ? 'ยังมี $visible รายการที่ยังไม่ได้จัดการ'
                  : (_printed
                        ? 'ส่งใบสั่งซื้อไปยังหน้าต่างพิมพ์แล้ว'
                        : 'จัดการทุกรายการแล้ว'),
              style: TextStyle(color: AppTones.of(context).muted),
            ),
            const SizedBox(height: 8),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: items.length,
                itemBuilder: (context, i) => _row(context, items[i]),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('ปิด'),
        ),
        OutlinedButton(
          onPressed: _busy ? null : _print,
          child: const Text('พิมพ์ใบสั่งซื้อ'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('ไปหน้าสั่งซื้อ'),
        ),
      ],
    );
  }

  Widget _row(BuildContext context, ProductRow p) {
    final muted = AppTones.of(context).muted;
    final done = widget.done.contains(p.partNo);
    return Opacity(
      opacity: done ? 0.4 : 1,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            SizedBox(height: 52, child: StockBlock(p)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(thaiNameFirst(p.nameTH, p.name), style: AppType.name),
                  if (englishNameUnder(p.nameTH, p.name) case final english?)
                    Text(english, style: AppType.second.copyWith(color: muted)),
                  Text(p.partNo, style: AppType.partNo.copyWith(color: muted)),
                  Text(
                    'ขั้นต่ำ ${p.minStock}', // agent ร่าง — owner approval
                    style: AppType.second.copyWith(color: muted),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'ทำเครื่องหมายว่าจัดการแล้ว',
              onPressed: () => setState(
                () => done
                    ? widget.done.remove(p.partNo)
                    : widget.done.add(p.partNo),
              ),
              icon: Icon(
                done ? Icons.check_circle : Icons.circle_outlined,
                color: done ? AppTones.of(context).success : muted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
