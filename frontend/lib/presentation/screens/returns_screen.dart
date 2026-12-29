// ReturnsScreen — คืนสินค้า / Returns / Void Bill / Credit Notes.
//
// Flutter port of pos/ReturnsScreen.jsx (384 lines). Behaviour parity:
//  • The page (ListPage): ค้นหาบิล / ประวัติการคืน. Search bills by receiptNo /
//    mechanicName / item name (no query → 50 most recent; query → up to 200).
//    ประวัติการคืน lists credit notes (CN) newest-first.
//  • The open bill, beside it: choose lines + qty to refund, respecting
//    remaining = sold − alreadyRefunded (salesRepoProvider.getRefundedQty),
//    pick refund method (เงินสด / โอน / หักจากเครดิต when mechanic), reason,
//    submit → returnsRepoProvider.createReturn(ReturnInput). Plus ยกเลิกบิลทั้งบิล.
//  • The repository handles over-refund Thai error, proportional discount
//    reversal and auto-void; the screen surfaces the resulting CreditNote.
//
// Money via baht()/MoneyText. IDs/doc-numbers come from the repository.

import 'dart:async';

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../core/network/server_error_resolver.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_type.dart';
import '../../core/utils/money.dart';
import '../../core/utils/pdf_fonts.dart';
import '../../data/db/database.dart';
import '../../data/repositories/return_plan.dart' show refundMoney;
import '../../data/repositories/returns_repository.dart';
import '../../data/repositories/sales_repository.dart';
import '../../data/repositories/settings_repository.dart';
import '../../data/sync/sync_facade.dart';
import '../../domain/models/aggregates.dart';
import '../repositories/repository_providers.dart';
import '../widgets/app_button.dart';
import '../widgets/bill_history_notice.dart';
import '../widgets/bill_table.dart';
import '../widgets/checkout_cart_line.dart'
    show englishNameUnder, thaiNameFirst;
import '../widgets/confirm_dialog.dart';
import '../widgets/device_role_banner.dart';
import '../widgets/empty_state.dart';
import '../widgets/instant_keyboard_inset.dart';
import '../widgets/lazy_data_table.dart';
import '../widgets/list_page.dart';
import '../widgets/loading_view.dart';
import '../widgets/page_controls.dart';
import '../widgets/sale_photo_strip.dart';
import '../widgets/search_field.dart';
import '../widgets/thai_format.dart';

typedef _ReturnsData = ({
  List<SaleWithItems> sales,
  List<ReturnWithItems> returns,
});

enum _Tab { search, history }

class ReturnsScreen extends StatefulWidget {
  const ReturnsScreen({super.key});

  @override
  State<ReturnsScreen> createState() => _ReturnsScreenState();
}

class _ReturnsScreenState extends State<ReturnsScreen> {
  _Tab _tab = _Tab.search;
  final _search = TextEditingController();
  SaleWithItems? _selected;
  final Map<String, int> _refundQtys = {}; // productId → qty to refund
  String _refundMethod = 'เงินสด';
  String _reason = '';
  bool _busy = false;
  final TextEditingController _reasonCtl = TextEditingController();
  // Created in initState/_refreshAll — never inline in build.
  late Future<_ReturnsData> _dataFuture;

  /// Every credit note, as last loaded.
  List<ReturnWithItems> _notes = const [];

  @override
  void initState() {
    super.initState();
    _dataFuture = _loadData();
  }

  Future<_ReturnsData> _loadData() async {
    final salesRepo = context.read<SalesRepository>();
    final returnsRepo = context.read<ReturnsRepository>();
    final sales = await salesRepo.getSales();
    final returns = await returnsRepo.getReturns();
    _notes = returns;
    return (sales: sales, returns: returns);
  }

  @override
  void dispose() {
    _reasonCtl.dispose();
    _search.dispose();
    super.dispose();
  }

  void _refreshAll() => setState(() {
    _dataFuture = _loadData();
  });

  /// [_refreshAll] that keeps the screen up: it comes while somebody is typing.
  Future<void> _showNewBills() async {
    final data = await _loadData();
    if (!mounted) return;
    setState(() {
      _dataFuture = SynchronousFuture(data);
    });
  }

  void _selectSale(SaleWithItems s) {
    // The search box stays built behind the bill; its keyboard must not.
    if (!showsSidePane(context)) FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _selected = s;
      _refundQtys.clear();
      for (final i in s.items) {
        _refundQtys[i.productId] = 0;
      }
      _reason = '';
      _reasonCtl.text = '';
      // Credit sales default to "หักจากเครดิต" — prevents double refund.
      _refundMethod = s.sale.paymentMethod == 'เครดิตช่าง'
          ? 'หักจากเครดิต'
          : 'เงินสด';
    });
  }

  void _setQty(String pid, int val, int max) {
    final v = val < 0 ? 0 : (val > max ? max : val);
    setState(() => _refundQtys[pid] = v);
  }

  // ── Derived refund lines + amounts (mirror the JSX computation). ──
  List<ReturnLineInput> _refundItems() {
    final s = _selected;
    if (s == null) return const [];
    return [
      for (final i in s.items)
        if ((_refundQtys[i.productId] ?? 0) > 0)
          ReturnLineInput(
            productId: i.productId,
            name: i.name,
            qty: _refundQtys[i.productId]!,
            price: i.price,
            originalQty: i.qty,
          ),
    ];
  }

  ({double subtotal, double discount, double total}) _refundMoney(
    List<ReturnLineInput> items,
  ) {
    final sale = _selected!.sale;
    return refundMoney(
      sale: sale,
      items: items,
      earlier: [
        for (final n in _notes)
          if (n.ret.saleId == sale.id) n.ret,
      ],
    );
  }

  Future<void> _submit(Map<String, int> refunded) async {
    if (_busy) return;
    final s = _selected!;
    final items = _refundItems();
    if (items.isEmpty) {
      _toast('กรุณาเลือกสินค้าที่จะคืน');
      return;
    }
    if (s.sale.paymentMethod == 'เครดิตช่าง' && _refundMethod == 'เงินสด') {
      final ok = await showConfirm(
        context,
        'คืนเป็นเงินสด?',
        'บิลนี้เป็นการขายเครดิต — การคืนเป็นเงินสดจะไม่ลดยอดเครดิตของช่าง\n\nแนะนำให้ใช้ "หักจากเครดิต" เพื่อลดยอดที่ค้าง\n\nยืนยันคืนเป็นเงินสด?',
        danger: true,
      );
      if (!ok) return;
    }
    final total = _refundMoney(items).total;
    if (!mounted) return;
    final ok = await showConfirm(
      context,
      'ยืนยันการคืนสินค้า',
      'ยืนยันการคืนสินค้า ${items.length} รายการ มูลค่า ${baht(total)}?\n\nสต็อกจะถูกคืน + ยอดลูกค้า/ช่างจะถูกลบออก',
      danger: true,
    );
    if (!ok) return;
    await _doReturn(items);
  }

  Future<void> _voidWholeBill(Map<String, int> refunded) async {
    if (_busy || _selected == null) return;
    final s = _selected!;
    final allRemaining = <ReturnLineInput>[
      for (final i in s.items)
        if (i.qty - (refunded[i.productId] ?? 0) > 0)
          ReturnLineInput(
            productId: i.productId,
            name: i.name,
            qty: i.qty - (refunded[i.productId] ?? 0),
            price: i.price,
            originalQty: i.qty,
          ),
    ];
    if (allRemaining.isEmpty) {
      _toast('บิลนี้คืนหมดแล้ว');
      return;
    }
    final ok = await showConfirm(
      context,
      'ยกเลิกบิลทั้งบิล',
      'ยกเลิกบิล ${s.sale.receiptNo} ทั้งบิล?\n\nคืนสินค้าทุกรายการ + คืนเงินทั้งหมด',
      danger: true,
    );
    if (!ok) return;
    await _doReturn(
      allRemaining,
      reasonOverride: _reason.isNotEmpty ? _reason : 'ยกเลิกบิลทั้งบิล',
    );
  }

  Future<void> _voidSaleOffline(SaleWithItems s) async {
    if (_busy) return;
    // The bills of the shop are on every device now; the server takes a void
    // from the till only, and would refuse this one after it was queued.
    if (isNotPosSession(context)) {
      _toast(notPosDeviceMessage);
      return;
    }
    if (!s.sale.soldOffline) {
      _toast('บิลออนไลน์สามารถยกเลิกได้เมื่อเชื่อมต่ออินเทอร์เน็ตเท่านั้น');
      return;
    }

    final reasonTextCtl = TextEditingController();
    final formKey = GlobalKey<FormState>();

    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        // iPad keyboard: scroll the field into view above it.
        return InstantKeyboardInset(child: AlertDialog(
          scrollable: true,
          title: const Text('ยกเลิกบิลออฟไลน์'),
          content: Form(
            key: formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'ยกเลิกบิล ${s.sale.receiptNo} ทั้งบิล?\n\nสต็อกจะถูกคืน และรายการยกเลิกจะถูกส่งขึ้นระบบเมื่อเชื่อมต่อเน็ต',
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: reasonTextCtl,
                  autofocus: true,
                  decoration: const InputDecoration(
                    labelText: 'เหตุผลในการยกเลิกบิล',
                    hintText: 'ระบุเหตุผล เช่น ลูกค้าเปลี่ยนใจ',
                  ),
                  validator: (val) {
                    if (val == null || val.trim().isEmpty) {
                      return 'กรุณาระบุเหตุผลในการยกเลิกบิล';
                    }
                    return null;
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('ยกเลิก'),
            ),
            AppButton(
              label: 'ยืนยันยกเลิกบิล',
              variant: AppButtonVariant.danger,
              onPressed: () {
                if (formKey.currentState?.validate() ?? false) {
                  Navigator.of(ctx).pop(true);
                }
              },
            ),
          ],
        ));
      },
    );

    if (confirmed != true) return;
    final reason = reasonTextCtl.text.trim();
    if (!mounted) return;

    final salesRepo = context.read<SalesRepository>();
    setState(() => _busy = true);
    try {
      await salesRepo.voidSaleOffline(s.sale.id, reason);
      if (!mounted) return;
      setState(() {
        _selected = null;
        _refundQtys.clear();
        _reason = '';
        _reasonCtl.text = '';
      });
      _refreshAll();
      _toast('ยกเลิกบิลสำเร็จ');
    } catch (e) {
      if (mounted) _toast('เกิดข้อผิดพลาด: ${_msg(e)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _doReturn(
    List<ReturnLineInput> items, {
    String? reasonOverride,
  }) async {
    final s = _selected!;
    final repo = context.read<ReturnsRepository>();
    setState(() => _busy = true);
    try {
      Future<ReturnRow> create({String? onTopOf}) => repo.createReturn(
        ReturnInput(
          saleId: s.sale.id,
          items: items,
          refundMethod: _refundMethod,
          reason: reasonOverride ?? _reason,
          onTopOf: onTopOf,
        ),
      );
      ReturnWithItems cn;
      try {
        cn = _cnFromRow(await create(), items);
      } on ReturnAlreadyRecorded catch (e) {
        if (!mounted) return;
        cn = await _moreGivenBack(e.note)
            ? _cnFromRow(await create(onTopOf: e.note.id), items)
            : e.cn;
      }
      if (!mounted) return;
      setState(() {
        _selected = null;
        _refundQtys.clear();
        _reason = '';
        _reasonCtl.text = '';
      });
      _refreshAll();
      await _showCreditNote(cn);
    } catch (e) {
      if (mounted) _toast('เกิดข้อผิดพลาด: ${_msg(e)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// The refund pressed again is [note], which was made without an answer. True only
  /// when the cashier says that the customer gives back more; every other way out
  /// opens the note.
  Future<bool> _moreGivenBack(ReturnRow note) async {
    final more = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        // agent ร่าง — owner approval
        title: const Text('รายการคืนนี้บันทึกแล้ว'),
        content: Text(
          // agent ร่าง — owner approval
          'ใบลดหนี้เลขที่ ${note.cnNo}\n'
          'ยอดคืน ${baht(note.refundTotal)} (${note.refundMethod})'
          // Nothing is paid out when it comes off the mechanic's tab.
          '${note.refundMethod == 'หักจากเครดิต' ? '' : '\n\nถ้ายังไม่ได้คืนเงินให้ลูกค้า ให้คืนตามใบลดหนี้นี้'}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            // agent ร่าง — owner approval
            child: const Text('ลูกค้าคืนเพิ่มอีก'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, false),
            // agent ร่าง — owner approval
            child: const Text('เปิดใบลดหนี้'),
          ),
        ],
      ),
    );
    return more ?? false;
  }

  String _msg(Object e) => ServerErrorResolver.resolveCounterError(e);

  void _toast(String msg) {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(listSnackBar(context, msg));
  }

  /// Pairs the freshly-created ReturnRow with the line inputs used (the row
  /// alone carries no items aggregate). For history taps we already have items.
  ReturnWithItems _cnFromRow(ReturnRow cn, List<ReturnLineInput> items) {
    return ReturnWithItems(cn, [
      for (final i in items)
        ReturnItemRow(
          rowId: 0,
          returnId: cn.id,
          productId: i.productId,
          name: i.name,
          qty: i.qty,
          price: i.price,
          originalQty: i.originalQty,
        ),
    ]);
  }

  Future<void> _showCreditNote(ReturnWithItems cn) async {
    final settings = await context.read<SettingsRepository>().getSettings();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (_) => _CreditNoteDialog(cn: cn, settings: settings),
    );
  }

  Widget _underNotice(Widget body) => Column(
    children: [
      BillHistoryNotice(onUpdated: _showNewBills),
      Expanded(child: body),
    ],
  );

  @override
  Widget build(BuildContext context) {
    SyncFacade? syncFacade;
    try {
      syncFacade = context.read<SyncFacade>();
    } catch (_) {}
    final statusStream = syncFacade?.status ?? const Stream.empty();
    final initialStatus = syncFacade?.currentStatus ?? SyncStatus.online;

    return StreamBuilder<SyncStatus>(
      stream: statusStream,
      initialData: initialStatus,
      builder: (context, statusSnap) {
        final isDegraded = statusSnap.data == SyncStatus.degraded;
        return Scaffold(
          body: _underNotice(FutureBuilder<_ReturnsData>(
            future: _dataFuture,
            builder: (context, snap) {
              if (snap.connectionState != ConnectionState.done) {
                return const LoadingView();
              }
              if (snap.hasError) {
                return EmptyState(
                  icon: Icons.error_outline,
                  message: 'โหลดข้อมูลไม่สำเร็จ: ${snap.error}',
                  action: OutlinedButton.icon(
                    onPressed: _refreshAll,
                    icon: const Icon(Icons.refresh),
                    label: const Text('ลองใหม่อีกครั้ง'),
                  ),
                );
              }
              return _buildPage(snap.data!, isDegraded);
            },
          )),
        );
      },
    );
  }

  Widget _buildPage(_ReturnsData data, bool isDegraded) {
    final returns = data.returns;
    final searching = _tab == _Tab.search;
    final matching = searching ? _matching(data.sales) : const <SaleWithItems>[];
    final shown = matching.take(_search.text.isEmpty ? 50 : 200).toList();
    void close() => setState(() => _selected = null);

    return ListPage(
      controls: PageControls(
        search: searching
            ? SearchField(
                hint: 'ค้นเลขที่บิล RC... / ชื่อสินค้า / ชื่อช่าง',
                autofocus: true,
                controller: _search,
                onChanged: (_) => setState(() {}),
              )
            : null,
      ),
      filters: FilterRow(
        chips: [
          PageChip(
            selected: searching,
            onTap: () => setState(() => _tab = _Tab.search),
            child: const Text('ค้นหาบิล'),
          ),
          PageChip(
            selected: !searching,
            onTap: () => setState(() => _tab = _Tab.history),
            child: Text('ประวัติการคืน ${thaiInt(returns.length)}'),
          ),
        ],
        summary: !searching
            ? Text(
                'มูลค่าคืนรวม ${baht(returns.fold<double>(0, (s, r) => s + r.ret.refundTotal))}',
                style: AppType.name,
              )
            // Only the newest bills are listed — say so, or an older bill looks lost.
            : shown.length < matching.length
            ? QuietText(
                'แสดง ${shown.length} จาก ${matching.length} บิล — พิมพ์เพื่อค้นบิลที่เก่ากว่า',
                maxLines: 2,
              )
            : const QuietText('เลือกบิลที่ต้องการคืน'),
      ),
      list: searching ? _billTable(shown, returns) : _notesTable(returns),
      detail: _selected == null
          ? null
          : _RefundDetail(
              key: ValueKey(_selected!.sale.id),
              sale: _selected!,
              refundQtys: _refundQtys,
              refundMethod: _refundMethod,
              reasonController: _reasonCtl,
              busy: _busy,
              isDegraded: isDegraded,
              onClose: close,
              onSetQty: _setQty,
              onMethod: (m) => setState(() => _refundMethod = m),
              onReason: (r) => _reason = r,
              refundItems: _refundItems,
              refundMoney: _refundMoney,
              onSubmit: _submit,
              onVoid: _voidWholeBill,
              onVoidOffline: () => _voidSaleOffline(_selected!),
            ),
      onCloseDetail: close,
    );
  }

  List<SaleWithItems> _matching(List<SaleWithItems> sales) {
    final search = _search.text;
    if (search.isEmpty) return sales;
    final q = search.toLowerCase();
    return sales.where((s) {
      final r = s.sale;
      return r.receiptNo.toLowerCase().contains(q) ||
          (r.mechanicName ?? '').contains(search) ||
          s.items.any(
            (i) => [
              i.name,
              i.nameTH,
              i.partNo,
            ].any((t) => (t ?? '').toLowerCase().contains(q)),
          );
    }).toList();
  }

  Widget _billTable(List<SaleWithItems> bills, List<ReturnWithItems> returns) {
    final back = <String, int>{};
    for (final r in returns) {
      for (final i in r.items) {
        back.update(r.ret.saleId, (n) => n + i.qty, ifAbsent: () => i.qty);
      }
    }
    return BillTable(
      bills: bills,
      marks: (i) => billMarks(bills[i], back[bills[i].sale.id] ?? 0),
      selectedId: _selected?.sale.id,
      onTap: (i) => bills[i].sale.voided ? null : () => _selectSale(bills[i]),
      empty: const EmptyState(message: 'ไม่พบบิล'),
    );
  }

  Widget _notesTable(List<ReturnWithItems> notes) {
    bool full(double width) => width >= 900;
    return SheetTable(
      empty: const EmptyState(message: 'ยังไม่มีประวัติการคืนสินค้า'),
      columns: (width) => [
        if (full(width))
          DataColumn(
            label: const Text('เวลา'), // agent ร่าง — owner approval
            columnWidth: lazyColumnWidth(context, 158),
          ),
        const DataColumn(
          label: Text('ใบลดหนี้'),
          columnWidth: FlexColumnWidth(),
        ),
        if (full(width))
          DataColumn(
            label: const Text('วิธีคืน'),
            columnWidth: lazyColumnWidth(context, 130),
          ),
        DataColumn(
          label: const Text('ยอดคืน'),
          numeric: true,
          columnWidth: lazyColumnWidth(context, 146),
        ),
      ],
      rowCount: notes.length,
      row: (i, width) {
        final r = notes[i].ret;
        return DataRow(
          onSelectChanged: (_) => _showCreditNote(notes[i]),
          cells: [
            if (full(width))
              DataCell(Text(thaiDateTime(r.date), style: AppType.second)),
            DataCell(
              NameCell(
                r.cnNo,
                second: [
                  if (!full(width)) thaiDateTime(r.date),
                  'อ้างอิง ${r.receiptNo}',
                  '${notes[i].items.length} รายการ',
                  if (r.mechanicName != null) mechanicLabel(r.mechanicName!),
                  if (r.reason.isNotEmpty) '"${r.reason}"',
                ].join(' · '),
                secondLines: full(width) ? 1 : 2,
              ),
            ),
            if (full(width)) DataCell(QuietText(r.refundMethod)),
            DataCell(
              AmountCell(
                '−${baht(r.refundTotal)}',
                under: full(width) ? null : r.refundMethod,
              ),
            ),
          ],
        );
      },
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// RIGHT PANE — refund detail for the selected sale.
// ─────────────────────────────────────────────────────────────────────────────
class _RefundDetail extends StatefulWidget {
  final SaleWithItems sale;
  final Map<String, int> refundQtys;
  final String refundMethod;
  final TextEditingController reasonController;
  final bool busy;
  final bool isDegraded;
  final VoidCallback onClose;
  final void Function(String pid, int val, int max) onSetQty;
  final ValueChanged<String> onMethod;
  final ValueChanged<String> onReason;
  final List<ReturnLineInput> Function() refundItems;
  final ({double subtotal, double discount, double total}) Function(
    List<ReturnLineInput>,
  )
  refundMoney;
  final Future<void> Function(Map<String, int>) onSubmit;
  final Future<void> Function(Map<String, int>) onVoid;
  final VoidCallback onVoidOffline;

  const _RefundDetail({
    super.key,
    required this.sale,
    required this.refundQtys,
    required this.refundMethod,
    required this.reasonController,
    required this.busy,
    required this.isDegraded,
    required this.onClose,
    required this.onSetQty,
    required this.onMethod,
    required this.onReason,
    required this.refundItems,
    required this.refundMoney,
    required this.onSubmit,
    required this.onVoid,
    required this.onVoidOffline,
  });

  @override
  State<_RefundDetail> createState() => _RefundDetailState();
}

class _RefundDetailState extends State<_RefundDetail> {
  // Already-refunded qty for this sale — created once in initState — never
  // inline in build.
  late Future<Map<String, int>> _refundedFuture;

  @override
  void initState() {
    super.initState();
    _refundedFuture = _lookUp();
  }

  Future<Map<String, int>> _lookUp() =>
      context.read<SalesRepository>().getRefundedQty(widget.sale.sale.id);

  @override
  Widget build(BuildContext context) {
    final s = widget.sale.sale;

    return FutureBuilder<Map<String, int>>(
      future: _refundedFuture,
      builder: (context, snap) {
        // Null until it is known what was given back before: then nothing can be
        // chosen. Not known is not "nothing returned yet".
        final known = snap.connectionState == ConnectionState.done;
        final refunded = known ? snap.data : null;
        final items = widget.refundItems();
        final (subtotal: sub, discount: disc, :total) = widget.refundMoney(
          items,
        );

        return SidePane(
          title: s.receiptNo,
          subtitle: [
            thaiDateTime(s.date),
            s.paymentMethod,
            if (s.mechanicName != null) mechanicLabel(s.mechanicName!),
          ].join(' · '),
          onClose: widget.onClose,
          child: PaneBody(
            footer: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  spacing: 8,
                  children: [
                    for (final m in [
                      'เงินสด',
                      'โอน',
                      if (s.mechanicId != null) 'หักจากเครดิต',
                    ])
                      Expanded(
                        child: ChoiceButton(
                          m,
                          selected: widget.refundMethod == m,
                          onTap: () => widget.onMethod(m),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                // Warn while choosing, not only in the final confirm: cash back on
                // a credit bill leaves the mechanic's credit balance untouched.
                if (s.paymentMethod == 'เครดิตช่าง' &&
                    widget.refundMethod == 'เงินสด')
                  Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: AppColors.low,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      'บิลเครดิต: คืนเป็นเงินสดจะไม่ลดยอดค้างของช่าง แนะนำ "หักจากเครดิต"',
                      style: AppType.second.copyWith(color: AppColors.onLow),
                    ),
                  ),
                _Summary(
                  sub: sub,
                  disc: disc,
                  total: total,
                  busy: widget.busy,
                  itemCount: items.length,
                  stockBackQty: items.fold<int>(0, (a, i) => a + i.qty),
                  isDegraded: widget.isDegraded,
                  soldOffline: s.soldOffline,
                  isVoided: s.voided,
                  onSubmit: refunded == null
                      ? null
                      : () => widget.onSubmit(refunded),
                  onVoid: refunded == null
                      ? null
                      : () => widget.onVoid(refunded),
                  onVoidOffline: widget.onVoidOffline,
                ),
              ],
            ),
            children: [
              // Photo evidence (API build only; nothing without it).
              SalePhotoStrip(saleId: s.id),
              if (salePhotosRepositoryOf(context) != null) const Divider(),
              if (known && snap.hasError)
                EmptyState(
                  icon: Icons.error_outline,
                  message: 'โหลดข้อมูลไม่สำเร็จ: ${snap.error}',
                  action: OutlinedButton.icon(
                    onPressed: () => setState(() {
                      _refundedFuture = _lookUp();
                    }),
                    icon: const Icon(Icons.refresh),
                    label: const Text('ลองใหม่อีกครั้ง'),
                  ),
                ),
              for (final (k, i) in widget.sale.items.indexed) ...[
                if (k > 0) const Divider(),
                _ItemRow(
                  item: i,
                  refundedQty: refunded == null
                      ? null
                      : refunded[i.productId] ?? 0,
                  current: widget.refundQtys[i.productId] ?? 0,
                  onSetQty: widget.onSetQty,
                ),
              ],
              const SizedBox(height: 14),
              const QuietText('เหตุผล (ไม่บังคับ)'),
              TextField(
                controller: widget.reasonController,
                onChanged: widget.onReason,
                decoration: const InputDecoration(
                  hintText: 'เช่น ลูกค้าเปลี่ยนใจ, สินค้าชำรุด, ขายผิดรุ่น',
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// A line of the bill, like one on the sell screen: what and how much, and under
/// it how many come back.
class _ItemRow extends StatelessWidget {
  final SaleItemRow item;

  /// Null while it is not known.
  final int? refundedQty;
  final int current;
  final void Function(String pid, int val, int max) onSetQty;

  const _ItemRow({
    required this.item,
    required this.refundedQty,
    required this.current,
    required this.onSetQty,
  });

  @override
  Widget build(BuildContext context) {
    final back = refundedQty;
    final remaining = back == null ? null : item.qty - back;
    final fully = remaining != null && remaining <= 0;
    final under = [
      ?englishNameUnder(item.nameTH, item.name),
      if ((item.partNo ?? '').trim().isNotEmpty) item.partNo!.trim(),
    ].join(' · ');
    return Opacity(
      opacity: fully ? 0.5 : 1,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 12,
              children: [
                Expanded(
                  child: Text(
                    thaiNameFirst(item.nameTH, item.name),
                    style: AppType.name,
                  ),
                ),
                if (current > 0)
                  Text(
                    '−${baht(item.price * current)}',
                    style: AppType.amount,
                  ),
              ],
            ),
            if (under.isNotEmpty) QuietText(under, maxLines: 2),
            QuietText(
              [
                'ขายไป ${item.qty} × ${baht(item.price)}',
                if (back != null && back > 0) 'คืนแล้ว $back',
                if (fully)
                  'คืนหมดแล้ว'
                else if (remaining != null)
                  'คืนได้อีก $remaining',
              ].join(' · '),
              maxLines: 2,
            ),
            const SizedBox(height: 8),
            _QtyStepper(
              productId: item.productId,
              current: current,
              remaining: remaining,
              onSetQty: onSetQty,
            ),
          ],
        ),
      ),
    );
  }
}

class _QtyStepper extends StatefulWidget {
  final String productId;
  final int current;

  /// Null while it is not known: the stepper is off.
  final int? remaining;
  final void Function(String pid, int val, int max) onSetQty;

  const _QtyStepper({
    required this.productId,
    required this.current,
    required this.remaining,
    required this.onSetQty,
  });

  @override
  State<_QtyStepper> createState() => _QtyStepperState();
}

class _QtyStepperState extends State<_QtyStepper> {
  late final TextEditingController _ctl;

  @override
  void initState() {
    super.initState();
    _ctl = TextEditingController(text: '${widget.current}');
  }

  @override
  void didUpdateWidget(_QtyStepper old) {
    super.didUpdateWidget(old);
    if (widget.current.toString() != _ctl.text) {
      _ctl.text = '${widget.current}';
      _ctl.selection = TextSelection.collapsed(offset: _ctl.text.length);
    }
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final remaining = widget.remaining ?? 0;
    final canDec = remaining > 0 && widget.current > 0;
    final canInc = widget.current < remaining;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            border: Border.all(color: Theme.of(context).colorScheme.outline),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              _StepBtn(
                label: '−',
                enabled: canDec,
                onTap: () => widget.onSetQty(
                  widget.productId,
                  widget.current - 1,
                  remaining,
                ),
              ),
              SizedBox(
                width: 44,
                child: TextField(
                  controller: _ctl,
                  enabled: remaining > 0,
                  textAlign: TextAlign.center,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  // Select the whole number on tap so typing replaces it ("0" → "2",
                  // not "02"; "1" → "3", not "13").
                  onTap: () => _ctl.selection = TextSelection(
                    baseOffset: 0,
                    extentOffset: _ctl.text.length,
                  ),
                  style: AppType.name,
                  decoration: const InputDecoration.collapsed(hintText: ''),
                  onChanged: (v) => widget.onSetQty(
                    widget.productId,
                    int.tryParse(v) ?? 0,
                    remaining,
                  ),
                ),
              ),
              _StepBtn(
                label: '+',
                enabled: canInc,
                onTap: () => widget.onSetQty(
                  widget.productId,
                  widget.current + 1,
                  remaining,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 10),
        if (widget.remaining != null) QuietText('/ $remaining'),
        const SizedBox(width: 14),
        AppButton.secondary(
          label: 'คืนหมด',
          onPressed: canInc
              ? () => widget.onSetQty(
                  widget.productId,
                  remaining,
                  remaining,
                )
              : null,
        ),
      ],
    );
  }
}

class _StepBtn extends StatelessWidget {
  final String label;
  final bool enabled;
  final VoidCallback onTap;
  const _StepBtn({
    required this.label,
    required this.enabled,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return IconButton(
      onPressed: enabled ? onTap : null,
      icon: Text(
        label,
        // agent ร่าง — owner approval
        semanticsLabel: label == '+' ? 'เพิ่มจำนวน' : 'ลดจำนวน',
        style: const TextStyle(fontSize: 22, height: 1, inherit: true),
      ),
    );
  }
}

/// What the customer gets back, and the two ways to do it.
class _Summary extends StatelessWidget {
  final double sub;
  final double disc;
  final double total;
  final bool busy;
  final int itemCount;
  final int stockBackQty;
  final bool isDegraded;
  final bool soldOffline;
  final bool isVoided;
  /// Null while it is not known what was given back before.
  final VoidCallback? onSubmit;
  final VoidCallback? onVoid;
  final VoidCallback onVoidOffline;

  const _Summary({
    required this.sub,
    required this.disc,
    required this.total,
    required this.busy,
    required this.itemCount,
    required this.stockBackQty,
    required this.isDegraded,
    required this.soldOffline,
    required this.isVoided,
    required this.onSubmit,
    required this.onVoid,
    required this.onVoidOffline,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (disc > 0) ...[
          _SummaryRow(label: 'ยอดคืน', value: baht(sub)),
          _SummaryRow(label: 'หักส่วนลดตามสัดส่วน', value: '−${baht(disc)}'),
        ],
        PaneTotal('คืนเงินทั้งสิ้น', baht(total)),
        // What THIS return does besides money — the whole-bill void restores
        // everything.
        if (stockBackQty > 0 && !isVoided)
          QuietText('คืนเข้าสต็อก $stockBackQty ชิ้น'),
        const SizedBox(height: 10),
        SizedBox(
          height: MediaQuery.textScalerOf(context).scale(60),
          child: AppButton(
            label: busy
                ? 'กำลังบันทึก…'
                : 'คืน $itemCount รายการ · ${baht(total)}',
            busy: busy,
            fullWidth: true,
            onPressed: (itemCount == 0 || busy) ? null : onSubmit,
          ),
        ),
        if (isDegraded && soldOffline && !isVoided) ...[
          const SizedBox(height: 8),
          AppButton.danger(
            label: 'ยกเลิกบิลออฟไลน์',
            fullWidth: true,
            onPressed: busy ? null : onVoidOffline,
          ),
        ] else if (!isDegraded && !isVoided) ...[
          const SizedBox(height: 8),
          AppButton.secondary(
            label: 'ยกเลิกบิลทั้งบิล',
            fullWidth: true,
            onPressed: busy ? null : onVoid,
          ),
        ],
      ],
    );
  }
}

class _SummaryRow extends StatelessWidget {
  final String label;
  final String value;
  const _SummaryRow({required this.label, required this.value});

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(child: QuietText(label)),
      Text(value, style: AppType.second),
    ],
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// CREDIT NOTE DIALOG — view + print the CN (ใบลดหนี้).
// ─────────────────────────────────────────────────────────────────────────────
class _CreditNoteDialog extends StatelessWidget {
  final ReturnWithItems cn;
  final SettingsRowData settings;
  const _CreditNoteDialog({required this.cn, required this.settings});

  @override
  Widget build(BuildContext context) {
    final r = cn.ret;
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380, maxHeight: 720),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Receipt paper (always light, like the JS thermal paper).
            Flexible(
              child: SingleChildScrollView(
                child: Container(
                  color: Colors.white,
                  padding: const EdgeInsets.all(20),
                  child: DefaultTextStyle.merge(
                    style: const TextStyle(color: Colors.black, fontSize: 12),
                    child: _cnBody(r),
                  ),
                ),
              ),
            ),
            // Actions.
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(color: Theme.of(context).dividerColor),
                ),
              ),
              child: Row(
                children: [
                  AppButton.secondary(
                    label: 'ปิด',
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: AppButton(
                      label: 'พิมพ์ใบลดหนี้',
                      icon: Icons.print_outlined,
                      fullWidth: true,
                      onPressed: () => _printCreditNote(cn, settings),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _cnBody(ReturnRow r) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Header.
        Container(
          padding: const EdgeInsets.only(bottom: 10),
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(width: 2, color: Colors.black)),
          ),
          child: Column(
            children: [
              Text(
                settings.shopName,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 20,
                ),
              ),
              if (settings.address != null)
                Text(
                  settings.address!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 11),
                ),
              if (settings.phone != null)
                Text(
                  'โทร ${settings.phone}',
                  style: const TextStyle(fontSize: 11),
                ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  border: Border.all(width: 2, color: AppColors.error),
                ),
                child: const Text(
                  'ใบลดหนี้ · CREDIT NOTE',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 18,
                    color: AppColors.error,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        _kv('เลขที่', r.cnNo, mono: true, bold: true),
        _kv('อ้างอิงบิล', r.receiptNo, mono: true),
        _kv('วันที่', thaiDateTime(r.date)),
        if (r.mechanicName != null) _kv('ช่าง', r.mechanicName!),
        // Items.
        Container(
          margin: const EdgeInsets.symmetric(vertical: 10),
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: const BoxDecoration(
            border: Border(
              top: BorderSide(color: Colors.black),
              bottom: BorderSide(color: Colors.black),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final i in cn.items)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        i.name,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            '${i.qty} × ${baht(i.price)}',
                            style: const TextStyle(fontSize: 11),
                          ),
                          Text(
                            baht(i.qty * i.price),
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        _kv('ยอดคืน', baht(r.refundSubtotal)),
        if (r.refundDiscount > 0)
          _kv('หักส่วนลดตามสัดส่วน', '−${baht(r.refundDiscount)}'),
        Container(
          margin: const EdgeInsets.only(top: 8),
          padding: const EdgeInsets.only(top: 8),
          decoration: const BoxDecoration(
            border: Border(top: BorderSide(width: 2, color: Colors.black)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'คืนเงินทั้งสิ้น',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
              ),
              Text(
                baht(r.refundTotal),
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 18,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        _kv('วิธีคืน', r.refundMethod, bold: true),
        if (r.reason.isNotEmpty)
          Container(
            margin: const EdgeInsets.only(top: 8),
            padding: const EdgeInsets.all(8),
            color: const Color(0xFFF5F5F5),
            child: Text(
              'เหตุผล: ${r.reason}',
              style: const TextStyle(fontSize: 11),
            ),
          ),
        Container(
          margin: const EdgeInsets.only(top: 14),
          padding: const EdgeInsets.only(top: 10),
          decoration: const BoxDecoration(
            border: Border(top: BorderSide(color: Colors.black)),
          ),
          child: const Column(
            children: [
              Text(
                '*** เอกสารใบลดหนี้นี้ใช้แสดงเป็นหลักฐานการคืนสินค้า ***',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 10, color: Color(0xFF666666)),
              ),
              Text(
                'กรุณาเก็บไว้คู่กับใบเสร็จต้นฉบับ',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 10, color: Color(0xFF666666)),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _kv(String k, String v, {bool mono = false, bool bold = false}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(k, style: const TextStyle(fontSize: 11)),
          Text(
            v,
            style: TextStyle(
              fontSize: 11,
              fontFamily: mono ? 'monospace' : null,
              fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
            ),
          ),
        ],
      ),
    );
  }
}

// ── Print the credit note as a thermal-width PDF (the JS window.print()). ──
Future<void> _printCreditNote(
  ReturnWithItems cn,
  SettingsRowData settings,
) async {
  final r = cn.ret;
  final font = await PosPdfFonts.sarabunRegular();
  final fontBold = await PosPdfFonts.sarabunBold();
  final doc = pw.Document();

  pw.Widget kv(String k, String v, {bool bold = false}) => pw.Row(
    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
    children: [
      pw.Text(k, style: const pw.TextStyle(fontSize: 8)),
      pw.Text(
        v,
        style: pw.TextStyle(
          fontSize: 8,
          fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
        ),
      ),
    ],
  );

  doc.addPage(
    pw.Page(
      pageFormat: PdfPageFormat.roll57,
      theme: pw.ThemeData.withFont(base: font, bold: fontBold),
      build: (_) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          pw.Center(
            child: pw.Text(
              settings.shopName,
              style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold),
            ),
          ),
          if (settings.address != null)
            pw.Center(
              child: pw.Text(
                settings.address!,
                style: const pw.TextStyle(fontSize: 8),
              ),
            ),
          if (settings.phone != null)
            pw.Center(
              child: pw.Text(
                'โทร ${settings.phone}',
                style: const pw.TextStyle(fontSize: 8),
              ),
            ),
          pw.SizedBox(height: 6),
          pw.Center(
            child: pw.Text(
              'ใบลดหนี้ · CREDIT NOTE',
              style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold),
            ),
          ),
          pw.Divider(),
          kv('เลขที่', r.cnNo, bold: true),
          kv('อ้างอิงบิล', r.receiptNo),
          kv('วันที่', thaiDateTime(r.date)),
          if (r.mechanicName != null) kv('ช่าง', r.mechanicName!),
          pw.Divider(),
          for (final i in cn.items)
            pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.stretch,
              children: [
                pw.Text(
                  i.name,
                  style: pw.TextStyle(
                    fontSize: 9,
                    fontWeight: pw.FontWeight.bold,
                  ),
                ),
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Text(
                      '${i.qty} x ${baht(i.price)}',
                      style: const pw.TextStyle(fontSize: 8),
                    ),
                    pw.Text(
                      baht(i.qty * i.price),
                      style: const pw.TextStyle(fontSize: 8),
                    ),
                  ],
                ),
                pw.SizedBox(height: 3),
              ],
            ),
          pw.Divider(),
          kv('ยอดคืน', baht(r.refundSubtotal)),
          if (r.refundDiscount > 0)
            kv('หักส่วนลดตามสัดส่วน', '-${baht(r.refundDiscount)}'),
          pw.SizedBox(height: 4),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(
                'คืนเงินทั้งสิ้น',
                style: pw.TextStyle(
                  fontSize: 11,
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
              pw.Text(
                baht(r.refundTotal),
                style: pw.TextStyle(
                  fontSize: 11,
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
            ],
          ),
          kv('วิธีคืน', r.refundMethod, bold: true),
          if (r.reason.isNotEmpty)
            pw.Padding(
              padding: const pw.EdgeInsets.only(top: 6),
              child: pw.Text(
                'เหตุผล: ${r.reason}',
                style: const pw.TextStyle(fontSize: 8),
              ),
            ),
          pw.SizedBox(height: 8),
          pw.Center(
            child: pw.Text(
              '*** เอกสารใบลดหนี้นี้ใช้แสดงเป็นหลักฐานการคืนสินค้า ***',
              textAlign: pw.TextAlign.center,
              style: const pw.TextStyle(fontSize: 7),
            ),
          ),
          pw.Center(
            child: pw.Text(
              'กรุณาเก็บไว้คู่กับใบเสร็จต้นฉบับ',
              style: const pw.TextStyle(fontSize: 7),
            ),
          ),
        ],
      ),
    ),
  );

  await Printing.layoutPdf(onLayout: (format) async => doc.save());
}
