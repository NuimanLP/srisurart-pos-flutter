// products_screen.dart — Inventory Management (4 tabs).
//
// Flutter port of pos/ProductsScreen.jsx (Stock / Price Calc / Suppliers /
// Reports) + the LabelPrinter sub-view. Data flows ONLY through repository
// injection; money is formatted with baht(); category colors come from
// AppColors.catColor (db.js getCatColor parity). Stock can only change via the
// "± ปรับ" adjust action (adjustStock clamps at 0 + writes a movement) or the
// ตรวจนับสต็อก page (widgets/stocktake_view.dart, the same adjustStock); the edit
// form strips stock + partNo exactly like the JSX.

import 'dart:async';
import 'dart:math' as math;

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';

import '../../core/errors/pos_exception.dart';
import '../../core/network/server_error_resolver.dart';
import '../../core/router/app_router.dart';
import '../../core/theme/app_breakpoints.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tones.dart';
import '../../core/utils/ai_product_paste.dart';
import '../../core/utils/money.dart';
import '../../core/utils/supplier_name.dart';
import '../../data/db/database.dart';
import '../../data/repositories/movements_repository.dart';
import '../../data/repositories/products_repository.dart';
import '../../data/repositories/returns_repository.dart';
import '../../data/repositories/sales_repository.dart';
import '../../data/repositories/settings_repository.dart';
import '../../data/repositories/suppliers_repository.dart';
import '../../domain/models/aggregates.dart';
import '../../domain/models/ai_product_suggestion.dart';
import '../../domain/reports/net_sales.dart'
    show NetSales, PaymentGroup, TopItem, toReportLites;
import '../../domain/search/product_search.dart';
import '../widgets/barcode_scan_button.dart';
import '../widgets/bill_history_notice.dart';
import '../widgets/confirm_dialog.dart';
import '../widgets/instant_keyboard_inset.dart';
import '../widgets/label_printer.dart';
import '../widgets/lazy_data_table.dart';
import '../widgets/low_stock_alert.dart' show StockLevel, stockLevel;
import '../widgets/loading_view.dart';
import '../widgets/money_input_formatters.dart';
import '../widgets/product_image_editor.dart';
import '../widgets/sale_photo_camera.dart';
import '../widgets/status_chip.dart';
import '../widgets/stocktake_view.dart' show StocktakePage;
import '../widgets/supplier_groups.dart';
import '../widgets/sync_status_builder.dart';
import '../widgets/thai_format.dart';
import 'purchase_orders_screen.dart' show PoPrefill;
import 'vehicle_search_screen.dart';

part 'products_suppliers_tab.part.dart';

class ProductsScreen extends StatefulWidget {
  const ProductsScreen({super.key});

  @override
  State<ProductsScreen> createState() => _ProductsScreenState();
}

class _ProductsScreenState extends State<ProductsScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 4, vsync: this);
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  // Mirrors ProductsScreen.jsx: the "🔍 ค้นหาตามรุ่นรถ" button renders the
  // VehicleSearch modal in place (setShowVehicleSearch(true)). Here we show the
  // same VehicleSearchScreen content as a fullscreen dialog with a close
  // affordance (the screen is a self-contained Scaffold with no close button).
  Future<void> _openVehicleSearch(BuildContext context) {
    return showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: EdgeInsets.all(
          MediaQuery.sizeOf(ctx).width < AppBreakpoints.compact ? 8 : 24,
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: IconButton(
                tooltip: 'ปิด',
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.of(ctx).pop(),
              ),
            ),
            const Expanded(child: VehicleSearchScreen()),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      backgroundColor: theme.colorScheme.surfaceContainerLow,
      body: Column(
        children: [
          Container(
            decoration: BoxDecoration(
              color: theme.colorScheme.surface,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.05),
                  offset: const Offset(0, 2),
                  blurRadius: 6,
                ),
              ],
            ),
            child: SafeArea(
              bottom: false,
              child: Row(
                children: [
                  Expanded(
                    child: TabBar(
                      controller: _tabs,
                      isScrollable: true,
                      tabAlignment: TabAlignment.start,
                      labelColor: theme.colorScheme.primary,
                      unselectedLabelColor: theme.colorScheme.onSurfaceVariant,
                      indicatorColor: theme.colorScheme.primary,
                      indicatorWeight: 3,
                      dividerColor: Colors.transparent,
                      labelStyle: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
                      ),
                      unselectedLabelStyle: const TextStyle(
                        fontWeight: FontWeight.normal,
                        fontSize: 16,
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      tabs: const [
                        Tab(text: 'สต็อก', height: 64),
                        Tab(text: 'คำนวณราคา', height: 64),
                        Tab(text: 'ซัพพลายเออร์', height: 64),
                        Tab(text: 'รายงานสต็อก', height: 64),
                      ],
                    ),
                  ),
                  // A phone keeps the tab strip readable: the vehicle search
                  // shrinks to an icon (same action, label as tooltip).
                  if (MediaQuery.sizeOf(context).width < AppBreakpoints.compact)
                    Padding(
                      padding: const EdgeInsets.only(right: 8, left: 4),
                      child: IconButton.filledTonal(
                        tooltip: 'ค้นหาตามรุ่นรถ',
                        style: IconButton.styleFrom(
                          backgroundColor: theme.colorScheme.primary.withValues(
                            alpha: 0.1,
                          ),
                          foregroundColor: theme.colorScheme.primary,
                          minimumSize: const Size(48, 48),
                        ),
                        onPressed: () => _openVehicleSearch(context),
                        icon: const Icon(Icons.directions_car, size: 22),
                      ),
                    )
                  else
                  Padding(
                    padding: const EdgeInsets.only(right: 16, left: 8),
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: theme.colorScheme.primary.withValues(
                            alpha: 0.1,
                          ),
                        foregroundColor: theme.colorScheme.primary,
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 16,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: () => _openVehicleSearch(context),
                      icon: const Icon(Icons.directions_car, size: 22),
                      label: const Text(
                        'ค้นหาตามรุ่นรถ',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 15,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: const [
                _StockTab(),
                _PriceCalcTab(),
                _SuppliersTab(),
                _InvReportTab(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// STOCK TAB
// ─────────────────────────────────────────────────────────────────────────────
class _StockTab extends StatefulWidget {
  const _StockTab();
  @override
  State<_StockTab> createState() => _StockTabState();
}

class _StockTabState extends State<_StockTab> {
  List<ProductRow> _products = [];
  ProductSearchIndex? _index; // of _products, built at the first search
  List<String> _categories = [];
  bool _loading = true;

  String _search = '';
  String _filterCat = 'All';
  String _filterStatus = 'All'; // All | Low | Out
  bool _showCatMgr = false;
  final _newCatCtrl = TextEditingController();
  final _searchCtrl = TextEditingController();

  // Bulk delete (selection mode). Selection survives filter changes on
  // purpose, so the confirm dialog always lists EVERY selected item.
  bool _selecting = false;
  final Set<String> _selected = {};
  bool _deleting = false;

  /// A delete flow (bulk or single) is running — from the first await to the
  /// end. Set BEFORE the first await so a double tap cannot open two dialogs,
  /// and every other product write on this tab is disabled while it holds.
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _newCatCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  bool get _hasFilter =>
      _search.isNotEmpty || _filterCat != 'All' || _filterStatus != 'All';

  /// The trimmed search text when no product has it as its part number
  /// (case-insensitive, as add() checks); null when blank or taken.
  String? get _unmatchedCode {
    final code = _search.trim();
    if (code.isEmpty) return null;
    final lower = code.toLowerCase();
    return _products.any((p) => p.partNo.toLowerCase() == lower) ? null : code;
  }

  /// Back to the full list: the same state as a fresh tab.
  void _clearFilters() {
    _searchCtrl.clear();
    setState(() {
      _search = '';
      _filterCat = 'All';
      _filterStatus = 'All';
    });
  }

  Future<void> _load() async {
    final repo = context.read<ProductsRepository>();
    final products = await repo.getAll();
    final cats = await repo.getCategories();
    if (!mounted) return;
    setState(() {
      _products = products;
      _index = null;
      _categories = cats;
      _loading = false;
      // A product deleted elsewhere can no longer be selected.
      final live = products.map((p) => p.id).toSet();
      _selected.retainWhere(live.contains);
    });
  }

  /// The palette is dark: on the navy theme a lighter shade of the same hue.
  Color _catColor(String c) {
    final color = AppColors.catColor(c, _categories);
    return Theme.of(context).brightness == Brightness.dark
        ? Color.lerp(color, AppColors.white, 0.65)!
        : color;
  }

  List<ProductRow> get _filtered {
    final q = _search.toLowerCase();
    // The sell screen's search, plus whatever plain text matching finds.
    final hits = Set<ProductRow>.identity();
    if (q.isNotEmpty) {
      hits.addAll((_index ??= ProductSearchIndex(_products)).search(_search));
    }
    return _products.where((p) {
      final zOk = _filterCat == 'All' || p.category == _filterCat;
      final sOk =
          _filterStatus == 'All' ||
          (_filterStatus == 'Low' && p.stock > 0 && p.stock <= p.minStock) ||
          (_filterStatus == 'Out' && p.stock == 0);
      final searchOk =
          q.isEmpty ||
          hits.contains(p) ||
          p.name.toLowerCase().contains(q) ||
          p.nameTH.contains(q) ||
          p.brand.toLowerCase().contains(q) ||
          p.partNo.toLowerCase().contains(q);
      return zOk && sOk && searchOk;
    }).toList();
  }

  Future<void> _addCat() async {
    if (context.isDegraded) {
      _showDegradedWarning();
      return;
    }
    final v = _newCatCtrl.text.trim();
    if (v.isEmpty) return;
    try {
      await context.read<ProductsRepository>().addCategory(v);
    } catch (e) {
      _showError(e);
      return;
    }
    _newCatCtrl.clear();
    await _load();
  }

  /// A refused write reaches the counter as its Thai message (PR #572).
  void _showError(Object e) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(ServerErrorResolver.resolveCounterError(e))),
    );
  }

  Future<void> _deleteCat(String name) async {
    if (context.isDegraded) {
      _showDegradedWarning();
      return;
    }
    final repo = context.read<ProductsRepository>();
    final ok = await showConfirm(
      context,
      'ลบประเภท',
      'ลบประเภท "$name"?',
      danger: true,
    );
    if (!ok) return;
    try {
      await repo.deleteCategory(name);
    } catch (e) {
      _showError(e);
      return;
    }
    if (_filterCat == name) _filterCat = 'All';
    await _load();
  }

  /// [partNo] pre-fills a new product's รหัสสินค้า (an unmatched search).
  Future<void> _openEdit(ProductRow? p, {String? partNo}) async {
    if (context.isDegraded) {
      _showDegradedWarning();
      return;
    }
    // A delete flow is running (a row tap reaches here; its buttons are off).
    if (_busy) return;
    // A scanned code that already exists: the Add dialog closes and that
    // product's Edit opens instead.
    ProductRow? openInstead;
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _ProductEditDialog(
        product: p,
        partNo: partNo,
        products: _products,
        categories: _categories,
        onCategoriesChanged: _load,
        // A picture change is saved on its own, even if the form is cancelled.
        onImageChanged: _load,
        onOpenExisting: (existing) => openInstead = existing,
        // ลบ lives in แก้ไขสินค้า (owner 2026-11-30); never on Add.
        onDelete: p == null
            ? null
            : (onRefused) => _delete(p, onRefused: onRefused),
      ),
    );
    // null = dismissed (tap outside / Esc): after an add whose picture failed
    // the product exists, so reload as ยกเลิก does. Once per dialog, however
    // many products บันทึกและเพิ่มต่อ saved.
    if (saved == true || (p == null && saved == null)) await _load();
    final other = openInstead;
    if (other != null && mounted) {
      await _openEdit(
        _products.where((x) => x.id == other.id).firstOrNull ?? other,
      );
    }
  }

  Future<void> _openAdjust(ProductRow p) async {
    if (context.isDegraded) {
      _showDegradedWarning();
      return;
    }
    final done = await showDialog<bool>(
      context: context,
      builder: (_) => _AdjustStockDialog(product: p),
    );
    if (done == true) await _load();
  }

  Future<void> _openStocktake() async {
    // Root navigator: the page covers the shell nav, so leaving goes through
    // its own confirm (counts are in memory only).
    final n = await Navigator.of(context, rootNavigator: true).push<int>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => const StocktakePage(),
      ),
    );
    if (!mounted) return;
    await _load();
    if (n != null && n > 0 && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        // agent ร่าง
        SnackBar(content: Text('ปรับสต็อกตามที่นับแล้ว $n รายการ')),
      );
    }
  }

  /// ลบ in แก้ไขสินค้า: confirm, then delete. True when it was deleted.
  /// [onRefused] says why it was not (the open dialog shows it; a SnackBar
  /// would sit under it).
  Future<bool> _delete(
    ProductRow p, {
    required void Function(String reason) onRefused,
  }) async {
    if (context.isDegraded) {
      onRefused(_degradedMessage);
      return false;
    }
    if (_busy) return false;
    setState(() => _busy = true);
    try {
      final repo = context.read<ProductsRepository>();
      final ok = await showConfirm(
        context,
        'ลบสินค้า',
        'ลบสินค้า "${p.name}" (${p.partNo}) ?\nการลบจะไม่สามารถกู้คืนได้',
        danger: true,
      );
      if (!ok || !mounted) return false;
      if (context.isDegraded) {
        onRefused(_degradedMessage);
        return false;
      }
      // Same guard + per-id error handling as the bulk path: an outbox
      // reference or a server refusal reaches the counter as Thai text.
      final result = await repo.deleteMany([p.id]);
      await _load();
      final reason = result.failed[p.id];
      if (reason != null) {
        onRefused(reason);
        return false;
      }
      return true;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _toggleSelecting() {
    setState(() {
      _selecting = !_selecting;
      _selected.clear();
    });
  }

  void _toggleOne(String id, bool? on) {
    setState(() => on == true ? _selected.add(id) : _selected.remove(id));
  }

  void _selectAllFiltered(List<ProductRow> filtered, bool on) {
    setState(() {
      for (final p in filtered) {
        on ? _selected.add(p.id) : _selected.remove(p.id);
      }
    });
  }

  Future<void> _bulkDelete() async {
    if (context.isDegraded) {
      _showDegradedWarning();
      return;
    }
    if (_busy || _selected.isEmpty) return;
    setState(() => _busy = true);
    try {
      await _bulkDeleteFlow();
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _deleting = false;
        });
      }
    }
  }

  Future<void> _bulkDeleteFlow() async {
    final repo = context.read<ProductsRepository>();
    final chosen = _products.where((p) => _selected.contains(p.id)).toList();
    final unsynced = await repo.productIdsWithUnsyncedOps();
    if (!mounted) return;
    final blocked = chosen.where((p) => unsynced.contains(p.id)).toList();
    final deletable = chosen.where((p) => !unsynced.contains(p.id)).toList();
    final docRefs = await repo.openDocumentRefs(deletable);
    if (!mounted) return;

    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => _BulkDeleteDialog(
        deletable: deletable,
        blocked: blocked,
        docRefs: docRefs,
      ),
    );
    if (ok != true || !mounted || deletable.isEmpty) return;
    // The link may have dropped while the dialog was open.
    if (context.isDegraded) {
      _showDegradedWarning();
      return;
    }

    setState(() => _deleting = true);
    final result = await repo.deleteMany(
      deletable.map((p) => p.id).toList(),
    );
    if (!mounted) return;
    setState(() {
      _deleting = false;
      _selected.removeAll(result.deleted);
    });
    await _load();
    if (!mounted) return;

    if (result.failed.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('ลบแล้ว ${result.deleted.length} รายการ')),
      );
      return;
    }
    final byId = {for (final p in chosen) p.id: p};
    // A failed item can be gone after the reload (e.g. the server did apply a
    // delete whose reply was lost) — it is then no longer selected; say so.
    final live = _products.map((p) => p.id).toSet();
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('ผลการลบสินค้า'),
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('ลบแล้ว ${result.deleted.length} รายการ'),
              Text(
                'ไม่สำเร็จ ${result.failed.length} รายการ '
                '(รายการที่ยังอยู่ในคลังยังเลือกค้างไว้)',
                style: TextStyle(
                  color: AppTones.of(context).danger,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final e in result.failed.entries)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          '${byId[e.key]?.name ?? e.key} (${byId[e.key]?.partNo ?? ''})',
                        ),
                        subtitle: Text(
                          live.contains(e.key)
                              ? e.value
                              : '${e.value} · ไม่พบสินค้านี้แล้ว (อาจถูกลบไปแล้ว)',
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('ปิด'),
          ),
        ],
      ),
    );
  }

  static const _degradedMessage =
      'ระบบอยู่ในสถานะออฟไลน์ ไม่สามารถดำเนินการเกี่ยวกับสินค้าได้';

  void _showDegradedWarning() {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text(_degradedMessage)),
    );
  }

  void _printLabels(List<ProductRow> products, List<String> ids) {
    showDialog(
      context: context,
      builder: (_) => LabelPrinter(
        products: _products,
        selectedIds: ids,
        categories: _categories,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const LoadingView();
    return SyncStatusBuilder(
      builder: (context, status, isDegraded) {
        final theme = Theme.of(context);
        final lowCount = _products
            .where((p) => p.stock > 0 && p.stock <= p.minStock)
            .length;
        final outCount = _products.where((p) => p.stock == 0).length;
        final filtered = _filtered;

        return LayoutBuilder(
          builder: (context, viewport) => Column(
          children: [
            // toolbar — on a short screen (e.g. whole-screen zoom) it wraps
            // into many rows; keep 160px for the list and let it scroll.
            // While selecting, the bulk bar takes up to 45% of that room.
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: math.max(
                  120.0,
                  (viewport.maxHeight - 160) * (_selecting ? 0.55 : 1),
                ),
              ),
              child: SingleChildScrollView(
                child: Container(
          width: double.infinity,
          color: theme.colorScheme.surface,
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 16,
                runSpacing: 16,
                children: [
                  // Left side: Summaries
                  Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      _summaryChip(
                        'ทั้งหมด',
                        _products.length,
                        theme.colorScheme.onSurface,
                        'All',
                      ),
                      _summaryChip(
                        'สต็อกต่ำ',
                        lowCount,
                        AppTones.of(context).warning,
                        'Low',
                      ),
                      _summaryChip(
                        'หมดสต็อก',
                        outCount,
                        AppTones.of(context).danger,
                        'Out',
                      ),
                    ],
                  ),
                  // Right side: Search & Actions
                  Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      SizedBox(
                        // Full width on a phone: the search is the main way
                        // to find a part in a long list.
                        width: viewport.maxWidth < AppBreakpoints.compact
                            ? math.max(160, viewport.maxWidth - 32)
                            : 300,
                        child: TextField(
                          controller: _searchCtrl,
                          textInputAction: TextInputAction.search,
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: 'ค้นหา ชื่อ / รหัส…',
                            prefixIcon: const Icon(Icons.search, size: 20),
                            suffixIcon: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (_search.isNotEmpty)
                                  IconButton(
                                    tooltip: 'ล้างคำค้นหา',
                                    icon: const Icon(Icons.close, size: 18),
                                    onPressed: () {
                                      _searchCtrl.clear();
                                      setState(() => _search = '');
                                    },
                                  ),
                                BarcodeScanButton(
                                  onScanned: (v) {
                                    _searchCtrl.text = v;
                                    setState(() => _search = v);
                                  },
                                ),
                              ],
                            ),
                            filled: true,
                            fillColor: theme.colorScheme.surfaceContainerLow,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide.none,
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide.none,
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide(
                                color: theme.colorScheme.primary,
                                width: 2,
                              ),
                            ),
                          ),
                          onChanged: (v) => setState(() => _search = v),
                        ),
                      ),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: AppTones.of(context).action,
                          foregroundColor: AppTones.of(context).onAction,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 16,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onPressed: isDegraded || _busy ? null : () => _openEdit(null),
                        icon: const Icon(Icons.add, size: 20),
                        label: const Text(
                          'เพิ่มสินค้า',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                      // The dialog starts with every product shown here.
                      Tooltip(
                        message:
                            'เลือกสินค้าที่แสดงอยู่ไว้ให้ '
                            '(${filtered.length} รายการ)',
                        child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: theme.colorScheme.primary,
                          foregroundColor: theme.colorScheme.onPrimary,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 16,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onPressed: () => _printLabels(
                          filtered,
                          filtered.map((p) => p.id).toList(),
                        ),
                        icon: const Icon(Icons.print, size: 20),
                        label: const Text(
                          'พิมพ์ป้าย',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                      ),
                      // Counting needs no connection; applying it is
                      // refused while Degraded, like ± ปรับ.
                      OutlinedButton.icon(
                        key: const Key('stocktake-open'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: theme.colorScheme.primary,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 16,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onPressed: _busy ? null : _openStocktake,
                        icon: const Icon(Icons.fact_check, size: 20),
                        label: const Text(
                          'ตรวจนับสต็อก', // agent ร่าง
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                      OutlinedButton.icon(
                        key: const Key('bulk-delete-toggle'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppTones.of(context).danger,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 16,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onPressed: _busy ? null : _toggleSelecting,
                        icon: Icon(
                          _selecting ? Icons.close : Icons.checklist,
                          size: 20,
                        ),
                        label: Text(
                          _selecting ? 'ยกเลิกการเลือก' : 'เลือกเพื่อลบ',
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 16),
              // Bottom row: Categories & Manage
              Row(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          _catFilterBtn(
                            'ทั้งหมด',
                            _filterCat == 'All',
                            null,
                            () => setState(() => _filterCat = 'All'),
                          ),
                          const SizedBox(width: 8),
                          ..._categories.map(
                            (c) => Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: _catFilterBtn(
                                c,
                                _filterCat == c,
                                _catColor(c),
                                () => setState(
                                  () =>
                                      _filterCat = _filterCat == c ? 'All' : c,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      foregroundColor: theme.colorScheme.secondary,
                    ),
                    onPressed: () => setState(() => _showCatMgr = !_showCatMgr),
                    icon: Icon(
                      _showCatMgr ? Icons.expand_less : Icons.settings,
                      size: 18,
                    ),
                    label: const Text(
                      'จัดการประเภท',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
              // While any filter is on, say how much of the list is hidden
              // and offer one tap back to everything.
              if (_hasFilter) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      'แสดง ${filtered.length} จาก ${_products.length} รายการ',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.secondary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    TextButton.icon(
                      key: const Key('products-clear-filters'),
                      onPressed: _clearFilters,
                      icon: const Icon(Icons.filter_alt_off, size: 18),
                      label: const Text('ล้างตัวกรอง'),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
              ),
            ),
        if (_showCatMgr) _catManagerPanel(theme, isDegraded),
        // table
        Expanded(
          child: filtered.isEmpty
              ? Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.inventory_2_outlined,
                          size: 40,
                          color: theme.colorScheme.secondary,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'ไม่พบสินค้า',
                          style: theme.textTheme.titleMedium?.copyWith(
                            color: theme.colorScheme.secondary,
                          ),
                        ),
                        if (_hasFilter) ...[
                          const SizedBox(height: 4),
                          Text(
                            'ลองค้นด้วยคำอื่น หรือกด "ล้างตัวกรอง"',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.secondary,
                            ),
                          ),
                        ],
                        // A searched code that is not in the list: add it
                        // with the code filled in (same gating as เพิ่มสินค้า).
                        if (_unmatchedCode case final code?
                            when !isDegraded && !_busy) ...[
                          const SizedBox(height: 12),
                          FilledButton.icon(
                            key: const Key('products-add-from-search'),
                            style: FilledButton.styleFrom(
                              backgroundColor: AppTones.of(context).action,
                              foregroundColor: AppTones.of(context).onAction,
                              minimumSize: const Size(0, 48),
                            ),
                            onPressed: () => _openEdit(null, partNo: code),
                            icon: const Icon(Icons.add, size: 20),
                            label: const Text(_addFromSearchLabel),
                          ),
                        ],
                      ],
                    ),
                  ),
                )
              // Cards below the tablet/desktop boundary: on an iPad in
              // portrait the table's ปรับสต็อก / แก้ไข sat off the right edge.
              : viewport.maxWidth < AppBreakpoints.expanded
              ? _cardList(theme, filtered, isDegraded)
              : Container(
                  margin: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surface,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: theme.dividerColor.withValues(alpha: 0.3),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.03),
                        blurRadius: 10,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      // Icon-only actions below this width so they stay on
                      // screen (labels → tooltips).
                      final compact = constraints.maxWidth < 1500;
                      TableColumnWidth w(double min, [double fraction = 0]) =>
                          lazyColumnWidth(context, min, fraction);
                      final allOn = filtered.every(
                        (p) => _selected.contains(p.id),
                      );
                      return LazyDataTable(
                        dataRowMinHeight: 70,
                        // Tighter than before so the action buttons
                        // fit a 1280-1366 px screen without a sideways
                        // scroll.
                        horizontalMargin: 16,
                        columnSpacing: 20,
                        headingTextStyle: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: theme.colorScheme.onSurface,
                          fontSize: 14,
                        ),
                        minWidth: 1000,
                        columns: [
                          if (_selecting)
                            DataColumn(
                              columnWidth: const FixedColumnWidth(44),
                              label: _rowCheckbox(
                                allOn
                                    ? true
                                    : filtered.any(
                                        (p) => _selected.contains(p.id),
                                      )
                                    ? null
                                    : false,
                                (_) => _selectAllFiltered(filtered, !allOn),
                              ),
                            ),
                          DataColumn(
                            label: const Text('รหัสสินค้า'),
                            columnWidth: w(138, .13),
                          ),
                          const DataColumn(
                            label: Text('ชื่อสินค้า'),
                            columnWidth: FlexColumnWidth(),
                          ),
                          DataColumn(
                            label: const Text('ประเภท'),
                            columnWidth: w(108, .1),
                          ),
                          DataColumn(
                            label: const Text('ราคาขาย'),
                            numeric: true,
                            columnWidth: w(92, .08),
                          ),
                          DataColumn(
                            label: const Text('ราคาทุน'),
                            numeric: true,
                            columnWidth: w(84, .08),
                          ),
                          DataColumn(
                            label: const Text('คงเหลือ'),
                            numeric: true,
                            columnWidth: w(72, .07),
                          ),
                          DataColumn(
                            label: const Text('ขั้นต่ำ'),
                            numeric: true,
                            columnWidth: w(60, .06),
                          ),
                          DataColumn(
                            label: const Text('สถานะ'),
                            columnWidth: w(110, .1),
                          ),
                          DataColumn(
                            label: const Text(''),
                            columnWidth: compact
                                ? const FixedColumnWidth(186)
                                : w(310, .2),
                          ),
                        ],
                        rowCount: filtered.length,
                        rowBuilder: (i) => _buildRow(
                          filtered[i],
                          isDegraded,
                          compact: compact,
                        ),
                      );
                    },
                  ),
                ),
        ),
        if (_selecting)
          _bulkBar(
            theme,
            filtered,
            isDegraded,
            math.max(64.0, (viewport.maxHeight - 160) * 0.45),
          ),
      ],
          ),
        );
      },
    );
  }

  /// The checkbox of a table row, or of the heading (null = some are on).
  Widget _rowCheckbox(bool? value, ValueChanged<bool?> onChanged) => SizedBox(
    width: Checkbox.width,
    child: Checkbox(
      value: value,
      tristate: value == null,
      onChanged: _busy ? null : onChanged,
    ),
  );

  // Display only; asked for by the owner 2026-12-26.
  (String, Color) _stockStatus(ProductRow p) => switch (stockLevel(p)) {
    StockLevel.out => ('หมด', AppTones.of(context).danger),
    StockLevel.low => ('ใกล้หมด', AppTones.of(context).warning),
    StockLevel.ok => ('มีของ', AppTones.of(context).success),
  };

  DataRow _buildRow(ProductRow p, bool isDegraded, {bool compact = false}) {
    final theme = Theme.of(context);
    final (statusLabel, statusColor) = _stockStatus(p);
    return DataRow(
      selected: _selecting && _selected.contains(p.id),
      // A tap on the row: toggles it while selecting, otherwise opens แก้ไข
      // (owner 2026-11-30). The row's own buttons take their taps first.
      // Offline, _openEdit says why instead of the tap doing nothing.
      onSelectChanged: _selecting
          ? (_busy ? null : (on) => _toggleOne(p.id, on))
          : (_) => _openEdit(p),
      cells: [
        if (_selecting)
          DataCell(
            _rowCheckbox(
              _selected.contains(p.id),
              (on) => _toggleOne(p.id, on),
            ),
          ),
        DataCell(
          Text(
            p.partNo,
            style: TextStyle(
              color: AppTones.of(context).muted,
              fontSize: 13,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
        DataCell(
          // A long name wraps instead of pushing the actions off screen.
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 240),
            child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  p.name,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
                if (_brandLine(theme, p) case final line?) ...[
                  const SizedBox(height: 2),
                  line,
                ],
              ],
            ),
          ),
          ),
        ),
        DataCell(
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: _catColor(p.category).withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              p.category,
              style: TextStyle(
                color: _catColor(p.category),
                fontSize: 13,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ),
        DataCell(
          _priceText(
            p,
            const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
          ),
        ),
        DataCell(
          Text(
            baht(p.cost),
            style: TextStyle(
              color: theme.colorScheme.secondary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        DataCell(
          Text(
            '${p.stock}',
            style: TextStyle(
              color: statusColor,
              fontSize: 22,
              fontWeight: FontWeight.w900,
            ),
          ),
        ),
        DataCell(
          Text(
            '${p.minStock}',
            style: TextStyle(color: theme.colorScheme.secondary),
          ),
        ),
        DataCell(_statusPill(statusLabel, statusColor)),
        DataCell(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8.0),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (compact) ...[
                  IconButton(
                    tooltip: 'ปรับสต็อก',
                    icon: const Icon(Icons.sync_alt, size: 20),
                    color: AppTones.of(context).success,
                    style: IconButton.styleFrom(
                      backgroundColor: AppTones.of(context).success.withValues(
                        alpha: 0.15,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                    onPressed: isDegraded || _busy
                        ? null
                        : () => _openAdjust(p),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: 'แก้ไข',
                    icon: const Icon(Icons.edit, size: 20),
                    style: IconButton.styleFrom(
                      side: BorderSide(color: theme.dividerColor),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                    onPressed: isDegraded || _busy ? null : () => _openEdit(p),
                  ),
                ] else ...[
                FilledButton.tonalIcon(
                  style: FilledButton.styleFrom(
                    backgroundColor: AppTones.of(context).success.withValues(
                      alpha: 0.15,
                    ),
                    foregroundColor: AppTones.of(context).success,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 12,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  onPressed: isDegraded || _busy ? null : () => _openAdjust(p),
                  icon: const Icon(Icons.sync_alt, size: 18),
                  label: const Text(
                    'ปรับสต็อก',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 12,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  onPressed: isDegraded || _busy ? null : () => _openEdit(p),
                  icon: const Icon(Icons.edit, size: 18),
                  label: const Text(
                    'แก้ไข',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
                ],
                const SizedBox(width: 8),
                IconButton(
                  tooltip: 'พิมพ์ป้าย',
                  icon: const Icon(Icons.print_outlined, size: 20),
                  color: theme.colorScheme.primary,
                  style: IconButton.styleFrom(
                    backgroundColor: theme.colorScheme.primaryContainer
                        .withValues(alpha: 0.4),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  onPressed: () => _printLabels(_products, [p.id]),
                ),
                // ลบ is in แก้ไขสินค้า now (owner 2026-11-30).
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// The selling price; ฿0 in red with ยังไม่ตั้งราคา under it (a warning
  /// only: whether a ฿0 price may be saved is the owner's call).
  Widget _priceText(ProductRow p, TextStyle style) {
    if (p.price != 0) return Text(baht(p.price), style: style);
    return Column(
      key: Key('price-unset-${p.id}'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text(baht(p.price), style: style.copyWith(color: AppTones.of(context).danger)),
        Text(_priceUnsetLabel, style: _priceUnsetStyle(context)),
      ],
    );
  }

  /// Stock status as a tinted pill — scannable down a long list.
  Widget _statusPill(String label, Color color) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(20),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(shape: BoxShape.circle, color: color),
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            label,
            style: TextStyle(
              color: color,
              fontWeight: FontWeight.w700,
              fontSize: 13,
            ),
          ),
        ),
      ],
    ),
  );

  /// The muted line under a product's name in the table and the cards:
  /// `brand · nameTH`, empty parts left out, nameTH only when it is not
  /// the name itself (a Thai-only product), at most two lines. Null when
  /// nothing is left.
  Widget? _brandLine(ThemeData theme, ProductRow p) {
    final brand = p.brand.trim();
    final th = p.nameTH.isNotEmpty && p.nameTH != p.name ? p.nameTH : '';
    if (brand.isEmpty && th.isEmpty) return null;
    return Text.rich(
      TextSpan(
        children: [
          if (brand.isNotEmpty)
            TextSpan(
              text: brand,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          if (brand.isNotEmpty && th.isNotEmpty) const TextSpan(text: ' · '),
          if (th.isNotEmpty) TextSpan(text: th),
        ],
      ),
      key: Key('product-subline-${p.id}'),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 13, color: theme.colorScheme.secondary),
    );
  }

  /// Phone/tablet layout (< [AppBreakpoints.expanded]): one card per product instead
  /// of a nine-column table that only scrolls sideways. Same data, same
  /// actions, same selection as the table rows.
  Widget _cardList(
    ThemeData theme,
    List<ProductRow> filtered,
    bool isDegraded,
  ) {
    return ListView.separated(
      key: const Key('products-card-list'),
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
      itemCount: filtered.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, i) =>
          _productCard(theme, filtered[i], isDegraded),
    );
  }

  Widget _productCard(ThemeData theme, ProductRow p, bool isDegraded) {
    final (statusLabel, statusColor) = _stockStatus(p);
    final picked = _selecting && _selected.contains(p.id);
    final canPick = _selecting && !_busy;
    final catColor = _catColor(p.category);
    return Material(
      color: picked
          ? theme.colorScheme.primary.withValues(alpha: 0.08)
          : theme.colorScheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: picked
              ? theme.colorScheme.primary
              : theme.dividerColor.withValues(alpha: 0.3),
          width: picked ? 2 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        // Toggles while selecting, otherwise opens แก้ไข (owner 2026-11-30);
        // offline, _openEdit says why instead of the tap doing nothing.
        onTap: _selecting
            ? (canPick ? () => _toggleOne(p.id, !picked) : null)
            : () => _openEdit(p),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_selecting)
                    Checkbox(
                      value: picked,
                      onChanged: canPick ? (on) => _toggleOne(p.id, on) : null,
                    ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          p.partNo,
                          style: TextStyle(
                            color: AppTones.of(context).muted,
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          p.name,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 16,
                          ),
                        ),
                        ?_brandLine(theme, p),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  // Stock is the number staff look for first.
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        '${p.stock}',
                        style: TextStyle(
                          color: statusColor,
                          fontSize: 26,
                          height: 1.1,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      Text(
                        'ขั้นต่ำ ${p.minStock}',
                        style: TextStyle(
                          fontSize: 13,
                          color: theme.colorScheme.secondary,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: catColor.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      p.category,
                      style: TextStyle(
                        color: catColor,
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  _statusPill(statusLabel, statusColor),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.end,
                spacing: 12,
                children: [
                  Text(
                    'ทุน ${baht(p.cost)}',
                    style: TextStyle(
                      color: theme.colorScheme.secondary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  _priceText(
                    p,
                    TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 20,
                      color: theme.colorScheme.onSurface,
                    ),
                  ),
                ],
              ),
              if (!_selecting) ...[
                const Divider(height: 20),
                // Text buttons wrap on the left; the two icon actions stay
                // pinned right instead of dropping onto a line of their own.
                Row(
                  children: [
                    Expanded(
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          FilledButton.tonalIcon(
                            style: FilledButton.styleFrom(
                              backgroundColor: AppTones.of(context).success.withValues(
                                alpha: 0.15,
                              ),
                              foregroundColor: AppTones.of(context).success,
                              minimumSize: const Size(0, 44),
                            ),
                            onPressed: isDegraded || _busy
                                ? null
                                : () => _openAdjust(p),
                            icon: const Icon(Icons.sync_alt, size: 18),
                            label: const Text(
                              'ปรับสต็อก',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                          ),
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(0, 44),
                            ),
                            onPressed: isDegraded || _busy
                                ? null
                                : () => _openEdit(p),
                            icon: const Icon(Icons.edit, size: 18),
                            label: const Text(
                              'แก้ไข',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                          ),
                          ],
                        ),
                      ),
                    IconButton(
                      tooltip: 'พิมพ์ป้าย',
                      icon: const Icon(Icons.print_outlined, size: 20),
                      color: theme.colorScheme.primary,
                      onPressed: () => _printLabels(_products, [p.id]),
                    ),
                    // ลบ is in แก้ไขสินค้า now (owner 2026-11-30).
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Sticky bottom bar while selecting: count, select-all-of-filtered, clear,
  /// and the destructive action (disabled offline / in flight / empty).
  Widget _bulkBar(
    ThemeData theme,
    List<ProductRow> filtered,
    bool isDegraded,
    double maxHeight,
  ) {
    final n = _selected.length;
    final visible = filtered.map((p) => p.id).toSet();
    final hidden = _selected.where((id) => !visible.contains(id)).length;
    final allFilteredOn =
        filtered.isNotEmpty && filtered.every((p) => _selected.contains(p.id));
    // On a phone the bar wraps to several rows; cap it so it never pushes
    // the list off screen (it scrolls instead).
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: Material(
      elevation: 8,
      color: theme.colorScheme.surface,
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'เลือกแล้ว $n รายการ',
                key: const Key('bulk-delete-count'),
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              if (hidden > 0)
                Text(
                  '(ไม่อยู่ในตัวกรอง $hidden)',
                  style: TextStyle(color: theme.colorScheme.secondary),
                ),
              TextButton(
                key: const Key('bulk-select-all'),
                onPressed: _busy || filtered.isEmpty
                    ? null
                    : () => _selectAllFiltered(filtered, !allFilteredOn),
                child: Text(
                  allFilteredOn
                      ? 'ไม่เลือกทั้งหมด (ที่กรองอยู่)'
                      : 'เลือกทั้งหมด (ที่กรองอยู่ ${filtered.length})',
                ),
              ),
              TextButton(
                onPressed: _busy || n == 0
                    ? null
                    : () => setState(_selected.clear),
                child: const Text('ล้างที่เลือก'),
              ),
              FilledButton.icon(
                key: const Key('bulk-delete-go'),
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.error,
                  foregroundColor: AppColors.white,
                ),
                onPressed: isDegraded || _busy || n == 0
                    ? null
                    : _bulkDelete,
                icon: _deleting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: AppColors.white,
                        ),
                      )
                    : const Icon(Icons.delete_outline, size: 20),
                label: Text(_deleting ? 'กำลังลบ…' : 'ลบที่เลือก ($n)'),
              ),
              if (isDegraded)
                Text(
                  'ระบบอยู่ในสถานะออฟไลน์ ไม่สามารถดำเนินการเกี่ยวกับสินค้าได้',
                  style: TextStyle(color: AppTones.of(context).danger),
                ),
            ],
          ),
        ),
        ),
      ),
      ),
    );
  }

  Widget _summaryChip(String label, int n, Color color, String status) {
    final active = _filterStatus == status;
    final theme = Theme.of(context);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => setState(
          () => _filterStatus = _filterStatus == status ? 'All' : status,
        ),
        borderRadius: BorderRadius.circular(12),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          constraints: const BoxConstraints(minWidth: 90),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: BoxDecoration(
            color: active
                ? color.withValues(alpha: 0.1)
                : theme.colorScheme.surface,
            border: Border.all(
              color: active ? color : theme.dividerColor.withValues(alpha: 0.3),
              width: active ? 2 : 1,
            ),
            borderRadius: BorderRadius.circular(12),
            boxShadow: active
                ? []
                : [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.02),
                      blurRadius: 4,
                      offset: const Offset(0, 2),
                    ),
                  ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '$n',
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w900,
                  color: color,
                  height: 1.1,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: active ? FontWeight.bold : FontWeight.normal,
                  color: active ? color : theme.colorScheme.secondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _catFilterBtn(
    String label,
    bool active,
    Color? color,
    VoidCallback onTap,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final border = color ?? scheme.primary;
    final bg = active ? border : Colors.transparent;
    final fg = active ? scheme.onPrimary : border;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      child: OutlinedButton(
        style: OutlinedButton.styleFrom(
          foregroundColor: fg,
          backgroundColor: bg,
          side: BorderSide(
            color: active ? Colors.transparent : border.withValues(alpha: 0.5),
            width: 1,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          elevation: active ? 2 : 0,
        ),
        onPressed: onTap,
        child: Text(
          label,
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
        ),
      ),
    );
  }

  Widget _catManagerPanel(ThemeData theme, bool isDegraded) {
    return Container(
      width: double.infinity,
      color: theme.colorScheme.surfaceContainer,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 10,
        runSpacing: 8,
        children: [
          Text(
            'จัดการประเภท:',
            style: theme.textTheme.labelLarge?.copyWith(
              color: theme.colorScheme.secondary,
            ),
          ),
          ..._categories.map((c) {
            final color = _catColor(c);
            return Chip(
              label: Text(c, style: TextStyle(color: color)),
              backgroundColor: color.withValues(alpha: 0.13),
              side: BorderSide(color: color.withValues(alpha: 0.33)),
              deleteIcon: Icon(Icons.close, size: 14, color: color),
              onDeleted: isDegraded || _busy ? null : () => _deleteCat(c),
              // 48 px touch height on every platform (web defaults to 40).
              materialTapTargetSize: MaterialTapTargetSize.padded,
              visualDensity: VisualDensity.standard,
            );
          }),
          SizedBox(
            width: 160,
            child: TextField(
              controller: _newCatCtrl,
              decoration: const InputDecoration(
                isDense: true,
                hintText: 'ประเภทใหม่…',
                border: OutlineInputBorder(),
              ),
              onSubmitted: isDegraded || _busy ? null : (_) => _addCat(),
            ),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: AppTones.of(context).action,
              foregroundColor: AppTones.of(context).onAction,
            ),
            onPressed: isDegraded || _busy ? null : _addCat,
            child: const Text('+ เพิ่ม'),
          ),
        ],
      ),
    );
  }
}

// ── Product add/edit dialog ──────────────────────────────────────────────────
/// Above this many items the counter must type the count to confirm; any item
/// still holding stock also requires it (owner decision 2026-10-01: both kept).
const _typedConfirmAbove = 5;

/// Confirm for a bulk delete: lists every item (name, part no, stock), warns
/// about remaining stock, shows what cannot be deleted and why. Cancel is the
/// focused default; the destructive button stays disabled until a typed
/// confirmation matches when one is required.
class _BulkDeleteDialog extends StatefulWidget {
  const _BulkDeleteDialog({
    required this.deletable,
    required this.blocked,
    required this.docRefs,
  });
  final List<ProductRow> deletable;
  final List<ProductRow> blocked;

  /// productId → still-open documents naming it (warning only, 2026-10-01).
  final Map<String, List<ProductDocRef>> docRefs;

  @override
  State<_BulkDeleteDialog> createState() => _BulkDeleteDialogState();
}

class _BulkDeleteDialogState extends State<_BulkDeleteDialog> {
  final _typed = TextEditingController();

  static String _refLabel(ProductDocRef r) => switch (r.kind) {
    ProductDocKind.openPo => 'ใบสั่งซื้อ ${r.docNo}',
    ProductDocKind.activeQuote => 'ใบเสนอราคา ${r.docNo}',
    ProductDocKind.parkedBill => 'บิลที่พัก ${thaiDateTime(r.parkedAt!)}',
  };

  /// "อยู่ใน: ใบสั่งซื้อ PO…, บิลที่พัก …" — null when nothing references it.
  static String? _refsNote(List<ProductDocRef>? refs) =>
      refs == null || refs.isEmpty
      ? null
      : 'อยู่ใน: ${refs.map(_refLabel).join(', ')}';

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final n = widget.deletable.length;
    final stocked = widget.deletable.where((p) => p.stock > 0).toList();
    final stockUnits = stocked.fold<int>(0, (a, p) => a + p.stock);
    // Threshold counts EVERY selected item (blocked ones too): the counter
    // picked that many, whatever this run can actually delete.
    final selectedCount = n + widget.blocked.length;
    final needTyped = selectedCount > _typedConfirmAbove || stocked.isNotEmpty;
    final typedOk = !needTyped || _typed.text.trim() == '$n';
    final referenced = widget.deletable
        .where((p) => widget.docRefs[p.id]?.isNotEmpty ?? false)
        .toList();

    Widget row(ProductRow p, {String? note}) => ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text(p.name, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text(note == null ? p.partNo : '${p.partNo} · $note'),
      trailing: Text(
        'คงเหลือ ${p.stock}',
        style: TextStyle(
          color: p.stock > 0 ? AppTones.of(context).danger : theme.colorScheme.secondary,
          fontWeight: p.stock > 0 ? FontWeight.bold : FontWeight.normal,
        ),
      ),
    );

    return AlertDialog(
      title: Text(n == 0 ? 'ลบสินค้าไม่ได้' : 'ลบสินค้า $n รายการ'),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (n > 0)
              Text(
                'การลบจะไม่สามารถกู้คืนได้',
                style: TextStyle(
                  color: AppTones.of(context).danger,
                  fontWeight: FontWeight.bold,
                ),
              ),
            if (stocked.isNotEmpty) ...[
              const SizedBox(height: 8),
              Container(
                key: const Key('bulk-delete-stock-warning'),
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppTones.of(context).warning.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  'มี ${stocked.length} รายการที่ยังมีสต็อกคงเหลือ '
                  'รวม $stockUnits ชิ้น — สต็อกนี้จะหายจากคลังด้วย',
                ),
              ),
            ],
            if (referenced.isNotEmpty) ...[
              const SizedBox(height: 8),
              Container(
                key: const Key('bulk-delete-docref-warning'),
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppTones.of(context).warning.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  'มี ${referenced.length} รายการที่อยู่ในใบสั่งซื้อที่ยังไม่รับของ '
                  'ใบเสนอราคาที่ยังไม่หมดอายุ หรือบิลที่พักในเครื่องนี้ '
                  '— ยังลบได้ แต่เอกสารเหล่านั้นจะอ้างถึงสินค้าที่ถูกลบ',
                ),
              ),
            ],
            if (widget.blocked.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                'ลบไม่ได้ ${widget.blocked.length} รายการ: $productHasUnsyncedOps',
                style: TextStyle(color: theme.colorScheme.secondary),
              ),
            ],
            const SizedBox(height: 8),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final p in widget.deletable)
                    row(p, note: _refsNote(widget.docRefs[p.id])),
                  for (final p in widget.blocked) row(p, note: 'ลบไม่ได้'),
                ],
              ),
            ),
            if (n > 0 && needTyped) ...[
              const SizedBox(height: 8),
              TextField(
                key: const Key('bulk-delete-typed'),
                controller: _typed,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  isDense: true,
                  border: const OutlineInputBorder(),
                  labelText: 'พิมพ์ $n เพื่อยืนยัน',
                ),
                onChanged: (_) => setState(() {}),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(n == 0 ? 'ปิด' : 'ยกเลิก'),
        ),
        if (n > 0)
          FilledButton(
            key: const Key('bulk-delete-confirm'),
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.error,
              foregroundColor: AppColors.white,
            ),
            onPressed: typedOk ? () => Navigator.of(context).pop(true) : null,
            child: Text('ลบ $n รายการ'),
          ),
      ],
    );
  }
}

/// The `products.name` to save: the EN name, or the (trimmed) Thai name when
/// EN is blank. Empty only when both are blank — the form then refuses.
@visibleForTesting
String productNameOrThai(String nameEn, String nameTh) {
  final en = nameEn.trim();
  return en.isNotEmpty ? en : nameTh.trim();
}

// agent ร่าง — owner approval (iPad stock entry speed, 2026-11-30).
const _saveNextLabel = 'บันทึกและเพิ่มต่อ';
// agent ร่าง — owner approval
const _addFromSearchLabel = 'เพิ่มสินค้ารหัสนี้';
// agent ร่าง — owner approval
const _priceUnsetLabel = 'ยังไม่ตั้งราคา';

/// Instead of a margin verdict while the cost is blank or 0 (0 = unknown).
const _costUnsetLabel = 'ยังไม่ใส่ราคาทุน'; // agent ร่าง — owner approval
// agent ร่าง — owner approval
String _savedNote(String name) => 'บันทึก $name แล้ว';

/// add() refused a part number that exists (the scan check says the same).
String _partNoTaken(String partNo) => 'รหัส "$partNo" มีอยู่แล้วในระบบ';

// ── Paste from AI (docs/ai-form-fill/instructions.md) ──
// owner-requested 2026-11-30
const _aiPasteLabel = 'วางข้อมูลจาก AI';
// owner-requested 2026-11-30
const _aiFillLabel = 'เติมข้อมูล';
// agent ร่าง — owner approval
const _aiPasteHint = 'วางคำตอบจาก Gemini / ChatGPT ที่นี่';
// agent ร่าง — owner approval
const _aiPasteEmpty =
    'อ่านข้อมูลไม่ได้ — ต้องมีบรรทัดเช่น PART_NO: หรือ NAME_EN: (รูปแบบ #SRI-PRODUCT v1)';
// agent ร่าง — owner approval
const _aiPasteNewer =
    'รูปแบบนี้ใหม่กว่าที่ POS รองรับ — ใช้คำสั่ง #SRI-PRODUCT v1';
// agent ร่าง — owner approval
const _aiFilledMark = 'จาก AI — ตรวจ';
// agent ร่าง — owner approval
const _aiCopyPromptLabel = 'คัดลอกคำสั่งสำหรับ AI';
// agent ร่าง — owner approval
const _aiPromptCopied = 'คัดลอกแล้ว — วางใน Gemini Gem / ChatGPT Project';
// agent ร่าง — owner approval
String _aiFilledNote(List<String> fields) => 'เติมจาก AI: ${fields.join(', ')}';
// agent ร่าง — owner approval
String _aiSkippedNote(List<String> fields) =>
    'ไม่ทับช่องที่มีข้อมูลแล้ว: ${fields.join(', ')}';
// agent ร่าง — owner approval
const _aiNothingNote = 'ไม่มีข้อมูลให้เติม';
// agent ร่าง — owner approval
const _aiBrandClearedNote = 'ล้างแบรนด์ของชิ้นก่อนแล้ว — AI ไม่ได้ระบุแบรนด์';
// agent ร่าง — owner approval
String _aiUnknownCategoryNote(String cat) =>
    'ไม่มีประเภท "$cat" ในร้าน — ยังไม่ได้เลือกประเภท';

// ── Fill from a photo (02_API_SCREENS.md §3.2.1) ──
// agent ร่าง — owner approval
const _aiPhotoLabel = 'ถ่ายรูปให้ AI กรอก';
// The camera's own hint names this button.
const _aiPhotoFileLabel = 'เลือกรูปจากเครื่อง';
// agent ร่าง — owner approval
const _aiPhotoHint =
    'สแกนหรือพิมพ์รหัสก่อน แล้วถ่ายรูป — AI เติมชื่อ แบรนด์ และประเภทให้ตรวจ';
// agent ร่าง — owner approval
const _aiCameraHint = 'ถ่ายด้านหน้าให้เห็นชื่อและยี่ห้อ';
// The server does not say whose AI it is (Google Gemini or an Ollama PC): true for both.
// agent ร่าง — owner approval
const _aiPhotoPrivacyNote =
    'รูปจะถูกส่งให้ AI นอกแอปอ่าน — ถ่ายเฉพาะสินค้า ห้ามถ่ายใบเสร็จ ข้อมูลลูกค้า หรือคน';
// agent ร่าง — owner approval
const _aiReadingNote = 'AI กำลังอ่านรูป… กรอกช่องอื่นต่อได้เลย';
// agent ร่าง — owner approval
const _aiSlowNote = 'ปกติไม่กี่วินาที บางครั้งอาจรอถึง 25 วินาที';
// agent ร่าง — owner approval
const _aiStoppedNote = 'หยุดอ่านรูปแล้ว กรอกเองได้เลย';
// agent ร่าง — owner approval
const _aiStaleNote =
    'รหัสเปลี่ยนหลังถ่ายรูป — รูปและข้อมูลจาก AI อาจเป็นของสินค้าอื่น';
// agent ร่าง — owner approval
const _aiStaleClearLabel = 'ล้างรูปและข้อมูล AI';
// agent ร่าง — owner approval
const _aiPhotoBrandClearedNote = 'ล้างแบรนด์ของชิ้นก่อนแล้ว';
// agent ร่าง — owner approval
const _aiNothingRead = 'AI อ่านรูปนี้ไม่ออก — กรอกเอง หรือถ่ายใหม่';
// agent ร่าง — owner approval
const _aiUnsureMark = 'AI ไม่แน่ใจ — ตรวจ';
// agent ร่าง — owner approval
const _aiBlankMark = 'AI อ่านไม่ได้ — กรอกเอง';
// agent ร่าง — owner approval
String _aiUnsureNote(Iterable<String> fields) =>
    'ตรวจก่อนบันทึก AI ไม่แน่ใจ: ${fields.join(', ')}';

/// The paste sheet: the owner pastes the AI's answer; a readable one is
/// returned, anything else is explained here and the text is kept to fix.
/// Plain paste only — Safari asks permission on every clipboard read.
class _AiPasteDialog extends StatefulWidget {
  final List<String> categories;
  const _AiPasteDialog({required this.categories});

  @override
  State<_AiPasteDialog> createState() => _AiPasteDialogState();
}

class _AiPasteDialogState extends State<_AiPasteDialog> {
  final _text = TextEditingController();
  String? _error;

  /// The prompt was copied (said here: a SnackBar sits under the dialog).
  bool _copied = false;

  /// คัดลอกคำสั่งสำหรับ AI: the Gem / Project instructions with this shop's
  /// categories. A write on a tap; Safari only prompts for clipboard reads.
  Future<void> _copyPrompt() async {
    await Clipboard.setData(
      ClipboardData(text: aiProductPrompt(widget.categories)),
    );
    if (mounted) setState(() => _copied = true);
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _apply() {
    final r = parseAiProductPaste(_text.text, categories: widget.categories);
    switch (r.status) {
      case AiPasteStatus.ok:
        Navigator.of(context).pop(r);
      case AiPasteStatus.empty:
        setState(() => _error = _aiPasteEmpty);
      case AiPasteStatus.unsupportedVersion:
        setState(() => _error = _aiPasteNewer);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      alignment: formDialogAlignment(),
      scrollable: true,
      title: const Text(_aiPasteLabel),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              children: [
                TextButton.icon(
                  key: const Key('ai-prompt-copy'),
                  style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
                  onPressed: _copyPrompt,
                  icon: const Icon(Icons.copy, size: 18),
                  label: const Text(_aiCopyPromptLabel),
                ),
                if (_copied)
                  Text(
                    _aiPromptCopied,
                    key: Key('ai-prompt-copied'),
                    style: TextStyle(
                      color: AppTones.of(context).success,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            TextField(
              key: const Key('ai-paste-field'),
              controller: _text,
              autofocus: true,
              minLines: 6,
              maxLines: 10,
              keyboardType: TextInputType.multiline,
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              decoration: const InputDecoration(
                hintText: _aiPasteHint,
                border: OutlineInputBorder(),
              ),
            ),
            if (_error case final e?)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  e,
                  key: const Key('ai-paste-error'),
                  style: TextStyle(
                    color: AppTones.of(context).danger,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [
        OutlinedButton(
          style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('ยกเลิก'),
        ),
        FilledButton(
          key: const Key('ai-paste-apply'),
          style: FilledButton.styleFrom(
            backgroundColor: AppTones.of(context).action,
            foregroundColor: AppTones.of(context).onAction,
            minimumSize: const Size(0, 48),
          ),
          onPressed: _apply,
          child: const Text(_aiFillLabel),
        ),
      ],
    );
  }
}

/// A field วางข้อมูลจาก AI filled, until the owner edits it.
const _aiBorder = OutlineInputBorder(
  borderSide: BorderSide(color: AppColors.orange, width: 2),
);

/// Longest the shrink of a photo for the AI may take. Not final: for tests.
@visibleForTesting
Duration photoShrinkTimeout = productPhotoProcessTimeout;

/// Under a field the photo's answer was unsure of or left blank.
final _aiUnsureFill = AppColors.warning.withValues(alpha: 0.16);
TextStyle _aiMarkStyle(BuildContext context) => TextStyle(
  color: AppTones.of(context).warning,
  fontWeight: FontWeight.w700,
);

TextStyle _priceUnsetStyle(BuildContext context) => TextStyle(
  fontSize: 13,
  color: AppTones.of(context).danger,
  fontWeight: FontWeight.w700,
);

class _ProductEditDialog extends StatefulWidget {
  final ProductRow? product; // null = new

  /// A new product's รหัสสินค้า to start with (an unmatched search).
  final String? partNo;

  /// The list's products: a scanned code is checked against them, and
  /// แบรนด์ suggests their brands.
  final List<ProductRow> products;
  final List<String> categories;
  final Future<void> Function() onCategoriesChanged;
  final Future<void> Function() onImageChanged;

  /// A scanned code that already exists: open this product's Edit (the
  /// dialog closes itself first).
  final ValueChanged<ProductRow>? onOpenExisting;

  /// Edit only: ลบ (the list's own confirm and gating). Resolves true when
  /// the product was deleted; a refusal is handed to the callback it gets.
  final Future<bool> Function(void Function(String reason) onRefused)?
  onDelete;
  const _ProductEditDialog({
    required this.product,
    this.partNo,
    this.products = const [],
    required this.categories,
    required this.onCategoriesChanged,
    required this.onImageChanged,
    this.onOpenExisting,
    this.onDelete,
  });

  @override
  State<_ProductEditDialog> createState() => _ProductEditDialogState();
}

class _ProductEditDialogState extends State<_ProductEditDialog> {
  /// The product being edited; null until a new one is saved. A new product
  /// whose picture upload failed turns this into its edit form (a second
  /// บันทึก is then an update, never a second product).
  late ProductRow? _product = widget.product;
  bool get _isNew => _product == null;

  /// Still the Add form: also while a new product's picture uploads after
  /// add() (`_product` is set by then), but not once that upload failed.
  bool get _addFlow => _isNew || (_uploadingImage && !_imageFailed);
  late List<String> _categories;

  /// เพิ่มสินค้าใหม่: the picked photo (shrunk), uploaded after add().
  Uint8List? _pendingJpeg;

  /// The picture upload after add() is running (the button says so).
  bool _uploadingImage = false;

  /// The picture block is shrinking a photo: บันทึก waits for it (else the
  /// product would be saved without the picture the owner is waiting for).
  bool _photoBusy = false;

  /// The product was saved but its picture was not: the banner, and why.
  bool _imageFailed = false;
  String? _imageError;

  // agent ร่าง
  static const _uploadingImageLabel = 'กำลังอัปโหลดรูป…';
  static const _imageFailedBanner = 'บันทึกสินค้าแล้ว แต่อัปโหลดรูปไม่สำเร็จ';
  static const _skipImageLabel = 'ข้ามไปก่อน';

  // agent ร่าง — owner approval (2026-11-30): the heading over ใช้กับรถรุ่น
  // and สต็อกขั้นต่ำ, now at the end of the form.
  static const _moreInfoTitle = 'ข้อมูลเพิ่มเติม';

  late final TextEditingController _partNo;
  late final TextEditingController _name;
  late final TextEditingController _nameTH;
  late final TextEditingController _brand;
  late final TextEditingController _compat;
  late final TextEditingController _stock;
  late final TextEditingController _minStock;

  /// A new product's สต็อกขั้นต่ำ (owner 2026-11-30: 1, was 5). Add opens
  /// with it and บันทึกและเพิ่มต่อ resets to it; existing products keep theirs.
  static const _newMinStock = 1;
  late final TextEditingController _cost;
  late final TextEditingController _freight; // UI-only (margin calc)
  late final TextEditingController _price;
  final _newCatCtrl = TextEditingController();

  /// Null until chosen: a new product never starts with a category.
  String? _category;

  double _taxRate = 7;

  /// บันทึก was pressed once: from then on a missing required field is
  /// marked next to the field itself (the line above the buttons says why).
  bool _triedSave = false;

  /// A save is running: a second tap on บันทึก is ignored (iPad on a slow
  /// link — two products, or a confusing "already exists" for the first).
  bool _saving = false;

  /// Why the last save was refused, shown above the buttons: a SnackBar sits
  /// under the dialog (and under the keyboard-shrunk dialog it is hidden).
  String? _saveError;

  /// บันทึกและเพิ่มต่อ is the save running (its button shows the spinner).
  bool _savingNext = false;

  /// ลบ is running (its confirm is open, or the delete): no second one, no
  /// save meanwhile.
  bool _deleting = false;

  /// บันทึกและเพิ่มต่อ saved at least one product here: the list reloads when
  /// the dialog closes, whichever way.
  bool _savedAny = false;

  /// The name of the product บันทึกและเพิ่มต่อ saved last (the inline note).
  String? _lastSaved;

  /// Bumped on each reset for the next product: a fresh picture block.
  int _formGen = 0;

  /// The form body: back to the top for the next product.
  final _formScroll = ScrollController();

  /// The list's products plus the ones saved here (scan check, brands).
  late final List<ProductRow> _known = List.of(widget.products);

  /// แบรนด์ suggestions: the distinct non-empty brands of [_known] (first
  /// spelling wins, case-insensitive), sorted. Built once; [_addKnown] keeps
  /// it up to date.
  late final List<String> _brands = _brandsOf(_known);

  /// The scanned part number belongs to this product already.
  ProductRow? _scanDup;

  /// Fields the last วางข้อมูลจาก AI filled: marked จาก AI — ตรวจ until the
  /// owner edits them.
  final _aiFilled = <TextEditingController>{};
  bool _aiCategory = false;

  /// Labels of the fields filled by a paste, not by a photo, until the user
  /// edits them: a photo keeps them like typed ones, and [_aiCheck] stays.
  final _pasted = <String>{};

  /// Labels of the fields the photo's answer was unsure of or left blank,
  /// until the user fills or edits them.
  final _aiUnsure = <String>{};

  /// The server can read photos (`GET /ai/status`): false hides the feature.
  bool _aiOn = false;

  /// Bumped by every photo, cancel, save and reset: an older answer is
  /// dropped, so it never lands in the next product.
  int _aiGen = 0;
  bool _aiReading = false;

  /// Completed to cancel the request on the wire.
  Completer<void>? _aiAbort;

  /// The shrunk photo: the product's picture too, if this user may store one.
  Uint8List? _aiPhoto;

  /// The code the photo was taken for: under another code it is stale.
  String? _photoCode;
  bool get _photoStale =>
      _photoCode != null &&
      _photoCode != _partNo.text.trim() &&
      (_aiPhoto != null || _photoFields.isNotEmpty || _photoCategory);

  /// One decode at a time, the picture's own ([ProductImageEditor]) included.
  final _shrinks = PhotoShrinkQueue();

  /// Why the photo was not read, and what ลองอีกครั้ง does.
  String? _aiError;
  VoidCallback? _aiRetry;

  /// The last photo came from the camera: บันทึกและเพิ่มต่อ goes straight to
  /// the next scan and photo.
  bool _photoLoop = false;

  /// The last photo sent got no answer: the camera is offered, not opened,
  /// until one is answered again.
  bool _aiDown = false;
  bool get _photoNext => _photoLoop && !_aiDown;

  /// Sending a photo emptied the brand carried from the last product, and the
  /// AI has not answered yet: said while it reads, on an error, and in the
  /// summary when it names no brand.
  bool _photoClearedBrand = false;

  /// The owner chose the category (dropdown or a new one) for THIS item:
  /// AI never changes it.
  bool _categoryPicked = false;

  /// แบรนด์ holds the brand carried over by บันทึกและเพิ่มต่อ, untouched
  /// since: an AI paste replaces it (owner 2026-11-30), or empties it when
  /// it names no brand. The owner's first edit clears the flag.
  bool _brandCarried = false;

  /// The AI's CHECK line (a warning, never saved) and what the paste did.
  String? _aiCheck;
  String? _aiSummary;

  /// Number fields: their text is selected on focus, so typing replaces the
  /// "0" / "1" instead of appending to it.
  late final Set<TextEditingController> _selectOnFocus = {
    _stock,
    _minStock,
    _cost,
    _freight,
    _price,
  };

  /// Return/Next on the on-screen keyboard walks the text fields in this
  /// order (default traversal stops on the scan button / category dropdown
  /// and drops the keyboard). Filled in initState.
  final _focus = <TextEditingController, FocusNode>{};
  late final List<TextEditingController> _nextOrder;

  // owner-ratified 2026-10-12
  static const _nameHint = 'กรอกชื่อไทยหรืออังกฤษอย่างน้อย 1 ช่อง';

  @override
  void initState() {
    super.initState();
    final p = widget.product;
    _categories = List<String>.from(widget.categories);
    _partNo = TextEditingController(text: p?.partNo ?? widget.partNo ?? '');
    // A Thai-only product stores its Thai name in `name` too (see
    // productNameOrThai); show EN blank so editing doesn't look like the user typed it.
    // Lossless: saving with EN blank re-derives the same `name`.
    _name = TextEditingController(
      text: p == null || p.name == p.nameTH ? '' : p.name,
    );
    _nameTH = TextEditingController(text: p?.nameTH ?? '');
    _brand = TextEditingController(text: p?.brand ?? '');
    _compat = TextEditingController(text: p?.compat ?? '');
    _stock = TextEditingController(text: p == null ? '0' : '${p.stock}');
    _minStock = TextEditingController(
      text: '${p?.minStock ?? _newMinStock}',
    );
    _cost = TextEditingController(text: p == null ? '' : _numText(p.cost));
    _freight = TextEditingController(); // products carry no freight column
    _price = TextEditingController(text: p == null ? '' : _numText(p.price));
    _category = p?.category;
    // The form's order (owner 2026-11-30): the price fields right after
    // the category, the less-used fields last.
    _nextOrder = [
      if (_isNew) _partNo,
      _name,
      _nameTH,
      _brand,
      _price,
      _cost,
      // ค่าขนส่ง is skipped: it is not saved anywhere (margin only).
      if (_isNew) _stock,
      _compat,
      _minStock,
    ];
    for (final c in [..._nextOrder, _freight]) {
      _focus[c] = FocusNode();
    }
    for (final c in _selectOnFocus) {
      final node = _focus[c];
      if (node == null) continue; // สต็อก on edit: locked, no node
      node.addListener(() {
        if (!node.hasFocus) return;
        // After the frame: the tap that focused the field places its caret
        // first (the web build too), and would undo an earlier selection.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && node.hasFocus) _selectAll(c);
        });
      });
    }
    _loadTax();
    if (_isNew) _loadAiStatus();
  }

  Future<void> _loadAiStatus() async {
    final on = await context.read<ProductsRepository>().isAiSuggestionEnabled();
    if (mounted && on) setState(() => _aiOn = true);
  }

  void _selectAll(TextEditingController c) =>
      c.selection = TextSelection(baseOffset: 0, extentOffset: c.text.length);

  /// The field after [c] in [_nextOrder] takes the focus (keyboard stays up).
  void _focusNext(TextEditingController c) {
    // ค่าขนส่ง is out of the order; Next from it goes where ราคาทุน's does.
    final i = _nextOrder.indexOf(c == _freight ? _cost : c);
    if (i < 0 || i + 1 >= _nextOrder.length) {
      _focus[c]?.unfocus();
      return;
    }
    final node = _focus[_nextOrder[i + 1]]!..requestFocus();
    // The web build does not scroll a field focused this way into view (the
    // price box sits below the fold); bring it up so the owner sees it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = node.context;
      if (ctx == null || !ctx.mounted) return;
      // A jump, not an animation: a same-spot jump from the field just left
      // would cancel an animation a few pixels in.
      Scrollable.ensureVisible(
        ctx,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      );
    });
  }

  Future<void> _loadTax() async {
    final s = await context.read<SettingsRepository>().getSettings();
    if (!mounted) return;
    setState(() => _taxRate = s.taxRate);
  }

  static String _numText(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toString();

  @override
  void dispose() {
    _aiAbort?.complete();
    for (final c in [
      _partNo,
      _name,
      _nameTH,
      _brand,
      _compat,
      _stock,
      _minStock,
      _cost,
      _freight,
      _price,
      _newCatCtrl,
    ]) {
      c.dispose();
    }
    for (final n in _focus.values) {
      n.dispose();
    }
    _formScroll.dispose();
    super.dispose();
  }

  double get _fCost => double.tryParse(_cost.text) ?? 0;
  double get _fFreight => double.tryParse(_freight.text) ?? 0;
  double get _fSell => double.tryParse(_price.text) ?? 0;
  double get _vatDivisor => 1 + _taxRate / 100;
  double get _fTotalCost => _fCost + _fFreight;
  double get _fNetSell => _fSell / _vatDivisor;
  double get _fProfit => _fNetSell - _fTotalCost;
  bool get _costMissing => _fCost <= 0;
  double? get _fMargin =>
      _fNetSell > 0 && !_costMissing ? (_fProfit / _fNetSell) * 100 : null;

  Color get _marginColor {
    final m = _fMargin;
    if (m == null) return AppTones.of(context).muted;
    if (m >= 30) return AppTones.of(context).success;
    if (m >= 15) return AppTones.of(context).warning;
    return AppTones.of(context).danger;
  }

  String get _marginLabel {
    if (_costMissing) return _costUnsetLabel;
    final m = _fMargin;
    if (m == null) return '—';
    if (m >= 30) return 'กำไรดี';
    if (m >= 15) return 'พอได้';
    return 'ต่ำเกิน';
  }

  Future<void> _addCat() async {
    final v = _newCatCtrl.text.trim();
    if (v.isEmpty) return;
    final repo = context.read<ProductsRepository>();
    try {
      await repo.addCategory(v);
    } catch (e) {
      _showSaveError(ServerErrorResolver.resolveCounterError(e));
      return;
    }
    await widget.onCategoriesChanged();
    final cats = await repo.getCategories();
    if (!mounted) return;
    setState(() {
      _categories = cats;
      _category = v;
      _categoryPicked = true;
      _aiCategory = false;
      _aiUnsure.remove(_categoryLabel);
      _pasted.remove(_categoryLabel);
      _saveError = null;
      _newCatCtrl.clear();
    });
  }

  /// [next] = บันทึกและเพิ่มต่อ: on success the form resets for the next
  /// product instead of closing.
  Future<void> _save({bool next = false}) async {
    if (_saving) return;
    setState(() {
      _triedSave = true;
      _saveError = null;
      _lastSaved = null;
    });
    final partNo = _partNo.text.trim();
    final nameTH = _nameTH.text.trim();
    // Either name is enough; `products.name` is NOT NULL and the server refuses
    // a blank one, so a Thai-only product stores the Thai name in both.
    final name = productNameOrThai(_name.text, nameTH);
    if (partNo.isEmpty) {
      _showSaveError('กรุณากรอกรหัสสินค้า');
      return;
    }
    if (name.isEmpty) {
      _showSaveError('กรุณากรอกชื่อสินค้า');
      return;
    }
    if (_categoryMissing) {
      _showSaveError(_categoryHint);
      return;
    }
    // A blank count is not a number: saving it as 0 / 1 would store what the
    // screen does not show.
    if (_countsMissing) {
      _showSaveError(_countsHint);
      return;
    }
    // An answer landing from here on would be saved unseen.
    _stopPhoto();
    if (!await _confirmZeros() || !mounted || _saving) return;
    final repo = context.read<ProductsRepository>();
    setState(() {
      _saving = true;
      _savingNext = next;
    });
    try {
      await _write(repo, partNo, name, nameTH, next: next);
    } finally {
      if (mounted) {
        setState(() {
          _saving = false;
          _savingNext = false;
        });
      }
    }
    // Saved, and the form is the next product's.
    if (mounted && next && _photoNext && _lastSaved != null) {
      await _photoFromCamera();
    }
  }

  /// Asks once about a ฿0 price and a 0 stock, together; true = save. On
  /// edit only a price this edit turned into 0 counts (stock is locked).
  Future<bool> _confirmZeros() async {
    final zeros = [
      // agent ร่าง — owner approval
      if (_fSell == 0 && _product?.price != 0) '• ราคาขาย ฿0',
      if (_isNew && int.parse(_stock.text) == 0) '• สต็อก 0 ชิ้น',
    ];
    if (zeros.isEmpty) return true;
    return showConfirm(
      context,
      'ยังไม่ได้ใส่ข้อมูลบางช่อง', // agent ร่าง — owner approval
      '${zeros.join('\n')}\n\nบันทึกแบบนี้เลยไหม', // agent ร่าง — owner approval
      confirmLabel: 'บันทึกเลย', // agent ร่าง — owner approval
      cancelLabel: 'กลับไปแก้', // agent ร่าง — owner approval
    );
  }

  Future<void> _write(
    ProductsRepository repo,
    String partNo,
    String name,
    String nameTH, {
    bool next = false,
  }) async {
    if (_isNew) {
      final companion = ProductsCompanion.insert(
        id: '', // repo's add() overrides this with newUuid()
        partNo: partNo,
        name: name,
        nameTH: nameTH,
        category: _category!,
        brand: _brand.text.trim(),
        price: _fSell,
        cost: _fCost,
        stock: int.parse(_stock.text),
        minStock: int.parse(_minStock.text),
        compat: Value(_compat.text.trim().isEmpty ? null : _compat.text.trim()),
      );
      final ProductRow? result;
      try {
        result = await repo.add(companion);
      } catch (e) {
        _showSaveError(ServerErrorResolver.resolveCounterError(e));
        return;
      }
      if (!mounted) return;
      if (result == null) {
        _showSaveError(_partNoTaken(partNo));
        return;
      }
      _product = result;
      // Saved: the form is no longer the new product's (its picture may
      // turn it into the edit form), so the AI marks and warning go.
      _clearAi();
      _savedAny = true;
      _addKnown(result);
    } else {
      // Strip stock + partNo from the patch (parity with the JSX).
      final patch = ProductsCompanion(
        name: Value(name),
        nameTH: Value(nameTH),
        category: Value(_category!),
        brand: Value(_brand.text.trim()),
        price: Value(_fSell),
        cost: Value(_fCost),
        minStock: Value(int.parse(_minStock.text)),
        compat: Value(_compat.text.trim().isEmpty ? null : _compat.text.trim()),
      );
      final bool ok;
      try {
        ok = await repo.update(_product!.id, patch);
      } catch (e) {
        _showSaveError(ServerErrorResolver.resolveCounterError(e));
        return;
      }
      if (!mounted) return;
      if (!ok) {
        _showSaveError('เกิดข้อผิดพลาดในการบันทึก');
        return;
      }
    }
    if (_pendingJpeg != null) {
      await _uploadPendingImage(repo, next: next);
      return;
    }
    _done(next);
  }

  /// Saved (and its picture, if any): close, or for บันทึกและเพิ่มต่อ start
  /// the next product in place.
  void _done(bool next) {
    if (!mounted) return;
    if (next) {
      _resetForNext();
    } else {
      Navigator.of(context).pop(true);
    }
  }

  /// A fresh add for the next product: the brand is kept (a run of parts
  /// from one shelf); the rest goes back to how Add opens.
  void _resetForNext() {
    final saved = _product!;
    for (final c in [
      _partNo,
      _name,
      _nameTH,
      _compat,
      _cost,
      _freight,
      _price,
    ]) {
      c.clear();
    }
    _stock.text = '0';
    _minStock.text = '$_newMinStock';
    setState(() {
      _lastSaved = saved.name;
      _product = null;
      _pendingJpeg = null;
      _photoBusy = false;
      _imageFailed = false;
      _imageError = null;
      _saveError = null;
      _triedSave = false;
      _scanDup = null;
      _clearAi();
      _category = null;
      _categoryPicked = false;
      // The brand is carried over, not chosen for the next item: an AI paste
      // replaces or empties it until the owner edits it.
      _brandCarried = _brand.text.trim().isNotEmpty;
      _aiPhoto = null;
      _formGen++;
    });
    // Not when the scanner opens next: the keyboard would flash up.
    if (!_photoNext) _focus[_partNo]?.requestFocus();
    // The web build does not scroll a programmatically focused field into
    // view: show the top of the form (รหัสสินค้า), not the empty price box.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _formScroll.hasClients) _formScroll.jumpTo(0);
    });
  }

  /// What closing the dialog tells the list: reload when a product was
  /// added here (also one whose picture failed).
  bool get _closeResult => widget.product == null && (!_isNew || _savedAny);

  /// A camera scan into รหัสสินค้า (Add only): an existing code is said at
  /// once, with its Edit a tap away; a new one moves on to the name.
  void _onScanned(String scanned, {bool moveOn = true}) {
    final code = scanned.trim(); // BarcodeScanButton trims too
    if (code.isEmpty) return;
    final dup = _dupOf(code);
    setState(() {
      _partNo.text = code;
      _aiFilled.remove(_partNo);
      _pasted.remove(_partNoLabel);
      _scanDup = dup;
      _saveError = null;
    });
    if (dup == null && moveOn) _focusNext(_partNo);
  }

  /// The known product that already has part number [code], if any (the
  /// scan and the AI paste check alike).
  ProductRow? _dupOf(String code) {
    final lower = code.toLowerCase();
    return _known.where((x) => x.partNo.toLowerCase() == lower).firstOrNull;
  }

  /// No field marked จาก AI, no CHECK warning, no paste summary.
  void _clearAi() {
    _aiFilled.clear();
    _aiCategory = false;
    _pasted.clear();
    _aiUnsure.clear();
    _photoCode = null;
    _photoClearedBrand = false;
    _aiCheck = null;
    _aiSummary = null;
    _aiError = null;
    _aiRetry = null;
  }

  /// ถ่ายรูปให้ AI กรอก: the code first (scanned, unless it is there already),
  /// then one photo. The AI never supplies the code.
  Future<void> _photoFromCamera() async {
    final gen = _aiGen;
    if (_partNo.text.trim().isEmpty || _scanDup != null) {
      final code = await scanBarcode(context);
      if (!mounted || gen != _aiGen) return;
      if (code == null) {
        // Closed: type the code, then press the button again.
        _photoLoop = false;
        _focus[_partNo]?.requestFocus();
        return;
      }
      _onScanned(code, moveOn: false);
    }
    if (_codeTaken()) return;
    // Else the typed code gets its focus (and the keyboard) back, selected.
    FocusManager.instance.primaryFocus?.unfocus();
    Uint8List? raw;
    await showSalePhotoCamera(
      context,
      count: 0,
      limit: 1,
      hint: _aiCameraHint,
      onShot: (bytes) async {
        raw = bytes;
        return null;
      },
    );
    if (!mounted || gen != _aiGen) return;
    _photoLoop = raw != null;
    if (raw case final photo?) {
      _startPhoto();
      await _readPhoto(photo, again: _photoFromCamera);
    }
  }

  /// The same from a file. The picker must open inside the tap, so it cannot
  /// follow a scan: the code has to be there.
  Future<void> _photoFromFile() async {
    if (_partNo.text.trim().isEmpty) {
      _showSaveError('กรุณากรอกรหัสสินค้า');
      _focus[_partNo]?.requestFocus();
      return;
    }
    if (_codeTaken()) return;
    final gen = _aiGen;
    final Uint8List? raw;
    try {
      raw = await productPhotoPicker();
    } catch (e) {
      if (gen == _aiGen) _showPhotoError(e, _photoFromFile);
      return;
    }
    if (raw == null || !mounted || gen != _aiGen) return;
    _photoLoop = false;
    _startPhoto();
    await _readPhoto(raw, again: _photoFromFile);
  }

  /// A photo was taken for the code in the form now; nothing of one taken for
  /// another code stays under it.
  void _startPhoto() {
    if (_photoStale) _dropPhoto();
    _photoCode = _partNo.text.trim();
  }

  /// The fields a photo filled and the user has not touched since.
  Iterable<TextEditingController> get _photoFields => [
    if (!_pasted.contains(_nameLabel)) _name,
    if (!_pasted.contains(_nameTHLabel)) _nameTH,
    if (!_pasted.contains(_brandLabel)) _brand,
  ].where(_aiFilled.contains);
  bool get _photoCategory => _aiCategory && !_pasted.contains(_categoryLabel);

  /// Takes the photo and what it filled out of the form; typed and pasted
  /// values, and a picture picked by hand, stay.
  void _dropPhoto() {
    _abortPhoto();
    setState(() {
      for (final c in _photoFields.toList()) {
        c.clear();
        _aiFilled.remove(c);
      }
      if (_photoCategory) {
        _category = null;
        _aiCategory = false;
      }
      _aiUnsure.clear();
      _aiReading = false;
      _aiError = null;
      _aiRetry = null;
      _aiSummary = null;
      _aiPhoto = null;
      _photoCode = null;
    });
  }

  /// The code belongs to a product already: say so instead of taking a photo.
  bool _codeTaken() {
    final dup = _dupOf(_partNo.text.trim());
    if (dup != null) setState(() => _scanDup = dup);
    return dup != null;
  }

  /// Shrinks [raw], then sends it. [again] takes another photo.
  Future<void> _readPhoto(Uint8List raw, {required VoidCallback again}) async {
    final gen = ++_aiGen;
    setState(() {
      _aiReading = true;
      _aiError = null;
      _aiRetry = () => _readPhoto(raw, again: again);
      _aiSummary = null;
      // One decode at a time (Safari); บันทึก waits for the picture too.
      _photoBusy = true;
      // Nothing of the previous product stays under this one's photo.
      if (_brandCarried) {
        _brand.clear();
        _brandCarried = false;
        _photoClearedBrand = true;
      }
    });
    final Uint8List jpeg;
    try {
      jpeg = await _shrinks
          .run(raw, productPhotoShrinker)
          .timeout(photoShrinkTimeout);
    } catch (e) {
      // Only a timeout is worth the same photo again.
      if (gen == _aiGen) {
        _showPhotoError(e, e is TimeoutException ? _aiRetry : again);
      }
      return;
    } finally {
      if (mounted) setState(() => _photoBusy = false);
    }
    if (!mounted || gen != _aiGen) return;
    setState(() => _aiPhoto = jpeg);
    await _sendPhoto(jpeg, again: again);
  }

  Future<void> _sendPhoto(
    Uint8List jpeg, {
    required VoidCallback again,
  }) async {
    final gen = ++_aiGen;
    final abort = _aiAbort = Completer<void>();
    setState(() {
      _aiReading = true;
      _aiError = null;
      _aiRetry = () => _sendPhoto(jpeg, again: again);
    });
    final AiProductSuggestion answer;
    try {
      answer = await context.read<ProductsRepository>().suggestFromPhoto(
        jpeg,
        abort: abort.future,
      );
    } catch (e) {
      if (gen == _aiGen) {
        _aiDown = true;
        _showPhotoError(e, _aiRetry);
      }
      return;
    }
    if (!mounted || gen != _aiGen) return;
    _aiDown = false;
    if (answer.isEmpty) {
      // Whatever an earlier photo filled stays; the same photo again would
      // read no better.
      setState(() {
        _aiReading = false;
        _aiAbort = null;
        _aiError = _aiNothingRead;
        _aiRetry = again;
      });
      return;
    }
    _applySuggestion(answer);
  }

  void _showPhotoError(Object e, VoidCallback? retry) {
    if (!mounted) return;
    final off = e is PosException && e.code == 'AI_DISABLED';
    setState(() {
      _aiReading = false;
      _aiAbort = null;
      _aiError = e is TimeoutException
          ? productPhotoTimeoutMessage
          : ServerErrorResolver.resolveCounterError(e);
      _aiRetry = off ? null : retry;
      if (off) {
        _aiOn = false;
        _photoLoop = false;
      }
    });
  }

  void _abortPhoto() {
    _aiGen++;
    _aiAbort?.complete();
    _aiAbort = null;
  }

  /// Drops a photo still being read (ยกเลิก, a save or a paste): its answer
  /// never lands. The same photo can be sent again.
  void _stopPhoto() {
    _abortPhoto();
    if (!_aiReading) return;
    setState(() {
      _aiReading = false;
      _aiError = _aiStoppedNote;
    });
  }

  /// The photo's answer into the form. A value the user typed or pasted stays;
  /// one an earlier photo filled is replaced, or emptied. What the AI was
  /// unsure of or did not give is marked to check.
  void _applySuggestion(AiProductSuggestion s) {
    final filled = <String>[];
    final skipped = <String>[];
    final category = _categories.contains(s.category) ? s.category : null;

    void put(TextEditingController c, String? value, String label, String key) {
      if (!_pasted.contains(label) && _aiFilled.remove(c)) c.clear();
      final typed = c.text.trim();
      if (typed.isNotEmpty) {
        if (value != null && value != typed) skipped.add(label);
        return;
      }
      if (value != null) {
        c.text = value;
        // The user is in this field: typing replaces the AI's value.
        if (_focus[c]?.hasFocus ?? false) _selectAll(c);
        _aiFilled.add(c);
        filled.add(label);
      }
      if (value == null || s.unsure.contains(key)) _aiUnsure.add(label);
    }

    setState(() {
      _aiReading = false;
      _aiAbort = null;
      _aiRetry = null;
      // About the pasted fields, as long as one is left.
      if (_pasted.isEmpty) _aiCheck = null;
      _saveError = null;
      _aiUnsure.clear();
      put(_name, s.name, _nameLabel, 'name');
      put(_nameTH, s.nameTH, _nameTHLabel, 'nameTH');
      put(_brand, s.brand, _brandLabel, 'brand');
      if (_categoryPicked || _pasted.contains(_categoryLabel)) {
        if (category != null && category != _category) {
          skipped.add(_categoryLabel);
        }
      } else {
        _category = category;
        _aiCategory = category != null;
        if (category != null) filled.add(_categoryLabel);
        if (category == null || s.unsure.contains('category')) {
          _aiUnsure.add(_categoryLabel);
        }
      }
      _aiSummary = [
        if (filled.isNotEmpty)
          _aiFilledNote(filled)
        else if (skipped.isEmpty)
          _aiNothingRead,
        if (skipped.isNotEmpty) _aiSkippedNote(skipped),
        if (_photoClearedBrand && _brand.text.trim().isEmpty)
          _aiBrandClearedNote,
        if (s.category case final c? when category == null)
          _aiUnknownCategoryNote(c),
      ].join('\n');
      _photoClearedBrand = false;
    });
  }

  static const _partNoLabel = 'รหัสสินค้า';
  static const _nameLabel = 'ชื่อ (EN)';
  static const _nameTHLabel = 'ชื่อ (TH)';
  static const _brandLabel = 'แบรนด์';
  static const _categoryLabel = 'ประเภทสินค้า';

  /// วางข้อมูลจาก AI: the paste sheet, then [_applyAiPaste].
  Future<void> _openAiPaste() async {
    final r = await showDialog<AiProductPaste>(
      context: context,
      builder: (_) => _AiPasteDialog(categories: _categories),
    );
    if (r == null || !mounted || _saving || _photoBusy) return;
    _stopPhoto(); // its answer would land on the pasted values
    _applyAiPaste(r);
  }

  /// Fills only the empty fields (never what the owner typed or scanned),
  /// marks them, and says what was filled and what was skipped. Price, cost
  /// and stock are never touched; CHECK is shown, never saved.
  void _applyAiPaste(AiProductPaste r) {
    final filled = <String>[];
    final skipped = <String>[];
    final brandCleared = _brandCarried && r.brand.isEmpty;
    void put(TextEditingController c, String value, String label) {
      if (c == _brand && _brandCarried) {
        _brandCarried = false;
        c.clear();
      }
      if (value.isEmpty) return;
      if (c.text.trim().isNotEmpty) {
        skipped.add(label);
        return;
      }
      c.text = value;
      _aiFilled.add(c);
      _pasted.add(label);
      _aiUnsure.remove(label);
      filled.add(label);
    }

    setState(() {
      put(_partNo, r.partNo, 'รหัสสินค้า');
      // The same check as a scan: an existing code shows its note.
      if (_aiFilled.contains(_partNo)) _scanDup = _dupOf(_partNo.text.trim());
      put(_name, r.nameEn, 'ชื่อ (EN)');
      put(_nameTH, r.nameTh, 'ชื่อ (TH)');
      put(_brand, r.brand, 'แบรนด์');
      if (r.category.isNotEmpty && _categories.contains(r.category)) {
        if (_categoryPicked) {
          skipped.add('ประเภทสินค้า');
        } else {
          _category = r.category;
          _aiCategory = true;
          _pasted.add(_categoryLabel);
          _aiUnsure.remove(_categoryLabel);
          filled.add('ประเภทสินค้า');
        }
      }
      put(_compat, r.compat, 'ใช้กับรถรุ่น');
      _aiCheck = r.check.isEmpty ? null : r.check;
      _aiSummary = [
        filled.isEmpty ? _aiNothingNote : _aiFilledNote(filled),
        if (skipped.isNotEmpty) _aiSkippedNote(skipped),
        if (brandCleared) _aiBrandClearedNote,
        if (r.unknownCategory case final c?) _aiUnknownCategoryNote(c),
      ].join('\n');
      _saveError = null;
    });
  }

  /// The new product's picture, after add(): closes the dialog when it is
  /// up; otherwise the dialog stays open as the product's edit form, with the
  /// banner. A retry sends the same JPEG (the same idempotency key).
  Future<void> _uploadPendingImage(
    ProductsRepository repo, {
    bool next = false,
  }) async {
    final jpeg = _pendingJpeg!;
    setState(() {
      _uploadingImage = true;
      _imageError = null;
    });
    try {
      await repo.setImage(_product!.id, jpeg);
    } catch (e) {
      // ApiClient's own timeout ends a hung upload. The picture may have
      // landed anyway (a pull wrote the key meanwhile): then it is done.
      final row = await repo.getById(_product!.id);
      if (!mounted) return;
      if (row?.imageKey == null) {
        setState(() {
          _uploadingImage = false;
          _imageFailed = true;
          _imageError = ServerErrorResolver.resolveCounterError(e);
        });
        return;
      }
    }
    _pendingJpeg = null;
    if (mounted) setState(() => _uploadingImage = false);
    _done(next);
  }

  /// ลบ: the list's confirm opens over this dialog; deleted → close, refused
  /// → say why here.
  Future<void> _deleteProduct() async {
    final onDelete = widget.onDelete;
    if (onDelete == null || _saving || _photoBusy || _deleting) return;
    setState(() {
      _deleting = true;
      _saveError = null;
    });
    var deleted = false;
    try {
      deleted = await onDelete(_showSaveError);
    } catch (e) {
      // A throw (the delete or the reload after it): say why here, and ลบ
      // works again.
      _showSaveError(ServerErrorResolver.resolveCounterError(e));
    } finally {
      if (mounted && !deleted) setState(() => _deleting = false);
    }
    // false: the list already reloaded after the delete.
    if (deleted && mounted) Navigator.of(context).pop(false);
  }

  Future<void> _retryImage() async {
    if (_saving) return;
    final repo = context.read<ProductsRepository>();
    setState(() => _saving = true);
    try {
      await _uploadPendingImage(repo);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  // agent ร่าง — new, awaiting owner approval (PR #829).
  static const _countsHint = 'กรุณากรอกจำนวนสต็อกและสต็อกขั้นต่ำ';

  // agent ร่าง — owner approval
  static const _categoryHint = 'กรุณาเลือกประเภทสินค้า';

  bool get _categoryMissing => (_category ?? '').isEmpty;

  /// Stock (new product only — it is locked on edit) or min stock is blank.
  bool get _countsMissing =>
      (_isNew && _stock.text.trim().isEmpty) || _minStock.text.trim().isEmpty;

  /// The save was refused: say why above the buttons; the form keeps every
  /// typed value.
  void _showSaveError(String msg) {
    if (mounted) setState(() => _saveError = msg);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final partNoMissing = _triedSave && _partNo.text.trim().isEmpty;
    final nameMissing =
        _triedSave && productNameOrThai(_name.text, _nameTH.text).isEmpty;
    final narrow = MediaQuery.sizeOf(context).width < AppBreakpoints.compact;
    return Dialog(
      insetPadding: EdgeInsets.symmetric(
        horizontal: narrow ? 12 : 40,
        vertical: 24,
      ),
      // iPad keyboard: shrink above it at once (the default 100 ms animation
      // shrinks it after the focused field was scrolled into view, leaving
      // the field under the footer), and on touch platforms sit at the top so
      // a keyboard that reports no inset (floating/split) still leaves the
      // form's top visible.
      insetAnimationDuration: Duration.zero,
      alignment: formDialogAlignment(),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 660, maxHeight: 720),
        // Title and the บันทึก / ยกเลิก buttons stay put; only the form
        // scrolls, so saving never needs a scroll to the bottom.
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 20, 12, 8),
              child: Row(
                children: [
                  Icon(
                    _addFlow ? Icons.add_box_outlined : Icons.edit_note,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _addFlow ? 'เพิ่มสินค้าใหม่' : 'แก้ไขสินค้า',
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: SingleChildScrollView(
                controller: _formScroll,
                padding: const EdgeInsets.fromLTRB(24, 16, 24, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
              // Add only: fill the empty fields from an AI's answer.
              if (_isNew) ..._aiPasteBlock(theme),
              // The picture (API build only). A new product's is kept here
              // until บันทึก sends it — also while that upload runs or after
              // it failed (never the edit-mode editor with a PUT of its own).
              ProductImageEditor(
                // A new key per reset: the next product starts with no
                // picture of the last one.
                key: ValueKey(_formGen),
                product: _isNew || _imageFailed || _pendingJpeg != null
                    ? null
                    : _product,
                onChanged: () => widget.onImageChanged(),
                onPicked: (jpeg) => _pendingJpeg = jpeg,
                // Not once the product is saved: only its upload is left then.
                onCleared: _isNew ? () => _pendingJpeg = null : null,
                shrinks: _shrinks,
                onBusyChanged: (busy) {
                  if (mounted) setState(() => _photoBusy = busy);
                },
                // Not while ลบ runs: a PUT racing the DELETE would 404 or
                // leave the deleted product an orphan picture.
                enabled:
                    !_saving && !_uploadingImage && !_deleting && !_photoBusy,
                photo: _aiPhoto,
              ),
              // Two columns that fill the dialog (one below 560 px): each
              // field used to be capped at 300 px, and 2 × 300 + 16 never fit
              // the 612 px content width, so every field sat alone on half a
              // row (#476).
              LayoutBuilder(
                builder: (context, c) {
                  final w = c.maxWidth >= 560
                      ? ((c.maxWidth - 16) / 2).floorToDouble()
                      : c.maxWidth;
                  return Wrap(
                    spacing: 16,
                    runSpacing: 20,
                    children: [
                      SizedBox(
                        width: c.maxWidth,
                        child: _sectionTitle('ข้อมูลสินค้า'), // owner-ratified 2026-10-12
                      ),
                      SizedBox(
                        width: c.maxWidth,
                        child: _field(
                          'รหัสสินค้า',
                          _partNo,
                          enabled: _isNew,
                          required: _isNew,
                          error: partNoMissing ? 'จำเป็นต้องกรอก' : null,
                          hint: _isNew
                              ? null
                              : 'รหัสไม่สามารถแก้ไขได้ (ผูกกับประวัติการขาย)',
                          // Camera scan fills the part number (new product only).
                          suffix: _isNew
                              ? BarcodeScanButton(onScanned: _onScanned)
                              : null,
                        ),
                      ),
                      if (_scanDup case final dup?)
                        SizedBox(
                          width: c.maxWidth,
                          child: _scanDupNote(dup),
                        ),
                      if (_photoStale)
                        SizedBox(width: c.maxWidth, child: _photoStaleNote()),
                      // Either name is enough, so the pair is marked once.
                      SizedBox(
                        width: c.maxWidth,
                        child: Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text: '* ',
                                style: TextStyle(
                                  color: AppTones.of(context).danger,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              TextSpan(text: _nameHint),
                            ],
                          ),
                          key: const Key('product-name-pair-label'),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: nameMissing
                                ? AppTones.of(context).danger
                                : theme.colorScheme.secondary,
                            fontWeight: nameMissing ? FontWeight.w700 : null,
                          ),
                        ),
                      ),
                      SizedBox(
                        width: w,
                        child: _field(
                          'ชื่อ (EN)',
                          _name,
                          // Red border only; the line above says why.
                          error: nameMissing ? '' : null,
                        ),
                      ),
                      SizedBox(
                        width: w,
                        child: _field(
                          'ชื่อ (TH)',
                          _nameTH,
                          error: nameMissing ? '' : null,
                        ),
                      ),
                      SizedBox(
                        width: w,
                        child: _field('แบรนด์', _brand, suggestions: _brands),
                      ),
                      SizedBox(
                        width: w,
                        child: _categoryField(theme),
                      ),
                      // ราคาขาย, ราคาทุน + ค่าขนส่ง and the margin, right
                      // after the category (owner 2026-11-30).
                      SizedBox(
                        width: c.maxWidth,
                        child: _priceCalcBox(theme),
                      ),
                      SizedBox(
                        width: c.maxWidth,
                        child: _sectionTitle('จำนวนในคลัง'), // owner-ratified 2026-10-12
                      ),
                      SizedBox(
                        width: w,
                        child: _field(
                          'สต็อก',
                          _stock,
                          enabled: _isNew,
                          wholeNumber: true,
                          error: _triedSave && _isNew && _stock.text.trim().isEmpty
                              ? ''
                              : null,
                          hint: _isNew
                              ? null
                              : 'ใช้ปุ่ม "ปรับสต็อก" เพื่อเปลี่ยนสต็อกอย่างถูกต้อง',
                        ),
                      ),
                      // The less-used fields, last.
                      SizedBox(
                        width: c.maxWidth,
                        child: _sectionTitle(_moreInfoTitle),
                      ),
                      SizedBox(
                        width: c.maxWidth,
                        child: _field(
                          'ใช้กับรถรุ่น',
                          _compat,
                          // owner-ratified 2026-10-12 — the vehicle search reads this text.
                          hint: 'เช่น Toyota Hilux 2015-2020, Isuzu D-Max',
                        ),
                      ),
                      SizedBox(
                        width: w,
                        child: _field(
                          'สต็อกขั้นต่ำ',
                          _minStock,
                          wholeNumber: true,
                          error: _triedSave && _minStock.text.trim().isEmpty
                              ? ''
                              : null,
                        ),
                      ),
                    ],
                  );
                },
              ),
                  ],
                ),
              ),
            ),
            const Divider(height: 1),
            if (_imageFailed) _imageFailedBox(theme),
            if (_lastSaved case final name?)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 10, 24, 0),
                child: Row(
                  children: [
                    Icon(
                      Icons.check_circle,
                      size: 18,
                      color: AppTones.of(context).success,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _savedNote(name),
                        key: const Key('product-saved-note'),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AppTones.of(context).success,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            // Here too: the marks scroll away before บันทึก is pressed.
            if (_aiUnsure.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 10, 24, 0),
                child: Row(
                  children: [
                    Icon(
                      Icons.warning_amber,
                      size: 18,
                      color: AppTones.of(context).warning,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _aiUnsureNote(_aiUnsure),
                        key: const Key('ai-unsure-note'),
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ],
                ),
              ),
            if (_saveError != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 10, 24, 0),
                child: Text(
                  _saveError!,
                  key: const Key('product-save-error'),
                  style: TextStyle(
                    color: AppTones.of(context).danger,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 16),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  // Edit only: ลบ moved here from the list's row/card (owner
                  // 2026-11-30), disabled offline as it was there. Far left,
                  // apart from ยกเลิก / บันทึก, so a missed tap never lands on
                  // it; not during a picture upload (the PUT would race the
                  // DELETE).
                  if (widget.onDelete != null) ...[
                    SyncStatusBuilder(
                      builder: (context, _, isDegraded) => TextButton.icon(
                        key: const Key('product-delete'),
                        style: TextButton.styleFrom(
                          foregroundColor: AppTones.of(context).danger,
                          minimumSize: const Size(0, 48),
                        ),
                        onPressed:
                            isDegraded ||
                                _saving ||
                                _uploadingImage ||
                                _photoBusy ||
                                _deleting
                            ? null
                            : _deleteProduct,
                        icon: const Icon(Icons.delete_outline, size: 20),
                        label: const Text('ลบ'),
                      ),
                    ),
                    const SizedBox(width: 24),
                  ],
                  Expanded(
              // Wraps on a narrow (split view) dialog instead of overflowing.
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 48),
                    ),
                    // A product saved here (its picture failed, or by
                    // บันทึกและเพิ่มต่อ) is in the list now: reload it even
                    // on ยกเลิก.
                    onPressed: () => Navigator.of(context).pop(_closeResult),
                    child: const Text('ยกเลิก'),
                  ),
                  // Add only (never once the form turned into an edit after
                  // a failed picture): save, then the next product.
                  if (widget.product == null && _addFlow)
                    OutlinedButton.icon(
                      key: const Key('product-save-next'),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 48),
                      ),
                      onPressed: _saving || _photoBusy
                          ? null
                          : () => _save(next: true),
                      icon: _saveIcon(_savingNext, Icons.playlist_add),
                      label: Text(
                        _uploadingImage && _savingNext
                            ? _uploadingImageLabel
                            : _saveNextLabel,
                      ),
                    ),
                  FilledButton.icon(
                    key: const Key('product-save'),
                    style: FilledButton.styleFrom(
                      backgroundColor: AppTones.of(context).action,
                      foregroundColor: AppTones.of(context).onAction,
                      minimumSize: const Size(0, 48),
                    ),
                    onPressed: _saving || _photoBusy || _deleting
                        ? null
                        : _save,
                    icon: _saveIcon(_saving && !_savingNext, Icons.check),
                    label: Text(
                      _uploadingImage && !_savingNext
                          ? _uploadingImageLabel
                          : 'บันทึก',
                    ),
                  ),
                ],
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

  /// Top of the Add form: fill from a photo (only when the server can) and
  /// วางข้อมูลจาก AI, how the photo is doing, the AI's CHECK warning and what
  /// the last answer filled.
  List<Widget> _aiPasteBlock(ThemeData theme) => [
    Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        if (_aiOn) ...[
          FilledButton.icon(
            key: const Key('ai-photo-camera'),
            style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
            onPressed: _aiHeld || _aiReading ? null : _photoFromCamera,
            icon: const Icon(Icons.photo_camera_outlined, size: 20),
            label: const Text(_aiPhotoLabel),
          ),
          OutlinedButton.icon(
            key: const Key('ai-photo-file'),
            style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
            onPressed: _aiHeld || _aiReading ? null : _photoFromFile,
            icon: const Icon(Icons.photo_library_outlined, size: 20),
            label: const Text(_aiPhotoFileLabel),
          ),
        ],
        OutlinedButton.icon(
          key: const Key('ai-paste-open'),
          style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
          onPressed: _aiHeld ? null : _openAiPaste,
          icon: const Icon(Icons.auto_awesome, size: 20),
          label: const Text(_aiPasteLabel),
        ),
      ],
    ),
    if (_aiOn)
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(_aiPhotoPrivacyNote, style: theme.textTheme.bodySmall),
      ),
    if (_aiReading)
      Padding(
        key: const Key('ai-photo-reading'),
        padding: const EdgeInsets.only(top: 8),
        child: Row(
          children: [
            const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    _aiReadingNote,
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  Text(_aiSlowNote, style: theme.textTheme.bodySmall),
                ],
              ),
            ),
            TextButton(
              key: const Key('ai-photo-cancel'),
              style: TextButton.styleFrom(minimumSize: const Size(0, 48)),
              onPressed: _stopPhoto,
              child: const Text('ยกเลิก'),
            ),
          ],
        ),
      )
    else if (_aiError case final e?)
      Padding(
        key: const Key('ai-photo-error'),
        padding: const EdgeInsets.only(top: 8),
        child: Row(
          children: [
            Icon(Icons.info_outline, color: AppTones.of(context).warning),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                e,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            if (_aiRetry case final retry?) ...[
              const SizedBox(width: 8),
              FilledButton.tonalIcon(
                key: const Key('ai-photo-retry'),
                style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
                onPressed: _aiHeld ? null : retry,
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('ลองอีกครั้ง'),
              ),
            ],
          ],
        ),
      )
    else if (_aiOn && _aiSummary == null)
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(_aiPhotoHint, style: theme.textTheme.bodySmall),
      ),
    if (_photoClearedBrand &&
        _brand.text.trim().isEmpty &&
        (_aiReading || _aiError != null))
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(
          _aiPhotoBrandClearedNote,
          key: const Key('ai-photo-brand-cleared'),
          style: theme.textTheme.bodySmall,
        ),
      ),
    if (_aiCheck case final check?)
      Container(
        key: const Key('ai-paste-check'),
        margin: const EdgeInsets.only(top: 10),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: AppTones.of(context).warning.withValues(alpha: 0.12),
          border: Border.all(color: AppTones.of(context).warning),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.warning_amber, color: AppTones.of(context).warning),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                check,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
      ),
    if (_aiSummary case final note?)
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(
          note,
          key: const Key('ai-paste-summary'),
          style: theme.textTheme.bodySmall,
        ),
      ),
    const SizedBox(height: 12),
  ];

  /// The AI buttons are off: a save, a delete or a photo being shrunk.
  bool get _aiHeld => _saving || _uploadingImage || _deleting || _photoBusy;

  Widget _saveIcon(bool busy, IconData icon) => busy
      ? const SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(strokeWidth: 2),
        )
      : Icon(icon, size: 20);

  /// The scanned code is taken: say so (the same words add() refuses with)
  /// and offer that product's Edit.
  Widget _scanDupNote(ProductRow dup) {
    return Row(
      key: const Key('product-scan-duplicate'),
      children: [
        Expanded(
          child: Text(
            _partNoTaken(_partNo.text),
            style: TextStyle(
              color: AppTones.of(context).danger,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(width: 8),
        OutlinedButton.icon(
          key: const Key('product-scan-open-existing'),
          style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)),
          onPressed: _saving
              ? null
              : () {
                  widget.onOpenExisting?.call(dup);
                  Navigator.of(context).pop(_closeResult);
                },
          icon: const Icon(Icons.edit, size: 18),
          label: const Text('แก้ไข'),
        ),
      ],
    );
  }

  /// The code is not the one the photo was taken for.
  Widget _photoStaleNote() {
    return Row(
      key: const Key('ai-photo-stale'),
      children: [
        Icon(Icons.warning_amber, color: AppTones.of(context).warning),
        const SizedBox(width: 8),
        const Expanded(
          child: Text(
            _aiStaleNote,
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
        const SizedBox(width: 8),
        OutlinedButton.icon(
          key: const Key('ai-photo-stale-clear'),
          style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
          onPressed: _aiHeld ? null : _dropPhoto,
          icon: const Icon(Icons.clear, size: 18),
          label: const Text(_aiStaleClearLabel),
        ),
      ],
    );
  }

  static List<String> _brandsOf(List<ProductRow> products) {
    final seen = <String>{};
    final out = <String>[];
    for (final p in products) {
      final b = p.brand.trim();
      if (b.isNotEmpty && seen.add(b.toLowerCase())) out.add(b);
    }
    out.sort(_byLower);
    return out;
  }

  static int _byLower(String a, String b) =>
      a.toLowerCase().compareTo(b.toLowerCase());

  /// A product saved here: known to the scan check, its brand suggested.
  void _addKnown(ProductRow p) {
    _known.add(p);
    final b = p.brand.trim();
    final lower = b.toLowerCase();
    if (b.isEmpty || _brands.any((x) => x.toLowerCase() == lower)) return;
    final i = _brands.indexWhere((x) => _byLower(x, b) > 0);
    _brands.insert(i < 0 ? _brands.length : i, b);
  }

  /// The product is saved, its picture is not: retry the same picture, or
  /// close and add it later from แก้ไขสินค้า.
  Widget _imageFailedBox(ThemeData theme) {
    return Container(
      key: const Key('product-image-failed'),
      margin: const EdgeInsets.fromLTRB(24, 10, 24, 0),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTones.of(context).danger.withValues(alpha: 0.08),
        border: Border.all(color: AppTones.of(context).danger.withValues(alpha: 0.4)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _imageFailedBanner,
            style: TextStyle(
              color: AppTones.of(context).danger,
              fontWeight: FontWeight.w700,
            ),
          ),
          if (_imageError != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(_imageError!, style: theme.textTheme.bodySmall),
            ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.tonalIcon(
                key: const Key('product-image-failed-retry'),
                onPressed: _saving || _photoBusy ? null : _retryImage,
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('ลองอีกครั้ง'),
              ),
              TextButton(
                key: const Key('product-image-failed-skip'),
                onPressed: _saving ? null : () => Navigator.of(context).pop(true),
                child: const Text(_skipImageLabel),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _sectionTitle(String text) {
    final theme = Theme.of(context);
    return Text(
      text,
      style: theme.textTheme.titleSmall?.copyWith(
        fontWeight: FontWeight.w800,
        color: theme.colorScheme.primary,
      ),
    );
  }

  Widget _field(
    String label,
    TextEditingController ctrl, {
    bool enabled = true,
    bool wholeNumber = false,
    bool required = false,
    String? hint,
    String? error,
    Widget? suffix,
    List<String>? suggestions,
  }) {
    final theme = Theme.of(context);
    final fromAi = _aiFilled.contains(ctrl);
    final unsure = _aiUnsure.contains(label);
    final aiMark = unsure
        ? (fromAi ? _aiUnsureMark : _aiBlankMark)
        : (fromAi ? _aiFilledMark : null);
    Widget input = TextField(
      controller: ctrl,
      enabled: enabled,
      // A save is running: what is typed now would be lost to the reset
      // (บันทึกและเพิ่มต่อ) or not be saved.
      readOnly: _saving,
      focusNode: _focus[ctrl],
      textInputAction: TextInputAction.next,
      onEditingComplete: () => _focusNext(ctrl),
      // A count: digits only, so what the field shows is what is saved
      // ("12.5" / "1,000" used to show and save as 0).
      keyboardType: wholeNumber ? TextInputType.number : null,
      inputFormatters: wholeNumber
          ? [FilteringTextInputFormatter.digitsOnly]
          : null,
      // Re-check the marked fields as the user fixes them; an edit also
      // clears the last refusal (and a scanned code's "already exists").
      onChanged: (_) => setState(() {
        _saveError = null;
        _aiFilled.remove(ctrl);
        _aiUnsure.remove(label);
        _pasted.remove(label);
        if (ctrl == _brand) _brandCarried = false;
        if (ctrl == _partNo) _scanDup = null;
      }),
      decoration: InputDecoration(
        isDense: true,
        border: const OutlineInputBorder(),
        enabledBorder: aiMark != null ? _aiBorder : null,
        filled: unsure ? true : null,
        fillColor: unsure ? _aiUnsureFill : null,
        helperText: aiMark ?? hint,
        helperStyle: aiMark != null ? _aiMarkStyle(context) : null,
        helperMaxLines: 2,
        errorText: error,
        errorMaxLines: 2,
        suffixIcon: suffix,
      ),
    );
    if (suggestions != null) {
      final field = input;
      // Free text stays: Next/Return only moves on (never picks a
      // suggestion); a tap on one fills it in.
      input = RawAutocomplete<String>(
        textEditingController: ctrl,
        focusNode: _focus[ctrl],
        optionsViewOpenDirection: OptionsViewOpenDirection.mostSpace,
        // A pick does not fire onChanged: clear the last refusal here too.
        onSelected: (_) => setState(() {
          _saveError = null;
          _aiFilled.remove(ctrl);
          _aiUnsure.remove(label);
          _pasted.remove(label);
          if (ctrl == _brand) _brandCarried = false;
        }),
        optionsBuilder: (v) {
          final q = v.text.trim().toLowerCase();
          if (q.isEmpty) return const <String>[];
          return suggestions.where(
            (b) => b.toLowerCase().contains(q) && b != v.text.trim(),
          );
        },
        fieldViewBuilder: (_, _, _, _) => field,
        optionsViewBuilder: (context, onSelected, options) => Material(
          elevation: 4,
          borderRadius: BorderRadius.circular(8),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 220),
            child: SizedBox(
              width: double.infinity,
              child: ListView(
                padding: EdgeInsets.zero,
                shrinkWrap: true,
                children: [
                  for (final o in options)
                    InkWell(
                      key: Key('brand-option-$o'),
                      onTap: () => onSelected(o),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 12,
                        ),
                        child: Text(o),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text.rich(
          TextSpan(
            text: label,
            children: [
              if (required)
                TextSpan(
                  text: ' *',
                  style: TextStyle(
                    color: AppTones.of(context).danger,
                    fontWeight: FontWeight.w800,
                  ),
                ),
            ],
          ),
          style: theme.textTheme.labelMedium,
        ),
        const SizedBox(height: 4),
        input,
      ],
    );
  }

  Widget _categoryField(ThemeData theme) {
    final unsure = _aiUnsure.contains(_categoryLabel);
    final aiMark = unsure
        ? (_aiCategory ? _aiUnsureMark : _aiBlankMark)
        : (_aiCategory ? _aiFilledMark : null);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text.rich(
          TextSpan(
            text: 'ประเภทสินค้า',
            children: [
              TextSpan(
                text: ' *',
                style: TextStyle(
                  color: AppTones.of(context).danger,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
          style: theme.textTheme.labelMedium,
        ),
        const SizedBox(height: 4),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: DropdownButtonFormField<String>(
                initialValue: _categoryMissing ? null : _category,
                isDense: true,
                decoration: InputDecoration(
                  isDense: true,
                  border: const OutlineInputBorder(),
                  enabledBorder: aiMark != null ? _aiBorder : null,
                  filled: unsure ? true : null,
                  fillColor: unsure ? _aiUnsureFill : null,
                  hintText: 'เลือก…', // agent ร่าง — owner approval
                  errorText: _triedSave && _categoryMissing
                      ? 'จำเป็นต้องกรอก'
                      : null,
                  helperText: aiMark,
                  helperStyle: _aiMarkStyle(context),
                ),
                // A product's own category stays listed after it was deleted.
                items: [
                  if (!_categoryMissing && !_categories.contains(_category))
                    _category!,
                  ..._categories,
                ]
                    .map((c) => DropdownMenuItem(value: c, child: Text(c)))
                    .toList(),
                onChanged: (v) => setState(() {
                  _category = v ?? _category;
                  _categoryPicked = true;
                  _aiCategory = false;
                  _aiUnsure.remove(_categoryLabel);
                  _pasted.remove(_categoryLabel);
                  _saveError = null;
                }),
              ),
            ),
            const SizedBox(width: 6),
            SizedBox(
              width: 96,
              child: TextField(
                controller: _newCatCtrl,
                decoration: const InputDecoration(
                  isDense: true,
                  hintText: 'ใหม่…',
                  border: OutlineInputBorder(),
                ),
                onSubmitted: (_) => _addCat(),
              ),
            ),
            const SizedBox(width: 4),
            IconButton.filled(
              style: IconButton.styleFrom(
                backgroundColor: AppTones.of(context).action,
                foregroundColor: AppTones.of(context).onAction,
              ),
              onPressed: _addCat,
              icon: const Icon(Icons.add, size: 18),
            ),
          ],
        ),
      ],
    );
  }

  Widget _priceCalcBox(ThemeData theme) {
    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: Border.all(
          color: _marginColor.withValues(alpha: 0.5),
          width: 2,
        ),
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: _marginColor.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.analytics, color: _marginColor),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  'คำนวณราคา + กำไร (VAT ${_numText(_taxRate)}% อัตโนมัติ)',
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: _marginColor,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          // ราคาขาย first, then ราคาทุน with ค่าขนส่ง beside it (owner
          // 2026-11-30); a Row, so ค่าขนส่ง never wraps away from ราคาทุน.
          Align(
            alignment: Alignment.centerLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 396),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  _calcInput('ราคาขาย ฿ (รวม VAT)', _price, accent: true),
                  // A warning only: a ฿0 price still saves (owner's call).
                  if (_fSell == 0)
                    Padding(
                      key: Key('product-price-unset'),
                      padding: EdgeInsets.only(top: 4),
                      child: Text(_priceUnsetLabel, style: _priceUnsetStyle(context)),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Flexible(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 190),
                  child: _calcInput('ราคาทุน ฿', _cost),
                ),
              ),
              const SizedBox(width: 16),
              Flexible(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 190),
                  child: _calcInput('ค่าขนส่ง ฿', _freight),
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          Container(
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerLowest,
              border: Border.all(
                color: theme.dividerColor.withValues(alpha: 0.3),
              ),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Wrap(
              alignment: WrapAlignment.spaceEvenly,
              children: [
                _statCell(
                  'ต้นทุนรวม',
                  baht2(_fTotalCost),
                  theme.colorScheme.onSurface,
                ),
                _statCell(
                  'ราคาสุทธิ',
                  baht2(_fNetSell),
                  theme.colorScheme.onSurface,
                ),
                _statCell(
                  'กำไร',
                  _costMissing ? '—' : baht2(_fProfit),
                  _costMissing
                      ? AppTones.of(context).muted
                      : _fProfit >= 0
                      ? AppTones.of(context).success
                      : AppTones.of(context).danger,
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'กำไร %', // agent ร่าง — owner approval
                        style: TextStyle(
                          fontSize: 13,
                          color: theme.colorScheme.secondary,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _fMargin != null
                            ? '${_fMargin!.toStringAsFixed(1)}%'
                            : '—',
                        style: TextStyle(
                          fontSize: 28,
                          height: 1.1,
                          fontWeight: FontWeight.w900,
                          color: _marginColor,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: _marginColor.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          _marginLabel,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: _marginColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _statCell(String label, String value, Color color) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 13,
              color: Theme.of(context).colorScheme.secondary,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  Widget _calcInput(
    String label,
    TextEditingController ctrl, {
    bool accent = false,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: Theme.of(context).textTheme.labelSmall),
        const SizedBox(height: 4),
        TextField(
          controller: ctrl,
          focusNode: _focus[ctrl],
          readOnly: _saving,
          textInputAction: TextInputAction.next,
          onEditingComplete: () => _focusNext(ctrl),
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          // Baht: "1,200" keeps its digits instead of saving as 0.
          inputFormatters: moneyInputFormatters,
          textAlign: TextAlign.right,
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
          decoration: InputDecoration(
            isDense: true,
            hintText: '0',
            border: OutlineInputBorder(
              borderSide: accent
                  ? BorderSide(color: _marginColor, width: 2)
                  : const BorderSide(),
            ),
            enabledBorder: accent
                ? OutlineInputBorder(
                    borderSide: BorderSide(color: _marginColor, width: 2),
                  )
                : null,
          ),
          onChanged: (_) => setState(() => _saveError = null),
        ),
      ],
    );
  }
}

// ── Adjust stock dialog ──────────────────────────────────────────────────────
class _AdjustStockDialog extends StatefulWidget {
  final ProductRow product;
  const _AdjustStockDialog({required this.product});
  @override
  State<_AdjustStockDialog> createState() => _AdjustStockDialogState();
}

class _AdjustStockDialogState extends State<_AdjustStockDialog> {
  final _delta = TextEditingController();
  final _note = TextEditingController();

  @override
  void dispose() {
    _delta.dispose();
    _note.dispose();
    super.dispose();
  }

  /// A quick-step button: adds [n] to what is typed (blank counts as 0) and
  /// writes it back with its sign, exactly as if the user had typed it.
  void _bump(int n) {
    final next = (int.tryParse(_delta.text) ?? 0) + n;
    final text = next > 0 ? '+$next' : '$next';
    setState(() {
      _saveError = null;
      _delta.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
    });
  }

  /// A save is running: a second tap on บันทึก is ignored (the Drift build
  /// would apply the delta twice).
  bool _saving = false;

  /// Why the last save was refused, shown above the buttons (a SnackBar is
  /// hidden under the dialog while the keyboard is up).
  String? _saveError;

  Future<void> _save() async {
    final d = int.tryParse(_delta.text);
    if (d == null || _saving) return;
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      await context.read<ProductsRepository>().adjustStock(
        widget.product.id,
        d,
        d > 0 ? 'adjustment-in' : 'adjustment-out',
        _note.text.isEmpty ? 'Manual adjustment' : _note.text,
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _saveError = ServerErrorResolver.resolveCounterError(e);
        });
      }
      return;
    }
    if (mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = widget.product;
    final d = int.tryParse(_delta.text);
    final after = d == null ? null : (p.stock + d < 0 ? 0 : p.stock + d);

    return Dialog(
      // iPad keyboard: shrink above it at once (see _ProductEditDialog).
      insetAnimationDuration: Duration.zero,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        // Scrolls under whole-screen zoom instead of overflowing.
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'ปรับสต็อก',
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      p.name,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Text(
                    p.partNo,
                    style: TextStyle(
                      color: AppTones.of(context).muted,
                      fontSize: 14,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Container(
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainer,
                  border: Border.all(color: theme.dividerColor),
                  borderRadius: BorderRadius.circular(8),
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'สต็อกปัจจุบัน',
                      style: TextStyle(
                        color: theme.colorScheme.secondary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      '${p.stock}',
                      style: const TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Text(
                'จำนวนที่ปรับ (+ เพิ่ม / - ลด)',
                style: theme.textTheme.labelMedium,
              ),
              const SizedBox(height: 4),
              TextField(
                controller: _delta,
                // Not on a phone: the keyboard would cover the ± steps.
                autofocus:
                    MediaQuery.sizeOf(context).width >= AppBreakpoints.compact,
                keyboardType: const TextInputType.numberWithOptions(
                  signed: true,
                ),
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 22),
                decoration: const InputDecoration(
                  isDense: true,
                  hintText: '+10 หรือ -3',
                  border: OutlineInputBorder(),
                ),
                onChanged: (_) => setState(() => _saveError = null),
              ),
              const SizedBox(height: 8),
              // Big ± steps: no need to type a minus sign on a phone keypad.
              Wrap(
                spacing: 6,
                runSpacing: 6,
                alignment: WrapAlignment.center,
                children: [
                  for (final n in const [-10, -5, -1, 1, 5, 10])
                    OutlinedButton(
                      key: Key('adjust-step-$n'),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(52, 44),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        foregroundColor: n < 0
                            ? AppTones.of(context).danger
                            : AppTones.of(context).success,
                      ),
                      onPressed: () => _bump(n),
                      child: Text(
                        n > 0 ? '+$n' : '$n',
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Text('หมายเหตุ', style: theme.textTheme.labelMedium),
              const SizedBox(height: 4),
              TextField(
                controller: _note,
                onChanged: (_) {
                  if (_saveError != null) setState(() => _saveError = null);
                },
                decoration: const InputDecoration(
                  isDense: true,
                  hintText: 'เหตุผลในการปรับ…',
                  border: OutlineInputBorder(),
                ),
              ),
              if (after != null) ...[
                const SizedBox(height: 12),
                Container(
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainer,
                    border: Border.all(color: theme.dividerColor),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(
                        child: Text(
                          'สต็อกหลังปรับ',
                          style: TextStyle(color: theme.colorScheme.secondary),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            '${p.stock} → $after',
                            style: TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.w800,
                              color: after <= p.minStock
                                  ? AppTones.of(context).warning
                                  : AppTones.of(context).success,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                // The store clamps a manual cut at 0 — say so before saving.
                if (d != null && p.stock + d < 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      'ลดได้มากสุด ${p.stock} ชิ้น — สต็อกจะเหลือ 0', // owner-ratified 2026-10-12
                      style: TextStyle(
                        color: AppTones.of(context).warning,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
              ],
              if (_saveError != null) ...[
                const SizedBox(height: 12),
                Text(
                  _saveError!,
                  key: const Key('adjust-save-error'),
                  style: TextStyle(
                    color: AppTones.of(context).danger,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  OutlinedButton(
                    onPressed: () => Navigator.of(context).pop(false),
                    child: const Text('ยกเลิก'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: AppTones.of(context).action,
                      foregroundColor: AppTones.of(context).onAction,
                    ),
                    // Nothing to save until a whole number is typed (_save
                    // would return early anyway), nor while a save runs.
                    onPressed: d == null || _saving ? null : _save,
                    child: const Text('บันทึก'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// PRICE CALC TAB
// ─────────────────────────────────────────────────────────────────────────────
class _PriceCalcTab extends StatefulWidget {
  const _PriceCalcTab();
  @override
  State<_PriceCalcTab> createState() => _PriceCalcTabState();
}

class _PriceCalcResult {
  final double totalCost, netSell, profit;

  /// Null while no cost is entered: there is nothing to judge yet.
  final double? margin;
  _PriceCalcResult(this.totalCost, this.netSell, this.profit, this.margin);
}

class _PriceCalcTabState extends State<_PriceCalcTab> {
  final _cost = TextEditingController();
  final _freight = TextEditingController();
  final _retail = TextEditingController();
  final _garage = TextEditingController();
  double _taxRate = 7;

  @override
  void initState() {
    super.initState();
    _loadTax();
  }

  Future<void> _loadTax() async {
    final s = await context.read<SettingsRepository>().getSettings();
    if (!mounted) return;
    setState(() => _taxRate = s.taxRate);
  }

  @override
  void dispose() {
    _cost.dispose();
    _freight.dispose();
    _retail.dispose();
    _garage.dispose();
    super.dispose();
  }

  double get _vat => 1 + _taxRate / 100;

  // #480: "ราคาขาย (รวม VAT 7%)" in _resultCard was hard-coded; other labels
  // in this tab already compute this from _taxRate (see `taxN` in build()).
  String get _taxLabel => formatRate(_taxRate);

  _PriceCalcResult? _calc(String sell) {
    final c = double.tryParse(_cost.text) ?? 0;
    final f = double.tryParse(_freight.text) ?? 0;
    final s = double.tryParse(sell) ?? 0;
    if (s == 0) return null;
    final totalCost = c + f;
    final netSell = s / _vat;
    final profit = netSell - totalCost;
    final margin = c > 0 ? (profit / netSell) * 100 : null;
    return _PriceCalcResult(totalCost, netSell, profit, margin);
  }

  Color _marginColor(double? m) => m == null
      ? AppTones.of(context).muted
      : m >= 30
      ? AppTones.of(context).success
      : m >= 15
      ? AppTones.of(context).warning
      : AppTones.of(context).danger;

  String _marginLabel(double? m) => m == null
      ? _costUnsetLabel
      : m >= 30
      ? 'กำไรดี'
      : m >= 15
      ? 'พอได้'
      : 'ต่ำเกิน';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final retail = _calc(_retail.text);
    final garage = _calc(_garage.text);
    final taxN = _taxLabel;

    final narrow = MediaQuery.sizeOf(context).width < AppBreakpoints.compact;
    // Side by side on a tablet/PC; one under the other on a phone, where two
    // half-width money boxes are too narrow to read.
    Widget pair(Widget a, Widget b, {double gap = 16}) => narrow
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [a, SizedBox(height: gap), b],
          )
        : Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: a),
              SizedBox(width: gap),
              Expanded(child: b),
            ],
          );

    return SingleChildScrollView(
      padding: EdgeInsets.all(narrow ? 16 : 28),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'คำนวณราคาและกำไร',
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'กรอกต้นทุน + ค่าส่ง → ใส่ราคาขาย → ระบบคำนวณกำไร % อัตโนมัติ (หักภาษี VAT $taxN% แล้ว)',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.secondary,
                ),
              ),
              const SizedBox(height: 24),
              pair(
                _bigInput('ราคาทุน ฿', _cost),
                _bigInput('ค่าขนส่ง ฿', _freight),
              ),
              if (_cost.text.isNotEmpty || _freight.text.isNotEmpty) ...[
                const SizedBox(height: 20),
                Container(
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainer,
                    border: Border.all(color: theme.dividerColor),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 12,
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'ต้นทุนรวมทั้งหมด',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: theme.colorScheme.secondary,
                        ),
                      ),
                      Text(
                        baht2(
                          (double.tryParse(_cost.text) ?? 0) +
                              (double.tryParse(_freight.text) ?? 0),
                        ),
                        style: const TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 20),
              pair(
                _bigInput(
                  'ราคาขาย ลูกค้าทั่วไป ฿',
                  _retail,
                  accent: retail == null ? null : _marginColor(retail.margin),
                ),
                _bigInput(
                  'ราคาขาย ช่าง/อู่ ฿',
                  _garage,
                  accent: garage == null ? null : _marginColor(garage.margin),
                ),
              ),
              const SizedBox(height: 20),
              pair(
                _resultCard('ลูกค้าทั่วไป', retail, _retail.text),
                _resultCard('ช่าง/อู่', garage, _garage.text),
                gap: 20,
              ),
              const SizedBox(height: 20),
              _formulaNote(theme, retail, taxN),
            ],
          ),
        ),
      ),
    );
  }

  Widget _bigInput(String label, TextEditingController ctrl, {Color? accent}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: Theme.of(context).textTheme.labelMedium),
        const SizedBox(height: 4),
        TextField(
          controller: ctrl,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          textAlign: TextAlign.right,
          style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
          decoration: InputDecoration(
            hintText: '0',
            isDense: true,
            enabledBorder: accent != null
                ? OutlineInputBorder(
                    borderSide: BorderSide(color: accent, width: 2),
                  )
                : const OutlineInputBorder(),
            border: const OutlineInputBorder(),
          ),
          onChanged: (_) => setState(() {}),
        ),
      ],
    );
  }

  Widget _resultCard(String label, _PriceCalcResult? result, String sellPrice) {
    final theme = Theme.of(context);
    final sell = double.tryParse(sellPrice) ?? 0;
    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainer,
        border: Border.all(color: theme.dividerColor),
        borderRadius: BorderRadius.circular(10),
        boxShadow: result != null
            ? [
                BoxShadow(
                  color: _marginColor(result.margin),
                  offset: const Offset(0, -4),
                  spreadRadius: -2,
                ),
              ]
            : null,
      ),
      padding: const EdgeInsets.all(22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            height: 4,
            margin: const EdgeInsets.only(bottom: 12),
            color: result != null
                ? _marginColor(result.margin)
                : theme.dividerColor,
          ),
          Text(
            label,
            style: theme.textTheme.labelLarge?.copyWith(
              color: theme.colorScheme.secondary,
            ),
          ),
          const SizedBox(height: 8),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              baht(sell),
              style: const TextStyle(
                fontSize: 42,
                fontWeight: FontWeight.w800,
                height: 1,
              ),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'ราคาขาย (รวม VAT $_taxLabel%)',
            style: TextStyle(fontSize: 13, color: theme.colorScheme.secondary),
          ),
          const SizedBox(height: 12),
          if (result != null) ...[
            _calcRow('ราคาขาย (ไม่รวม VAT)', baht2(result.netSell)),
            _calcRow('ต้นทุนรวม', baht2(result.totalCost)),
            const Divider(),
            _calcRow(
              'กำไร',
              result.margin == null ? '—' : baht2(result.profit),
              valueColor: theme.colorScheme.onSurface,
              bold: true,
            ),
            const SizedBox(height: 12),
            Text(
              result.margin == null
                  ? '—'
                  : '${result.margin!.toStringAsFixed(1)}%',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 48,
                fontWeight: FontWeight.w800,
                height: 1,
                color: _marginColor(result.margin),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              _marginLabel(result.margin),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: _marginColor(result.margin),
              ),
            ),
          ] else
            Padding(
              padding: const EdgeInsets.only(top: 20),
              child: Text(
                'กรอกราคาขายเพื่อคำนวณ',
                textAlign: TextAlign.center,
                style: TextStyle(color: theme.colorScheme.secondary),
              ),
            ),
        ],
      ),
    );
  }

  Widget _calcRow(
    String label,
    String value, {
    Color? valueColor,
    bool bold = false,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: TextStyle(color: Theme.of(context).colorScheme.secondary),
          ),
          Text(
            value,
            style: TextStyle(
              color: valueColor,
              fontWeight: bold ? FontWeight.w700 : FontWeight.normal,
            ),
          ),
        ],
      ),
    );
  }

  Widget _formulaNote(ThemeData theme, _PriceCalcResult? retail, String taxN) {
    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainer,
        border: Border.all(color: theme.dividerColor),
        borderRadius: BorderRadius.circular(8),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'วิธีคำนวณ',
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.secondary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'ราคาขาย ÷ ${_vat.toStringAsFixed(2)} = ราคาสุทธิ (ไม่รวม VAT $taxN%)\n'
            'ราคาสุทธิ − (ต้นทุน + ค่าส่ง) = กำไร\n'
            'กำไร ÷ ราคาสุทธิ × 100 = กำไร %',
            style: TextStyle(
              fontSize: 13,
              height: 1.8,
              color: theme.colorScheme.secondary,
            ),
          ),
          if (retail?.margin case final margin?) ...[
            const SizedBox(height: 10),
            Container(
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(6),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Text(
                'ตัวอย่าง: ฿${_retail.text} ÷ ${_vat.toStringAsFixed(2)} = ${baht2(retail!.netSell)} → กำไร ${baht2(retail.profit)} → กำไร ${margin.toStringAsFixed(1)}%',
                style: TextStyle(
                  fontSize: 13,
                  color: theme.colorScheme.secondary,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// INVENTORY REPORTS TAB
// ─────────────────────────────────────────────────────────────────────────────
class _InvReportTab extends StatefulWidget {
  const _InvReportTab();
  @override
  State<_InvReportTab> createState() => _InvReportTabState();
}

class _InvReportTabState extends State<_InvReportTab> {
  String _subTab = 'daily';
  bool _loading = true;

  List<SaleWithItems> _sales = [];
  List<ReturnWithItems> _returns = [];
  List<ProductRow> _products = [];
  List<MovementRow> _movements = [];
  double _taxRate = 7;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final productsRepo = context.read<ProductsRepository>();
    final movementsRepo = context.read<MovementsRepository>();
    final settingsRepo = context.read<SettingsRepository>();
    final products = await productsRepo.getAll();
    final movements = await movementsRepo.getMovements();
    final settings = await settingsRepo.getSettings();
    await _loadBills();
    if (!mounted) return;
    setState(() {
      _products = products;
      _movements = movements;
      _taxRate = settings.taxRate;
      _loading = false;
    });
  }

  /// Also when bills have come in: the rest of the tab stays as it is.
  Future<void> _loadBills() async {
    if (!mounted) return;
    final returnsRepo = context.read<ReturnsRepository>();
    final sales = await context.read<SalesRepository>().getSales();
    final returns = await returnsRepo.getReturns();
    if (!mounted) return;
    setState(() {
      _sales = sales;
      _returns = returns;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final padding = EdgeInsets.all(
      MediaQuery.sizeOf(context).width < AppBreakpoints.compact ? 16 : 24,
    );
    const sub = [
      ['daily', 'ยอดวันนี้'],
      ['monthly', 'กำไรเดือนนี้'],
      ['movement', 'ประวัติสต็อก'],
      ['ranking', 'สินค้าดี/แย่'],
    ];
    return Column(
      children: [
        BillHistoryNotice(period: _subTab, onUpdated: _loadBills),
        if (_loading)
          const Expanded(child: LoadingView())
        else ...[
        Container(
          color: theme.colorScheme.surfaceContainerLow,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          // Four sub-tabs don't fit a phone row; scroll sideways instead.
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
            children: sub.map((s) {
              final active = _subTab == s[0];
              return Padding(
                padding: const EdgeInsets.only(right: 4),
                child: TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: active
                        ? theme.colorScheme.primary
                        : theme.colorScheme.secondary,
                    backgroundColor: active
                        ? theme.colorScheme.primary.withValues(alpha: 0.1)
                        : null,
                    minimumSize: const Size(0, 44),
                  ),
                  onPressed: () => setState(() => _subTab = s[0]),
                  child: Text(
                    s[1],
                    style: TextStyle(
                      fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
          ),
        ),
        Expanded(
          child: _subTab == 'movement' && _movements.isNotEmpty
              ? Padding(padding: padding, child: _movement(theme))
              : SingleChildScrollView(
                  padding: padding,
                  child: _buildSub(theme),
                ),
        ),
        ],
      ],
    );
  }

  Widget _buildSub(ThemeData theme) {
    switch (_subTab) {
      case 'monthly':
        return _monthly(theme);
      case 'movement':
        return _movement(theme);
      case 'ranking':
        return _ranking(theme);
      default:
        return _daily(theme);
    }
  }

  bool _sameDay(DateTime d, DateTime now) =>
      d.year == now.year && d.month == now.month && d.day == now.day;

  /// The period's bills net of the period's credit notes, the same rule as the
  /// closing report and the server's `/reports/summary` ([NetSales]).
  NetSales _netSales(bool Function(DateTime) inPeriod) {
    final lites = toReportLites(
      sales: _sales.where((s) => inPeriod(s.sale.date)).toList(),
      returns: _returns.where((r) => inPeriod(r.ret.date)).toList(),
      products: _products,
      originalSales: _sales,
    );
    return NetSales.of(lites.sales, lites.returns, _taxRate);
  }

  Widget _daily(ThemeData theme) {
    final now = DateTime.now();
    final net = _netSales((d) => _sameDay(d, now));
    final todayRevenue = net.netRevenue;

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 700),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _reportTitle('ยอดขายวันนี้', theme),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: _kpi(
                  'รายได้รวม',
                  baht(todayRevenue),
                  theme.colorScheme.onSurface,
                  theme,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: _kpi(
                  'จำนวนบิล',
                  '${net.billCount} บิล',
                  theme.colorScheme.onSurface,
                  theme,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: _kpi(
                  'เฉลี่ย/บิล',
                  baht(net.avgPerBill.round()),
                  theme.colorScheme.onSurface,
                  theme,
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),
          _reportTitle('แบ่งตามวิธีชำระเงิน', theme),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: _payCard(
                  'เงินสด',
                  net.cash,
                  theme.colorScheme.onSurface,
                  theme,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: _payCard(
                  'โอน/QR',
                  net.qr,
                  theme.colorScheme.onSurface,
                  theme,
                ),
              ),
            ],
          ),
          if (net.billCount == 0)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 40),
              child: Center(
                child: Text(
                  'ยังไม่มียอดขายวันนี้\nทำรายการที่หน้า ขายสินค้า เพื่อดูข้อมูล',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: theme.colorScheme.secondary),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _monthly(ThemeData theme) {
    final vatDivisor = 1 + _taxRate / 100;
    final now = DateTime.now();
    // Net of the month's credit notes, manual voids dropped. Cost prefers the
    // cost recorded on the bill itself (ADR-0008) — see computeGrossProfit:
    // products.cost is recomputed on every weighted-average PO receive, so it
    // is only the fallback, and a line with no cost anywhere is disclosed.
    final net = _netSales((d) => d.year == now.year && d.month == now.month);
    final monthRevenue = net.netRevenue;
    final monthCost = net.profit.cost;
    final monthProfit = net.profit.profit;
    final estimatedLines = net.profit.estimatedCostLines;
    final unknownLines = net.profit.unknownCostLines;

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 700),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _reportTitle('กำไรเดือนนี้', theme),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: _kpi(
                  'รายได้รวม',
                  baht(monthRevenue),
                  theme.colorScheme.onSurface,
                  theme,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: _kpi(
                  'ต้นทุนรวม',
                  baht(monthCost),
                  AppTones.of(context).warning,
                  theme,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: _kpi(
                  'กำไรสุทธิ',
                  baht(monthProfit.round()),
                  monthProfit >= 0 ? AppTones.of(context).success : AppTones.of(context).danger,
                  theme,
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Container(
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainer,
              border: Border.all(color: theme.dividerColor),
              borderRadius: BorderRadius.circular(8),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'กำไร % เดือนนี้',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.secondary,
                  ),
                ),
                if (monthRevenue > 0) ...[
                  Text(
                    '${((monthProfit / (monthRevenue / vatDivisor)) * 100).toStringAsFixed(1)}%',
                    style: TextStyle(
                      fontSize: 48,
                      height: 1,
                      fontWeight: FontWeight.w800,
                      color: monthProfit >= 0
                          ? AppTones.of(context).success
                          : AppTones.of(context).danger,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'จาก ${net.billCount} บิล',
                    style: TextStyle(color: theme.colorScheme.secondary),
                  ),
                  // The CSV export has always disclosed this; the on-screen
                  // number never did — and this is where people actually look.
                  if (estimatedLines > 0 || unknownLines > 0) ...[
                    const SizedBox(height: 10),
                    Text(
                      [
                        if (estimatedLines > 0)
                          '$estimatedLines รายการคำนวณจากต้นทุนปัจจุบัน ไม่ใช่ ณ วันที่ขาย',
                        if (unknownLines > 0)
                          '$unknownLines รายการไม่มีข้อมูลต้นทุน (กำไรจะสูงกว่าจริง)',
                      ].join('\n'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: AppTones.of(context).warning,
                      ),
                    ),
                  ],
                ] else
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 20),
                    child: Text(
                      'ยังไม่มีข้อมูลเดือนนี้',
                      style: TextStyle(color: theme.colorScheme.secondary),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Movement types as stored → the words shown; an unknown type stays raw.
  // agent ร่าง — owner approval
  static const _movementLabels = {
    'sale': 'ขาย',
    'return': 'คืนสินค้า',
    'void': 'ยกเลิกบิล',
    'receive': 'รับสินค้า',
    'adjustment-in': 'ปรับเพิ่ม',
    'adjustment-out': 'ปรับลด',
  };

  Widget _movement(ThemeData theme) {
    if (_movements.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _reportTitle('ประวัติการเคลื่อนไหวสต็อก', theme),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 40),
            child: Center(
              child: Text(
                'ยังไม่มีประวัติ\nปรับสต็อกจากแท็บ "สต็อก" เพื่อดูประวัติ',
                textAlign: TextAlign.center,
                style: TextStyle(color: theme.colorScheme.secondary),
              ),
            ),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _reportTitle('ประวัติการเคลื่อนไหวสต็อก', theme),
        const SizedBox(height: 8),
        Expanded(
          child: LazyDataTable(
            minWidth: 960,
            columnSpacing: 32,
            columns: [
              DataColumn(
                label: const Text('วันที่'),
                columnWidth: lazyColumnWidth(context, 140),
              ),
              const DataColumn(
                label: Text('สินค้า'),
                columnWidth: FlexColumnWidth(),
              ),
              DataColumn(
                label: const Text('รหัส'),
                columnWidth: lazyColumnWidth(context, 150),
              ),
              DataColumn(
                label: const Text('ประเภท'),
                columnWidth: lazyColumnWidth(context, 116),
              ),
              DataColumn(
                label: const Text('จำนวน'),
                numeric: true,
                columnWidth: lazyColumnWidth(context, 88),
              ),
              DataColumn(
                label: const Text('สต็อกหลัง'),
                numeric: true,
                columnWidth: lazyColumnWidth(context, 104),
              ),
              const DataColumn(
                label: Text('หมายเหตุ'),
                columnWidth: FlexColumnWidth(),
              ),
            ],
            rowCount: _movements.length,
            rowBuilder: (i) {
              final m = _movements[i];
              final typeColor = m.type == 'sale'
                  ? theme.colorScheme.onSurface
                  : (m.type == 'adjustment-in' || m.type == 'receive')
                  ? AppTones.of(context).success
                  : AppTones.of(context).warning;
              return DataRow(
                cells: [
                  DataCell(
                    Text(
                      _movDate(m.date),
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                  DataCell(
                    Text(
                      m.name,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  DataCell(
                    Text(
                      m.partNo,
                      style: TextStyle(
                        color: AppTones.of(context).muted,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  DataCell(
                    Text(
                      _movementLabels[m.type] ?? m.type,
                      style: TextStyle(
                        color: typeColor,
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  DataCell(
                    Text(
                      '${m.delta > 0 ? '+' : ''}${m.delta}',
                      style: TextStyle(
                        color: m.delta > 0
                            ? AppTones.of(context).success
                            : AppTones.of(context).danger,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  DataCell(Text('${m.stockAfter}')),
                  DataCell(
                    Text(
                      // The stored default note of an adjustment.
                      m.note == 'Manual adjustment'
                          ? 'ปรับเอง' // agent ร่าง — owner approval
                          : m.note ?? '—',
                      style: TextStyle(color: theme.colorScheme.secondary),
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

  String _movDate(DateTime d) {
    const months = [
      'ม.ค.',
      'ก.พ.',
      'มี.ค.',
      'เม.ย.',
      'พ.ค.',
      'มิ.ย.',
      'ก.ค.',
      'ส.ค.',
      'ก.ย.',
      'ต.ค.',
      'พ.ย.',
      'ธ.ค.',
    ];
    final hh = d.hour.toString().padLeft(2, '0');
    final mm = d.minute.toString().padLeft(2, '0');
    return '${months[d.month - 1]} ${d.day} $hh:$mm';
  }

  Widget _ranking(ThemeData theme) {
    // Every bill ever, net of every credit note, manual voids dropped — the
    // same rule as the daily/monthly reports ([NetSales]).
    final sorted = [..._netSales((_) => true).topItems]
      ..sort((a, b) => b.qty.compareTo(a.qty));
    final best = sorted.take(5).toList();
    final worst = sorted.length <= 5
        ? sorted.reversed.toList()
        : sorted.sublist(sorted.length - 5).reversed.toList();

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 900),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: _rankList(
              theme,
              'สินค้าขายดี',
              best,
              best: true,
            ),
          ),
          const SizedBox(width: 20),
          Expanded(
            child: _rankList(
              theme,
              'สินค้าขายช้า',
              worst,
              best: false,
            ),
          ),
        ],
      ),
    );
  }

  Widget _rankList(
    ThemeData theme,
    String title,
    List<TopItem> rows, {
    required bool best,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _reportTitle(title, theme),
        if (rows.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 20),
            child: Text(
              'ยังไม่มีข้อมูลการขาย',
              style: TextStyle(color: theme.colorScheme.secondary),
            ),
          ),
        ...rows.asMap().entries.map((e) {
          final i = e.key;
          final d = e.value;
          final partNo = d.partNo;
          return Container(
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: theme.dividerColor)),
            ),
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(
              children: [
                SizedBox(
                  width: 28,
                  child: Text(
                    '#${i + 1}',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      color: best
                          ? theme.colorScheme.onSurface
                          : theme.colorScheme.secondary,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        d.name,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      Text(
                        partNo,
                        style: TextStyle(
                          fontSize: 13,
                          color: AppTones.of(context).muted,
                        ),
                      ),
                    ],
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: best
                      ? [
                          Text(
                            baht(d.revenue),
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              color: AppTones.of(context).success,
                            ),
                          ),
                          Text(
                            '${d.qty} ชิ้น',
                            style: TextStyle(
                              fontSize: 13,
                              color: theme.colorScheme.secondary,
                            ),
                          ),
                        ]
                      : [
                          Text(
                            '${d.qty} ชิ้น',
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          Text(
                            baht(d.revenue),
                            style: TextStyle(
                              fontSize: 13,
                              color: theme.colorScheme.secondary,
                            ),
                          ),
                        ],
                ),
              ],
            ),
          );
        }),
      ],
    );
  }

  Widget _reportTitle(String t, ThemeData theme) => Text(
    t,
    style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
  );

  Widget _kpi(String label, String value, Color color, ThemeData theme) {
    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainer,
        border: Border.all(color: theme.dividerColor),
        borderRadius: BorderRadius.circular(8),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Shrinks to fit a third of a phone row instead of wrapping digits.
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              style: TextStyle(
                fontSize: 28,
                fontWeight: FontWeight.w800,
                color: color,
              ),
            ),
          ),
          Text(
            label,
            style: TextStyle(fontSize: 13, color: theme.colorScheme.secondary),
          ),
        ],
      ),
    );
  }

  Widget _payCard(
    String label,
    PaymentGroup group,
    Color color,
    ThemeData theme,
  ) {
    final sum = group.net;
    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainer,
        border: Border(left: BorderSide(color: color, width: 4)),
        borderRadius: BorderRadius.circular(8),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              color: theme.colorScheme.secondary,
            ),
          ),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              baht(sum),
              style: TextStyle(
                fontSize: 28,
                fontWeight: FontWeight.w800,
                color: color,
              ),
            ),
          ),
          Text(
            '${group.bills} บิล',
            style: TextStyle(fontSize: 13, color: theme.colorScheme.secondary),
          ),
        ],
      ),
    );
  }
}
