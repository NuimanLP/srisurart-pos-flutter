// receipt_view.dart — 58mm thermal receipt (port of pos/Receipt.jsx).
//
// Renders the #receipt-paper equivalent: a narrow (226px) monospace paper with
// shop header, receipt meta, item lines, totals, points, footer. A modal dialog
// (showReceiptDialog) wraps it with พิมพ์ใบเสร็จ / ปิด actions and prints via the
// `printing` package (Printing.layoutPdf) using a PDF rebuild of the same layout.
//
// Behaviour parity with Receipt.jsx:
//  • When a mechanic is set, the receipt shows ONLY the mechanic-quoted prices
//    (item.price already reflects the override); shop price is hidden.
//  • Credit sales (เครดิตช่าง) show "ค้างชำระ (เครดิตช่าง)" instead of paid/change.
//  • Points line only when a customer is attached.
//  • All money via baht(); divider is '- ' * 20 like the JS.

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../core/theme/app_colors.dart';
import '../../core/utils/money.dart';
import '../../core/utils/pdf_fonts.dart';
import '../../data/db/database.dart';
import '../../data/repositories/sale_photos_repository.dart';
import '../../domain/models/aggregates.dart';
import '../repositories/repository_providers.dart';
import 'sale_photo_sheet.dart';
import '../../data/sync/sync_facade.dart';
import 'sync_status_builder.dart';
import 'thai_format.dart';

/// One line on the receipt. Mirrors the JS sale.items[i] fields the receipt reads.
class ReceiptLine {
  final String name;
  final String? nameTH;
  final String? partNo;
  final int qty;
  final double price;
  const ReceiptLine({
    required this.name,
    this.nameTH,
    this.partNo,
    required this.qty,
    required this.price,
  });
}

/// All the data the receipt needs. Built by the checkout flow right after
/// saveSale (the persisted SaleRow plus the cart lines + payment context that
/// the SaleRow doesn't carry, e.g. cashReceived / change / customer points).
class ReceiptData {
  final SaleRow sale;
  final List<ReceiptLine> items;
  final SettingsRowData settings;
  final String? customerName;
  final int? customerPoints;
  final double cashReceived;
  final double change;

  /// Printed again from a stored bill, not straight after the sale: no "sale
  /// done" banner or photo button, the paper says สำเนา, and what the bill does
  /// not store (cash received, change, cashier, points balance) is left out.
  final bool isCopy;

  /// Goods on this bill have come back since; only read on a copy.
  final bool hasReturns;

  const ReceiptData({
    required this.sale,
    required this.items,
    required this.settings,
    this.customerName,
    this.customerPoints,
    required this.cashReceived,
    required this.change,
  }) : isCopy = false,
       hasReturns = false;

  /// The receipt of a stored bill, with the prices and names it was sold under.
  ReceiptData.copy(
    SaleWithItems bill, {
    required this.settings,
    this.hasReturns = false,
  }) : sale = bill.sale,
       items = [
         for (final it in bill.items)
           ReceiptLine(
             name: it.name,
             nameTH: it.nameTH,
             partNo: it.partNo,
             qty: it.qty,
             price: it.price,
           ),
       ],
       customerName = _filled(bill.sale.customerName)
           ? bill.sale.customerName
           : null,
       customerPoints = null,
       cashReceived = 0,
       change = 0,
       isCopy = true;

  /// What the top of a copy says; empty on the original.
  // agent ร่าง — owner approval
  List<String> get copyMarks => [
    if (isCopy) '*** สำเนา ***',
    if (isCopy && sale.voided)
      '*** บิลนี้ยกเลิกแล้ว ***'
    else if (isCopy && hasReturns)
      '*** มีการคืนสินค้าแล้ว ***',
  ];

  /// The cash the customer handed over is not stored, so a copy of a cash bill
  /// names the method without an amount.
  String get paidText => isCopy && sale.paymentMethod == 'เงินสด'
      ? ''
      : baht(cashReceived != 0 ? cashReceived : sale.total);

  /// Null = no line. Not stored on the bill, so never on a copy.
  String? get cashier => isCopy || !_filled(settings.cashierName)
      ? null
      : settings.cashierName!.trim();

  int get pointsEarned =>
      isCopy ? sale.pointsGranted : (sale.total / 10).floor();
}

/// True when an optional labelled value has something to print (null/blank → hide the line).
bool _filled(String? v) => (v ?? '').trim().isNotEmpty;

const _divider = '- - - - - - - - - - - - - - - - - - - - ';

/// Shows the receipt modal. Returns when the user closes it.
Future<void> showReceiptDialog(BuildContext context, ReceiptData data) {
  return showDialog<void>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.7),
    builder: (ctx) => Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(16),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!data.isCopy) ...[
              _SaleDoneBanner(data: data),
              const SizedBox(height: 12),
              // Focused on open: Enter / Space closes the receipt and the next
              // sale can start straight from the keyboard.
              _wide(
                FilledButton(
                  key: const Key('receipt-next-sale'),
                  autofocus: true,
                  onPressed: () => Navigator.of(ctx).pop(),
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.orange,
                    foregroundColor: Colors.white,
                    minimumSize: const Size(double.infinity, 60),
                    textStyle: Theme.of(ctx).textTheme.labelLarge!.copyWith(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  child: const Text(nextSaleLabel),
                ),
              ),
              const SizedBox(height: 12),
              _PhotoEvidenceButton(data: data),
            ],
            ReceiptView(data: data),
          ],
        ),
      ),
    ),
  );
}

/// The way on after a sale; print and photo stay under it, quieter.
const nextSaleLabel = 'บิลต่อไป'; // agent ร่าง — owner approval

Widget _wide(Widget child) => ConstrainedBox(
  constraints: const BoxConstraints(maxWidth: 360),
  child: child,
);

final _quietButton = OutlinedButton.styleFrom(
  foregroundColor: Colors.white,
  backgroundColor: AppColors.navyMid,
  side: const BorderSide(color: Color(0x26FFFFFF)),
  minimumSize: const Size(0, 48),
);

/// The first thing the clerk needs after a sale, readable at arm's length:
/// the change to hand back (cash), else that the sale went through.
class _SaleDoneBanner extends StatelessWidget {
  const _SaleDoneBanner({required this.data});

  final ReceiptData data;

  @override
  Widget build(BuildContext context) {
    final hasChange = data.change > 0;
    return Container(
      key: const Key('receipt-sale-done'),
      constraints: const BoxConstraints(maxWidth: 360),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      decoration: BoxDecoration(
        color: AppColors.success,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.check_circle, color: Colors.white, size: 32),
          const SizedBox(width: 12),
          Flexible(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 'ขายสำเร็จ': owner-ratified 2026-10-12
                Text(
                  hasChange ? 'เงินทอน' : 'ขายสำเร็จ',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    baht(hasChange ? data.change : data.sale.total),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 34,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 'ถ่ายรูปหลักฐานสินค้า' (owner's wording) under the banner: opens the photo
/// sheet (10_SALE_PHOTO_EVIDENCE.md §2.1). API build only — no repository, no
/// button. Disabled, with the reason beneath, while the app is Degraded or this
/// bill's `sale.create` is still in the outbox (the server does not have it yet).
class _PhotoEvidenceButton extends StatefulWidget {
  const _PhotoEvidenceButton({required this.data});

  final ReceiptData data;

  @override
  State<_PhotoEvidenceButton> createState() => _PhotoEvidenceButtonState();
}

class _PhotoEvidenceButtonState extends State<_PhotoEvidenceButton> {
  // agent ร่าง
  static const _offlineReason =
      'ต้องเชื่อมต่ออินเทอร์เน็ตจึงจะถ่ายรูปหลักฐานได้';
  static const _queuedReason =
      'บิลนี้ยังไม่ถึงเซิร์ฟเวอร์ — ถ่ายรูปหลักฐานไม่ได้';
  static const _lookupFailedReason =
      'ตรวจสถานะบิลไม่ได้ กดอีกครั้งเพื่อลองใหม่';
  static const _savedLabel = 'บันทึกรูปแล้ว';

  SalePhotosRepository? _repo;
  bool _saved = false;

  /// Whether this bill's sale.create is still in the outbox: null until the
  /// first lookup answers. Kept in state — never re-created in build — and
  /// refreshed only when the sync status really changes.
  bool? _queued;
  bool _lookupFailed = false;
  SyncStatus? _lastStatus;

  @override
  void initState() {
    super.initState();
    _repo = salePhotosRepositoryOf(context);
    _refresh();
  }

  Future<void> _refresh() async {
    final repo = _repo;
    if (repo == null) return;
    try {
      final queued = await repo.hasPendingSaleCreate(widget.data.sale.id);
      if (!mounted) return;
      setState(() {
        _queued = queued;
        _lookupFailed = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _lookupFailed = true;
      });
    }
  }

  Future<void> _press() async {
    final repo = _repo;
    if (repo == null) return;
    if (_lookupFailed) {
      await _refresh();
      if (_lookupFailed || _queued == true || !mounted) return;
    }
    final sale = widget.data.sale;
    final saved = await showSalePhotoSheet(
      context,
      repo: repo,
      saleId: sale.id,
      receiptNo: sale.receiptNo,
    );
    if (saved && mounted) {
      setState(() {
        _saved = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_repo == null) return const SizedBox.shrink();
    return SyncStatusBuilder(
      builder: (context, status, isDegraded) {
        final last = _lastStatus;
        _lastStatus = status;
        if (last != null && last != status) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _refresh();
          });
        }
        final queued = _queued == true;
        final ready =
            !isDegraded && !queued && (_queued != null || _lookupFailed);
        final reason = isDegraded
            ? _offlineReason
            : queued
            ? _queuedReason
            : (_lookupFailed ? _lookupFailedReason : null);
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_saved)
                  const Row(
                    key: Key('receipt-photos-saved'),
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.check_circle,
                        color: AppColors.successLight,
                        size: 20,
                      ),
                      SizedBox(width: 6),
                      Text(_savedLabel, style: TextStyle(color: Colors.white)),
                    ],
                  )
                else
                  OutlinedButton.icon(
                    key: const Key('receipt-photo-evidence'),
                    onPressed: ready ? _press : null,
                    icon: const Icon(Icons.photo_camera_outlined, size: 18),
                    label: const Text('ถ่ายรูปหลักฐานสินค้า'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      backgroundColor: AppColors.navyMid,
                      disabledForegroundColor: Colors.white54,
                      side: const BorderSide(color: Color(0x26FFFFFF)),
                      minimumSize: const Size(double.infinity, 48),
                    ),
                  ),
                if (reason != null && !_saved)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      reason,
                      key: const Key('receipt-photo-reason'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12,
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
}

class ReceiptView extends StatelessWidget {
  final ReceiptData data;
  const ReceiptView({super.key, required this.data});

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (!data.isCopy)
          _wide(
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () => _print(context),
                icon: const Icon(Icons.print_outlined, size: 18),
                label: const Text('พิมพ์ใบเสร็จ'),
                style: _quietButton,
              ),
            ),
          )
        else
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              FilledButton.icon(
                onPressed: () => _print(context),
                icon: const Icon(Icons.print, size: 18),
                label: const Text('พิมพ์ใบเสร็จ'),
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.orange,
                  foregroundColor: Colors.white,
                  minimumSize: const Size(0, 48),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                autofocus: true,
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close, size: 18),
                label: const Text('ปิด'),
                style: _quietButton,
              ),
            ],
          ),
        const SizedBox(height: 12),
        ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.8,
          ),
          child: SingleChildScrollView(child: _paper()),
        ),
      ],
    );
  }

  Widget _paper() {
    final s = data.settings;
    final sale = data.sale;
    final isMechanicSale = sale.mechanicId != null;
    final isCredit = sale.paymentMethod == 'เครดิตช่าง';

    const mono = TextStyle(
      fontFamily: 'monospace',
      // Last, the app's own: the others have no Thai, and a till that reaches
      // only its server cannot fetch a font that has.
      fontFamilyFallback: ['Courier New', 'Courier', 'Sarabun'],
      fontSize: 11,
      color: Color(0xFF111111),
      height: 1.5,
    );

    Widget row(String l, String r, {bool bold = false, double size = 11}) {
      final st = mono.copyWith(
        fontSize: size,
        fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
      );
      return Padding(
        padding: const EdgeInsets.only(bottom: 2),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Flexible(child: Text(l, style: st)),
            const SizedBox(width: 8),
            Text(r, style: st),
          ],
        ),
      );
    }

    Widget divider() => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Text(
        _divider,
        style: mono.copyWith(fontSize: 9, color: const Color(0xFF999999)),
      ),
    );

    Widget center(String t, {double size = 10, FontWeight? w, Color? c}) =>
        Text(
          t,
          textAlign: TextAlign.center,
          style: mono.copyWith(
            fontSize: size,
            fontWeight: w,
            color: c ?? const Color(0xFF555555),
          ),
        );

    return Container(
      width: 226,
      color: Colors.white,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header
          center(
            s.shopName,
            size: 14,
            w: FontWeight.w700,
            c: const Color(0xFF111111),
          ),
          center(s.shopNameEN, size: 11, c: const Color(0xFF111111)),
          if ((s.address ?? '').isNotEmpty) center(s.address!),
          if (_filled(s.phone)) center('โทร ${s.phone!.trim()}'),
          divider(),

          for (final mark in data.copyMarks)
            center(
              mark,
              size: 12,
              w: FontWeight.w700,
              c: const Color(0xFF111111),
            ),

          // Receipt info
          row('เลขที่', sale.receiptNo),
          row('วันที่', thaiDateTimeSlash(sale.date)),
          if (data.cashier != null) row('แคชเชียร์', data.cashier!),
          if (data.customerName != null) row('ลูกค้า', data.customerName!),
          if (isMechanicSale) row('ช่าง', sale.mechanicName ?? ''),
          divider(),

          // Items
          for (final it in data.items) ...[
            Text(
              it.name,
              style: mono.copyWith(fontSize: 11, fontWeight: FontWeight.w700),
            ),
            Text(
              '${it.nameTH ?? ''} [${it.partNo ?? ''}]',
              style: mono.copyWith(fontSize: 9, color: const Color(0xFF777777)),
            ),
            row('${it.qty} x ${baht(it.price)}', baht(it.qty * it.price)),
            const SizedBox(height: 2),
          ],
          divider(),

          // Totals
          row('ยอดรวม', baht(sale.subtotal)),
          if (sale.discount > 0) row('ส่วนลด', '-${baht(sale.discount)}'),
          Container(
            margin: const EdgeInsets.symmetric(vertical: 3),
            padding: const EdgeInsets.symmetric(vertical: 3),
            decoration: const BoxDecoration(
              border: Border(
                top: BorderSide(color: Color(0xFFCCCCCC)),
                bottom: BorderSide(color: Color(0xFFCCCCCC)),
              ),
            ),
            child: row('รวมทั้งสิ้น', baht(sale.total), bold: true, size: 13),
          ),
          if (isCredit)
            row('ค้างชำระ (เครดิตช่าง)', baht(sale.total))
          else ...[
            row('ชำระ (${sale.paymentMethod})', data.paidText),
            if (data.change > 0) row('เงินทอน', baht(data.change)),
          ],
          divider(),

          // Points
          if (data.customerName != null) ...[
            center('แต้มสะสม +${data.pointsEarned} แต้ม'),
            if (!data.isCopy) center('รวม ${data.customerPoints ?? 0} แต้ม'),
            divider(),
          ],

          // Footer
          center('ขอบคุณที่ใช้บริการ'),
          center('Thank you for your purchase'),
          center('พาร์ทครบ ช่างไว้ใจ'),
        ],
      ),
    );
  }

  Future<void> _print(BuildContext context) async {
    await Printing.layoutPdf(onLayout: (format) => _buildPdf(format));
  }

  Future<Uint8List> _buildPdf(PdfPageFormat _) async {
    final s = data.settings;
    final sale = data.sale;
    final isMechanicSale = sale.mechanicId != null;
    final isCredit = sale.paymentMethod == 'เครดิตช่าง';
    final font = await PosPdfFonts.sarabunRegular();
    final fontB = await PosPdfFonts.sarabunBold();

    final doc = pw.Document();
    final base = pw.TextStyle(font: font, fontSize: 8);
    final baseB = pw.TextStyle(font: fontB, fontSize: 8);

    pw.Widget row(String l, String r, {bool bold = false, double size = 8}) {
      final st = (bold ? baseB : base).copyWith(fontSize: size);
      return pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Expanded(child: pw.Text(l, style: st)),
          pw.SizedBox(width: 6),
          pw.Text(r, style: st),
        ],
      );
    }

    pw.Widget divider() => pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 2),
      child: pw.Text(
        '-' * 40,
        style: base.copyWith(fontSize: 6, color: PdfColors.grey600),
      ),
    );

    pw.Widget center(String t, {double size = 7, bool bold = false}) =>
        pw.Center(
          child: pw.Text(
            t,
            textAlign: pw.TextAlign.center,
            style: (bold ? baseB : base).copyWith(
              fontSize: size,
              color: PdfColors.grey800,
            ),
          ),
        );

    doc.addPage(
      pw.Page(
        pageFormat: const PdfPageFormat(
          58 * PdfPageFormat.mm,
          double.infinity,
          marginAll: 4 * PdfPageFormat.mm,
        ),
        build: (ctx) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            center(s.shopName, size: 11, bold: true),
            center(s.shopNameEN, size: 8),
            if ((s.address ?? '').isNotEmpty) center(s.address!),
            if (_filled(s.phone)) center('โทร ${s.phone!.trim()}'),
            divider(),
            for (final mark in data.copyMarks)
              center(mark, size: 9, bold: true),
            row('เลขที่', sale.receiptNo),
            row('วันที่', thaiDateTimeSlash(sale.date)),
            if (data.cashier != null) row('แคชเชียร์', data.cashier!),
            if (data.customerName != null) row('ลูกค้า', data.customerName!),
            if (isMechanicSale) row('ช่าง', sale.mechanicName ?? ''),
            divider(),
            for (final it in data.items) ...[
              pw.Text(it.name, style: baseB),
              pw.Text(
                '${it.nameTH ?? ''} [${it.partNo ?? ''}]',
                style: base.copyWith(fontSize: 6, color: PdfColors.grey700),
              ),
              row('${it.qty} x ${baht(it.price)}', baht(it.qty * it.price)),
              pw.SizedBox(height: 2),
            ],
            divider(),
            row('ยอดรวม', baht(sale.subtotal)),
            if (sale.discount > 0) row('ส่วนลด', '-${baht(sale.discount)}'),
            pw.Container(
              margin: const pw.EdgeInsets.symmetric(vertical: 2),
              padding: const pw.EdgeInsets.symmetric(vertical: 2),
              decoration: const pw.BoxDecoration(
                border: pw.Border(
                  top: pw.BorderSide(color: PdfColors.grey400),
                  bottom: pw.BorderSide(color: PdfColors.grey400),
                ),
              ),
              child: row('รวมทั้งสิ้น', baht(sale.total), bold: true, size: 10),
            ),
            if (isCredit)
              row('ค้างชำระ (เครดิตช่าง)', baht(sale.total))
            else ...[
              row('ชำระ (${sale.paymentMethod})', data.paidText),
              if (data.change > 0) row('เงินทอน', baht(data.change)),
            ],
            divider(),
            if (data.customerName != null) ...[
              center('แต้มสะสม +${data.pointsEarned} แต้ม'),
              if (!data.isCopy) center('รวม ${data.customerPoints ?? 0} แต้ม'),
              divider(),
            ],
            center('ขอบคุณที่ใช้บริการ'),
            center('Thank you for your purchase'),
            center('พาร์ทครบ ช่างไว้ใจ'),
          ],
        ),
      ),
    );
    return doc.save();
  }
}
