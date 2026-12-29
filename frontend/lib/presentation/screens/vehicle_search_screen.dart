// VehicleSearchScreen — 🔍 ค้นหาอะไหล่ตามรุ่นรถ / Search by Vehicle.
//
// Ported for behaviour parity from
//   D:/Beestation/.../pos/VehicleSearch.jsx
//
// Behaviour parity notes:
//  • POPULAR_VEHICLES lists the car/pickup models this shop stocks parts for
//    (matched against the products' `compat` field — see seed data in database.dart).
//  • Results = the .jsx rule (`compat` text-contains the trimmed query) plus
//    what the sell screen's search finds, so "วีโก้" and "Toyota Hilux" find a
//    part marked "Hilux Vigo 2005-2015".
//  • Quick-chip toggles: tapping the active chip clears the query.
//  • The matched substring of `compat` is highlighted (orange).
//  • Each result card has a 📋 คัดลอกรหัส button that copies the partNo; the
//    routed page also has one that opens the part on the sell screen.
//  • The .jsx was a centred modal opened from the topbar; here it is a routed
//    full screen inside AppShell, and a dialog over the stock list (งานสต็อก →
//    ค้นหาตามรุ่นรถ), which passes [onClose].

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';

import '../../core/router/app_router.dart';
import '../../core/theme/app_breakpoints.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tones.dart';
import '../../core/theme/app_type.dart';
import '../../core/utils/money.dart';
import '../../data/db/database.dart';
import '../../data/repositories/products_repository.dart';
import '../../domain/search/product_search.dart';
import '../widgets/empty_state.dart';
import '../widgets/not_loaded.dart';
import '../widgets/page_controls.dart';
import '../widgets/search_field.dart';
import '../widgets/stock_block.dart';

/// Popular car/pickup models this auto-parts shop carries — each value is a
/// substring of one or more products' `compat` field so a chip tap returns real
/// results (see seed data in database.dart). This is a car shop, not motorcycle.
const List<String> _popularVehicles = [
  'Toyota Hilux',
  'Toyota Vios',
  'Toyota Fortuner',
  'Honda City',
  'Honda Civic',
  'Honda Jazz',
  'Isuzu D-Max',
  'Isuzu MU-X',
  'Ford Ranger',
  'Mitsubishi Triton',
  'Nissan Navara',
  'Mazda 2',
];

/// [query] without its make when it is one of [_popularVehicles]: labels say
/// "Hilux Vigo" and leave Toyota out. Not Mazda, whose models are only numbers.
String _model(String query) {
  final q = query.trim().toLowerCase();
  return _popularVehicles.any((v) => v.toLowerCase() == q) &&
          !q.startsWith('mazda ')
      ? q.substring(q.indexOf(' ') + 1)
      : q;
}

class VehicleSearchScreen extends StatefulWidget {
  const VehicleSearchScreen({super.key, this.onClose});

  /// Shown over another screen: adds the ปิด button.
  final VoidCallback? onClose;

  @override
  State<VehicleSearchScreen> createState() => _VehicleSearchScreenState();
}

class _VehicleSearchScreenState extends State<VehicleSearchScreen> {
  final TextEditingController _controller = TextEditingController();
  String _query = '';
  // Created in initState — never inline in build — so it doesn't refetch on
  // rebuild.
  late Future<List<ProductRow>> _products;
  ProductSearchIndex? _index; // of _products, built at the first search

  @override
  void initState() {
    super.initState();
    _products = context.read<ProductsRepository>().getAll();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _reload() => setState(() {
    _index = null;
    _products = context.read<ProductsRepository>().getAll();
  });

  void _setQuery(String v) {
    setState(() {
      _query = v;
      if (_controller.text != v) {
        _controller.value = TextEditingValue(
          text: v,
          selection: TextSelection.collapsed(offset: v.length),
        );
      }
    });
  }

  void _toggleChip(String v) {
    // .jsx: setQuery(q => q === v ? '' : v)
    _setQuery(_query == v ? '' : v);
  }

  void _copy(String partNo) {
    Clipboard.setData(ClipboardData(text: partNo));
    // Say it worked — the button gave no sign before.
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('คัดลอกรหัส $partNo แล้ว'), // owner-ratified 2026-10-12
          duration: const Duration(seconds: 2),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: LayoutBuilder(
        builder: (context, box) {
          // An open keyboard or a zoomed laptop leaves ~200 px here: the title
          // goes and the chips take one line, so results keep some room.
          final short = box.maxHeight < 480;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!short) _header(context),
              _searchArea(context),
              _quickRow(context, short: short),
              Expanded(
                child: FutureBuilder(
                  future: _products,
                  builder: (context, snap) {
                    if (snap.connectionState != ConnectionState.done) {
                      return const Center(child: CircularProgressIndicator());
                    }
                    if (snap.hasError) {
                      return Center(
                        child: Text('เกิดข้อผิดพลาด: ${snap.error}'),
                      );
                    }
                    return _results(context, snap.data!);
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _header(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(14, 14, 14, 0),
    child: Wrap(
      spacing: 12,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        const Text('ค้นหาตามรุ่นรถ', style: AppType.amount),
        Text(
          'พิมพ์รุ่นรถเพื่อดูอะไหล่ที่ใช้ได้ทั้งหมด',
          style: AppType.second.copyWith(color: AppTones.of(context).muted),
        ),
      ],
    ),
  );

  Widget _searchArea(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(14, 12, 14, 0),
    child: Row(
      spacing: 6,
      children: [
        Expanded(
          child: TextField(
            controller: _controller,
            autofocus: true,
            onChanged: (v) => setState(() => _query = v),
            textInputAction: TextInputAction.search,
            style: const TextStyle(fontSize: 19),
            decoration: searchDecoration(
              context,
              hint: 'เช่น Toyota Hilux, Honda Civic, Isuzu D-Max...',
              big: true,
              suffix: _query.isNotEmpty
                  ? IconButton(
                      tooltip: 'ล้างคำค้นหา',
                      icon: const Icon(Icons.close),
                      onPressed: () => _setQuery(''),
                    )
                  : null,
            ),
          ),
        ),
        if (widget.onClose != null)
          IconButton(
            tooltip: 'ปิด',
            icon: const Icon(Icons.close),
            onPressed: widget.onClose,
          ),
      ],
    ),
  );

  // ── Popular quick-buttons ──
  Widget _quickRow(BuildContext context, {required bool short}) {
    // Wide screens (tablet/desktop) Wrap the chips to multiple rows — all
    // visible at once. On a phone that Wrap can grow tall enough that the fixed
    // header + search + chips exceed the body height and the Column overflows;
    // there the chips become a single horizontally-scrolling row (fixed height,
    // robust to any number/length of model names), leaving room for results.
    final wide =
        !short && MediaQuery.sizeOf(context).width >= AppBreakpoints.rail;
    final label = Padding(
      padding: const EdgeInsets.only(right: 4),
      child: Text(
        'รุ่นยอดนิยม:',
        style: TextStyle(
          fontWeight: FontWeight.w700,
          fontSize: 13,
          color: AppTones.of(context).muted,
        ),
      ),
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: wide
          ? Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                label,
                for (final v in _popularVehicles) _quickChip(v),
              ],
            )
          : Row(
              children: [
                label,
                const SizedBox(width: 4),
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final v in _popularVehicles) ...[
                          _quickChip(v),
                          const SizedBox(width: 8),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _quickChip(String v) => PageChip(
    selected: _query == v,
    onTap: () => _toggleChip(v),
    child: Text(v),
  );

  // ── Results ──
  Widget _results(BuildContext context, List<ProductRow> products) {
    final q = _query.trim().toLowerCase();

    // .jsx: if no query → empty prompt
    if (q.isEmpty) {
      return EmptyState(
        icon: Icons.directions_car_outlined,
        message: 'เลือกรุ่นรถหรือพิมพ์ชื่อรุ่น',
        hint: 'ระบบจะค้นหาอะไหล่ที่เข้ากันได้ทั้งหมด',
      );
    }

    final hits = Set<ProductRow>.identity()
      ..addAll((_index ??= ProductSearchIndex(products)).search(_model(_query)));
    // .jsx filter: p.compat && p.compat.toLowerCase().includes(q)
    final results = products
        .where(
          (p) =>
              hits.contains(p) || (p.compat ?? '').toLowerCase().contains(q),
        )
        .toList();

    if (results.isEmpty && !context.read<ProductsRepository>().upToDate) {
      return NotLoaded.products(none: products.isEmpty, onRetry: _reload);
    }
    if (results.isEmpty) {
      return EmptyState(
        icon: Icons.search_off,
        message: 'ไม่พบอะไหล่สำหรับ "$_query"',
        // agent ร่าง — owner approval
        hint: 'ลองค้นหาด้วยชื่ออื่น หรือดูช่อง "ใช้กับรถรุ่น" ในข้อมูลสินค้า',
      );
    }

    final trimmed = _query.trim();
    final muted = AppType.second.copyWith(color: AppTones.of(context).muted);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Text(
            'พบ ${results.length} รายการ สำหรับ "$_query"',
            style: muted,
          ),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Material(
              color: Theme.of(context).colorScheme.surface,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(10),
              ),
              clipBehavior: Clip.antiAlias,
              child: ListView.separated(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                itemCount: results.length,
                separatorBuilder: (_, _) => const Divider(),
                itemBuilder: (context, i) =>
                    _resultRow(context, results[i], trimmed),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _resultRow(BuildContext context, ProductRow p, String query) {
    final phone =
        MediaQuery.sizeOf(context).width <
        MediaQuery.textScalerOf(context).scale(AppBreakpoints.compact);
    final muted = AppType.second.copyWith(color: AppTones.of(context).muted);
    final second = [
      p.brand,
      if (p.nameTH.isNotEmpty && p.name != p.nameTH) p.name,
      p.category,
    ].where((s) => s.isNotEmpty).join(' · ');
    final price = Text(baht(p.price), style: AppType.amount);
    // Over the stock list there is only the code to take away.
    final actions = widget.onClose != null
        ? [
            OutlinedButton.icon(
              onPressed: () => _copy(p.partNo),
              icon: const Icon(Icons.copy, size: 18),
              label: const Text('คัดลอกรหัส'),
            ),
          ]
        : [
            IconButton(
              tooltip: 'คัดลอกรหัส',
              onPressed: () => _copy(p.partNo),
              icon: const Icon(Icons.copy, size: 20),
            ),
            OutlinedButton(
              onPressed: () => context.go(AppRoutes.checkout, extra: p.partNo),
              child: const Text('เปิดในหน้าขาย'), // agent ร่าง — owner approval
            ),
          ];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        spacing: 12,
        crossAxisAlignment: phone
            ? CrossAxisAlignment.start
            : CrossAxisAlignment.center,
        children: [
          SizedBox(
            height: MediaQuery.textScalerOf(context).scale(62),
            child: StockBlock(p),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  p.nameTH.isNotEmpty ? p.nameTH : p.name,
                  style: AppType.name,
                ),
                Text(second, style: muted),
                _highlight(context, p.compat ?? '', query),
                Text(p.partNo, style: AppType.partNo),
                if (phone)
                  Wrap(
                    spacing: 12,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [price, ...actions],
                  ),
              ],
            ),
          ),
          if (!phone) ...[price, ...actions],
        ],
      ),
    );
  }

  /// Port of the .jsx highlight(): wraps the first case-insensitive match of [q]
  /// inside [text] in a tinted span.
  Widget _highlight(BuildContext context, String text, String q) {
    // A RichText does not take the app's font by itself.
    final baseStyle = DefaultTextStyle.of(
      context,
    ).style.merge(AppType.second).copyWith(color: AppTones.of(context).muted);
    if (q.isEmpty || text.isEmpty) {
      return Text(text, style: baseStyle);
    }
    // The whole query, else the first of its words that is there.
    final lower = text.toLowerCase();
    final hit = [q, ...q.split(' ')]
        .where((w) => w.isNotEmpty && lower.contains(w.toLowerCase()))
        .firstOrNull;
    if (hit == null) return Text(text, style: baseStyle);
    final idx = lower.indexOf(hit.toLowerCase());
    final before = text.substring(0, idx);
    final match = text.substring(idx, idx + hit.length);
    final after = text.substring(idx + hit.length);
    // #478: the old fixed `Color(0xFFFFCC88)` (pale orange) text on the
    // `Color(0x59E8601C)` orange-tinted background is unreadable on a light
    // theme card — it was tuned for a dark background only. Pick the match
    // text color from the theme brightness (the `isDark` pattern other
    // screens in this app already use for the same purpose), so it stays
    // readable in both themes.
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return RichText(
      textScaler: MediaQuery.textScalerOf(context),
      text: TextSpan(
        style: baseStyle,
        children: [
          TextSpan(text: before),
          TextSpan(
            text: match,
            style: TextStyle(
              backgroundColor: const Color(0x59E8601C), // rgba(232,96,28,0.35)
              color: isDark ? Colors.white : AppColors.navy,
              fontWeight: FontWeight.w700,
            ),
          ),
          TextSpan(text: after),
        ],
      ),
    );
  }
}
