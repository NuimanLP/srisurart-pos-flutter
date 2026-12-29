// QuotesScreen — ใบเสนอราคา (Quotes Manager).
//
// Flutter port of QuotesManager (pos/Quote.jsx). One page (ListPage): search by
// quote-no or customer name, status filter (ทั้งหมด / ยังใช้ได้ / หมดอายุ /
// แปลงแล้ว), CSV export (csvSafe) and ล้างเก่า (purge old). A row has ขาย (convert);
// tapping it opens the quote beside the table with every action: convert, view
// (the A4 quotation, QuoteA4View, with its own print/convert), edit, duplicate,
// delete.
//
// Quotes NEVER touch stock — all reads/writes go through QuotesRepository.
// Convert/edit hand the quote to the checkout cart via PendingQuoteCubit then
// navigate to `/` (see that cubit's note).

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';

import '../../core/network/server_error_resolver.dart';
import '../../core/router/app_router.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tones.dart';
import '../../core/theme/app_type.dart';
import '../../core/utils/csv_safe.dart';
import '../../core/utils/file_export.dart';
import '../../core/utils/money.dart';
import '../../data/db/database.dart';
import '../../data/repositories/quotes_repository.dart';
import '../../data/repositories/settings_repository.dart';
import '../../domain/models/aggregates.dart';
import '../blocs/pending_quote_cubit.dart';
import '../widgets/app_button.dart';
import '../widgets/confirm_dialog.dart';
import '../widgets/empty_state.dart';
import '../widgets/instant_keyboard_inset.dart';
import '../widgets/lazy_data_table.dart';
import '../widgets/list_page.dart';
import '../widgets/loading_view.dart';
import '../widgets/not_loaded.dart';
import '../widgets/page_controls.dart';
import '../widgets/quote_a4_view.dart';
import '../widgets/search_field.dart';
import '../widgets/status_chip.dart';
import '../widgets/sync_status_builder.dart';
import '../widgets/thai_format.dart';

enum _QuoteFilter {
  all('ทั้งหมด'),
  open('ยังใช้ได้'),
  expired('หมดอายุ'),
  converted('แปลงแล้ว');

  const _QuoteFilter(this.label);
  final String label;
}

String _customerOf(QuoteRow q) =>
    (q.customerName ?? '').isNotEmpty ? q.customerName! : 'ลูกค้าทั่วไป';

/// Neither sold nor out of date.
bool _canSell(QuoteRow q) => !q.isConverted && !q.isExpired;

class QuotesScreen extends StatefulWidget {
  const QuotesScreen({super.key});

  @override
  State<QuotesScreen> createState() => _QuotesScreenState();
}

class _QuotesScreenState extends State<QuotesScreen> {
  _QuoteFilter _filter = _QuoteFilter.all;
  final _search = TextEditingController();
  String? _selectedId;
  // Created in initState/_refresh — never inline in build.
  late Future<List<QuoteWithItems>> _quotesFuture;

  @override
  void initState() {
    super.initState();
    _quotesFuture = context.read<QuotesRepository>().getQuotes();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _refresh() => setState(() {
    _quotesFuture = context.read<QuotesRepository>().getQuotes();
  });

  // ── filtering (mirrors JSX `filtered`) ──
  static bool _inFilter(QuoteRow q, _QuoteFilter filter) {
    final expired = q.isExpired;
    final converted = q.isConverted;
    if (filter == _QuoteFilter.open && (converted || expired)) return false;
    if (filter == _QuoteFilter.expired && (converted || !expired)) {
      return false;
    }
    if (filter == _QuoteFilter.converted && !converted) return false;
    return true;
  }

  List<QuoteWithItems> _applyFilter(List<QuoteWithItems> all) {
    final s = _search.text.trim().toLowerCase();
    return all.where((qi) {
      final q = qi.quote;
      if (!_inFilter(q, _filter)) return false;
      if (s.isEmpty) return true;
      return q.quoteNo.toLowerCase().contains(s) ||
          (q.customerName ?? '').toLowerCase().contains(s);
    }).toList();
  }

  // ── row actions ──
  Future<void> _handleDelete(QuoteRow q) async {
    if (context.isDegraded) {
      _snack('ระบบอยู่ในสถานะออฟไลน์ ไม่สามารถลบใบเสนอราคาได้');
      return;
    }
    final repo = context.read<QuotesRepository>();
    final ok = await showConfirm(
      context,
      'ลบใบเสนอราคา',
      'ลบใบเสนอราคา ${q.quoteNo} ?',
      danger: true,
    );
    if (!ok) return;
    try {
      await repo.deleteQuote(q.id);
    } catch (e) {
      _snackError(e);
      return;
    }
    _refresh();
  }

  Future<void> _handleDuplicate(QuoteRow q) async {
    if (context.isDegraded) {
      _snack('ระบบอยู่ในสถานะออฟไลน์ ไม่สามารถทำซ้ำใบเสนอราคาได้');
      return;
    }
    final repo = context.read<QuotesRepository>();
    try {
      final dup = await repo.duplicateQuote(q.id);
      if (dup != null) _refresh();
    } catch (e) {
      _snackError(e);
    }
  }

  Future<void> _handleEdit(QuoteWithItems qi) async {
    if (context.isDegraded) {
      _snack('ระบบอยู่ในสถานะออฟไลน์ ไม่สามารถแก้ไขใบเสนอราคาได้');
      return;
    }
    final q = qi.quote;
    if (q.isConverted) {
      _snack('ใบนี้แปลงเป็นการขายแล้ว แก้ไขไม่ได้');
      return;
    }
    final repo = context.read<QuotesRepository>();
    final ok = await showConfirm(
      context,
      'แก้ไขใบเสนอราคา',
      'แก้ไข ${q.quoteNo} ? ระบบจะลบใบเดิมและรอให้บันทึกใหม่หลังแก้ไข',
    );
    if (!ok) return;
    try {
      await repo.deleteQuote(q.id);
    } catch (e) {
      _snackError(e);
      return;
    }
    _loadToCart(qi);
  }

  Future<void> _handleConvert(QuoteWithItems qi) async {
    if (context.isDegraded) {
      _snack('ระบบอยู่ในสถานะออฟไลน์ ไม่สามารถแปลงใบเสนอราคาได้');
      return;
    }
    final q = qi.quote;
    final ok = await showConfirm(
      context,
      'แปลงเป็นการขาย',
      'แปลง ${q.quoteNo} เป็นการขาย? ระบบจะใส่รายการนี้กลับเข้าตะกร้า',
    );
    if (!ok) return;
    // #27 (owner, 2026-10-03, option (ข)): nothing is written here. The quote
    // stays open until the cart is actually sold — checkout sends its id with
    // the bill, and the bill marks it converted in the same transaction. The
    // cashier may edit the cart first; it still converts this quote.
    _loadToCart(qi, forSale: true);
  }

  /// Hand the quote to checkout (pending-cart cubit) and navigate home.
  void _loadToCart(QuoteWithItems qi, {bool forSale = false}) {
    context.read<PendingQuoteCubit>().set(qi, forSale: forSale);
    if (mounted) context.go(AppRoutes.checkout);
  }

  Future<void> _handlePurgeOld() async {
    if (context.isDegraded) {
      _snack('ระบบอยู่ในสถานะออฟไลน์ ไม่สามารถล้างใบเสนอราคาได้');
      return;
    }
    final repo = context.read<QuotesRepository>();
    final days = await _promptDays();
    if (days == null || days < 1) return;
    final int n;
    try {
      n = await repo.purgeOldQuotes(olderThanDays: days);
    } catch (e) {
      _snackError(e);
      return;
    }
    _refresh();
    _snack(n > 0 ? 'ลบ $n ใบเสนอราคา' : 'ไม่มีรายการที่ตรงตามเงื่อนไข');
  }

  Future<int?> _promptDays() async {
    final controller = TextEditingController(text: '90');
    return showDialog<int>(
      context: context,
      // iPad keyboard: scroll the field into view above it.
      builder: (ctx) => InstantKeyboardInset(child: AlertDialog(
        scrollable: true,
        title: const Text('ล้างรายการเก่า'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('ลบใบเสนอราคาที่หมดอายุ/แปลงแล้วเกินกี่วัน?'),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              keyboardType: TextInputType.number,
              autofocus: true,
              decoration: const InputDecoration(suffixText: 'วัน'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('ยกเลิก'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(ctx).pop(int.tryParse(controller.text.trim())),
            child: const Text('ตกลง'),
          ),
        ],
      )),
    );
  }

  // ── CSV export (parity with JSX handleExportCSV: csvSafe + BOM) ──
  Future<void> _handleExportCSV(List<QuoteWithItems> all) async {
    if (all.isEmpty) {
      _snack('ไม่มีข้อมูล');
      return;
    }
    final rows = <List<Object?>>[
      [
        'Quote No',
        'Date',
        'Valid Until',
        'Status',
        'Customer',
        'Mechanic',
        'Items',
        'Subtotal',
        'Discount',
        'Total',
        'Cashier',
      ],
    ];
    for (final qi in all) {
      final q = qi.quote;
      final expired = q.isExpired;
      final status = q.isConverted
          ? 'converted'
          : (expired ? 'expired' : 'open');
      rows.add([
        q.quoteNo,
        _isoDate(q.date),
        _isoDate(q.validUntil),
        status,
        q.customerName ?? '',
        '',
        qi.items.length,
        q.subtotal ?? 0,
        q.discount ?? 0,
        q.total ?? 0,
        '',
      ]);
    }
    final csv = rows
        .map((r) {
          return r
              .map((v) {
                final s = csvSafe(v);
                return RegExp('[",\n]').hasMatch(s)
                    ? '"${s.replaceAll('"', '""')}"'
                    : s;
              })
              .join(',');
        })
        .join('\n');

    try {
      final fileName = 'quotes_${_isoDate(DateTime.now())}.csv';
      // Prefix the UTF-8 BOM exactly like the JS Blob (﻿).
      final path = await exportTextFile(filename: fileName, content: '﻿$csv');
      _snack(path != null ? 'บันทึกไฟล์: $path' : 'ดาวน์โหลด $fileName แล้ว');
    } catch (e) {
      _snack('บันทึกไฟล์ไม่สำเร็จ');
    }
  }

  String _isoDate(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Future<void> _openPreview(
    QuoteWithItems qi, {
    bool isDegraded = false,
  }) async {
    final SettingsRowData settings;
    try {
      settings = await context.read<SettingsRepository>().getSettings();
    } catch (e) {
      _snackError(e);
      return;
    }
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => _QuotePreviewPage(
          quote: qi,
          settings: settings,
          isDegraded: isDegraded,
          onConvert: () {
            Navigator.of(context).pop();
            _handleConvert(qi);
          },
        ),
      ),
    );
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(listSnackBar(context, msg));
  }

  /// A failed action shows the counter's Thai sentence — never a raw
  /// `ApiException`/URL — and leaves the screen usable.
  void _snackError(Object e) =>
      _snack(ServerErrorResolver.resolveCounterError(e));

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SyncStatusBuilder(
        builder: (context, status, isDegraded) {
          return FutureBuilder<List<QuoteWithItems>>(
            future: _quotesFuture,
            builder: (context, snap) {
              if (snap.connectionState != ConnectionState.done) {
                return const LoadingView();
              }
              if (snap.hasError) {
                return EmptyState(
                  icon: Icons.error_outline,
                  message: 'โหลดข้อมูลไม่สำเร็จ: ${snap.error}',
                  action: OutlinedButton.icon(
                    onPressed: _refresh,
                    icon: const Icon(Icons.refresh),
                    label: const Text('ลองใหม่อีกครั้ง'),
                  ),
                );
              }
              return _buildPage(snap.data!, isDegraded);
            },
          );
        },
      ),
    );
  }

  Widget _buildPage(List<QuoteWithItems> all, bool isDegraded) {
    final open = all.where((qi) => _canSell(qi.quote));
    final value = open.fold<double>(0, (s, qi) => s + (qi.quote.total ?? 0));
    final selected = all.where((qi) => qi.quote.id == _selectedId).firstOrNull;
    void close() => setState(() => _selectedId = null);
    return ListPage(
      controls: PageControls(
        search: SearchField(
          hint: 'ค้นเลขที่ / ลูกค้า / ช่าง',
          controller: _search,
          onChanged: (_) => setState(() {}),
        ),
        actions: [
          PageChip(onTap: () => _handleExportCSV(all), child: const Text('CSV')),
          PageChip(
            onTap: isDegraded ? null : _handlePurgeOld,
            child: const Text('ล้างเก่า'),
          ),
        ],
      ),
      filters: FilterRow(
        chips: [
          for (final f in _QuoteFilter.values)
            PageChip(
              selected: _filter == f,
              onTap: () => setState(() => _filter = f),
              child: Text(
                '${f.label} ${thaiInt(all.where((qi) => _inFilter(qi.quote, f)).length)}',
              ),
            ),
        ],
        summary: Text(
          '${thaiInt(open.length)} ใบยังไม่หมดอายุ · ${baht(value)}',
          style: AppType.name,
        ),
      ),
      list: _table(
        _applyFilter(all),
        selected?.quote.id,
        isDegraded,
        all.isEmpty && !context.read<QuotesRepository>().upToDate
            // agent ร่าง — owner approval
            ? NotLoaded('โหลดใบเสนอราคาไม่สำเร็จ', onRetry: _refresh)
            : EmptyState(
                icon: Icons.request_quote_outlined,
                message: all.isEmpty
                    ? 'ยังไม่มีใบเสนอราคา · กดปุ่มในหน้าขายเพื่อบันทึก'
                    : 'ไม่พบรายการ',
              ),
      ),
      detail: selected == null
          ? null
          : _QuoteDetail(
              item: selected,
              isDegraded: isDegraded,
              onClose: close,
              onPreview: () => _openPreview(selected, isDegraded: isDegraded),
              onConvert: () => _handleConvert(selected),
              onEdit: () => _handleEdit(selected),
              onDuplicate: () => _handleDuplicate(selected.quote),
              onDelete: () => _handleDelete(selected.quote),
            ),
      onCloseDetail: close,
    );
  }

  Widget _table(
    List<QuoteWithItems> rows,
    String? selectedId,
    bool isDegraded,
    Widget empty,
  ) {
    bool full(double width) => width >= 900;
    // The open quote has the button too: one at a time.
    bool sell(double width) => width >= 560 && selectedId == null;
    return SheetTable(
      empty: empty,
      columns: (width) => [
        if (full(width))
          DataColumn(
            label: const Text('วันที่'), // agent ร่าง — owner approval
            columnWidth: lazyColumnWidth(context, 116),
          ),
        const DataColumn(
          label: Text('ลูกค้า'),
          columnWidth: FlexColumnWidth(),
        ),
        if (full(width))
          DataColumn(
            label: const Text('สถานะ'), // agent ร่าง — owner approval
            columnWidth: lazyColumnWidth(context, 150),
          ),
        DataColumn(
          label: const Text('รวม'),
          numeric: true,
          columnWidth: lazyColumnWidth(context, 146),
        ),
        if (sell(width))
          DataColumn(
            label: const SizedBox.shrink(),
            columnWidth: lazyColumnWidth(context, 104),
          ),
      ],
      rowCount: rows.length,
      row: (i, width) {
        final qi = rows[i];
        final q = qi.quote;
        return DataRow(
          selected: q.id == selectedId,
          onSelectChanged: (_) {
            FocusManager.instance.primaryFocus?.unfocus();
            setState(() => _selectedId = q.id);
          },
          cells: [
            if (full(width))
              DataCell(Text(thaiDate(q.date), style: AppType.second)),
            DataCell(
              NameCell(
                _customerOf(q),
                second: [
                  q.quoteNo,
                  '${qi.items.length} รายการ',
                  if (!full(width)) thaiDate(q.date),
                ].join(' · '),
                secondLines: full(width) ? 1 : 2,
                marks: [if (!full(width)) _statusOf(q)],
              ),
            ),
            if (full(width)) DataCell(_statusOf(q)),
            DataCell(AmountCell(baht(q.total ?? 0))),
            if (sell(width))
              DataCell(
                _canSell(q)
                    ? AppButton.secondary(
                        label: 'ขาย', // agent ร่าง — owner approval
                        fullWidth: true,
                        onPressed: isDegraded ? null : () => _handleConvert(qi),
                      )
                    : const SizedBox.shrink(),
              ),
          ],
        );
      },
    );
  }
}

Widget _statusOf(QuoteRow q) {
  if (q.isConverted) {
    return const StatusChip('แปลงแล้ว', tone: StatusTone.success);
  }
  if (q.isExpired) return const StatusChip('หมดอายุ', tone: StatusTone.danger);
  final days =
      (q.validUntil.difference(DateTime.now()).inMilliseconds / 86400000)
          .round();
  // Same label; the colour alone warns that the quote is about to lapse.
  return StatusChip(
    'ยังใช้ได้ $days วัน',
    tone: days <= 3 ? StatusTone.warning : StatusTone.neutral,
  );
}

/// The quote and all that can be done with it.
class _QuoteDetail extends StatelessWidget {
  const _QuoteDetail({
    required this.item,
    required this.isDegraded,
    required this.onClose,
    required this.onPreview,
    required this.onConvert,
    required this.onEdit,
    required this.onDuplicate,
    required this.onDelete,
  });

  final QuoteWithItems item;
  final bool isDegraded;
  final VoidCallback onClose;
  final VoidCallback onPreview;
  final VoidCallback onConvert;
  final VoidCallback onEdit;
  final VoidCallback onDuplicate;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final q = item.quote;
    Widget button(String label, VoidCallback? onTap, {String? tip}) {
      final b = AppButton.secondary(
        label: label,
        fullWidth: true,
        onPressed: onTap,
      );
      return Expanded(child: tip == null ? b : Tooltip(message: tip, child: b));
    }

    return SidePane(
      title: _customerOf(q),
      subtitle: '${q.quoteNo} · ${thaiDate(q.date)}',
      onClose: onClose,
      child: PaneBody(
        key: ValueKey(q.id),
        footer: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if ((q.discount ?? 0) > 0) ...[
              PaneRow('ยอดรวม', baht(q.subtotal ?? 0)),
              PaneRow('ส่วนลด', '-${baht(q.discount!)}'),
            ],
            PaneTotal('รวมทั้งสิ้น', baht(q.total ?? 0)),
            const SizedBox(height: 10),
            if (_canSell(q)) ...[
              SizedBox(
                height: MediaQuery.textScalerOf(context).scale(60),
                child: AppButton(
                  label: 'แปลงเป็นการขาย',
                  fullWidth: true,
                  onPressed: isDegraded ? null : onConvert,
                ),
              ),
              const SizedBox(height: 8),
            ],
            Row(
              spacing: 8,
              children: [
                button('ดู', onPreview),
                if (!q.isConverted)
                  button(
                    'แก้ไข',
                    isDegraded ? null : onEdit,
                    tip: 'แก้ไข (ลบของเก่า ใส่ตะกร้า)',
                  ),
                button(
                  'ทำซ้ำ',
                  isDegraded ? null : onDuplicate,
                  tip: 'ทำซ้ำ (ต่ออายุใหม่)',
                ),
              ],
            ),
            // #27 Q2 (owner, 2026-10-03): a converted quote is the record a bill
            // was sold from — the server refuses to delete it.
            if (!q.isConverted)
              TextButton(
                onPressed: isDegraded ? null : onDelete,
                style: TextButton.styleFrom(
                  foregroundColor: AppTones.of(context).danger,
                  minimumSize: const Size(48, 48),
                ),
                child: const Text('ลบใบเสนอราคา'),
              ),
          ],
        ),
        children: [
          Align(alignment: Alignment.centerLeft, child: _statusOf(q)),
          for (final (i, it) in item.items.indexed) ...[
            if (i > 0) const Divider(),
            PaneLine(
              it.name,
              amount: baht(it.qty * it.price),
              under: [
                Text('${it.qty} x ${baht(it.price)}', style: AppType.second),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

// ── A4 preview page (hosts QuoteA4View + convert action) ──
class _QuotePreviewPage extends StatelessWidget {
  final QuoteWithItems quote;
  final SettingsRowData settings;
  final VoidCallback onConvert;
  final bool isDegraded;

  const _QuotePreviewPage({
    required this.quote,
    required this.settings,
    required this.onConvert,
    this.isDegraded = false,
  });

  @override
  Widget build(BuildContext context) {
    final q = quote.quote;
    final isExpired = q.isExpired;
    final canConvert = q.status == 'open' && !isExpired;
    return Scaffold(
      appBar: AppBar(
        title: Text(q.quoteNo),
        actions: [
          if (canConvert)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: FilledButton(
                onPressed: isDegraded ? null : onConvert,
                style: FilledButton.styleFrom(
                  disabledBackgroundColor: AppColors.navyLight,
                  disabledForegroundColor: AppColors.gray300,
                ),
                child: const Text('แปลงเป็นการขาย'),
              ),
            ),
        ],
      ),
      body: QuoteA4View(quote: q, items: quote.items, settings: settings),
    );
  }
}
