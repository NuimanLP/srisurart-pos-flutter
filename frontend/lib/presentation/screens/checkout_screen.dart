// checkout_screen.dart — POS Checkout / Sales (port of pos/CheckoutScreen.jsx).
//
// Reproduces the JS screen behaviour for parity:
//  • LEFT: barcode/part-no entry (Enter to add) + name search + category filter
//    chips + product tile grid (tap to add; out-of-stock disabled).
//  • RIGHT: parked-bills strip, customer selector, mechanic selector (with
//    per-line PRICE OVERRIDE — only when a mechanic is attached; blocks below
//    cost), cart with qty +/- and remove, subtotal/discount/total, mechanic
//    delta indicator, payment method (เงินสด / โอน/QR / เครดิตช่าง), cash entry
//    + quick-cash + change, ⏸ พักบิล, 📋 บันทึกใบเสนอราคา, and CHECKOUT.
//  • saveSale → on success opens the thermal Receipt; on failure shows the Thai
//    error (e.g. 'สต็อกไม่พอ…').
//  • Park/resume re-validates stock (validateItems): drops missing/out-of-stock
//    lines, clamps over-stock lines, never keeps qty:0 lines. Resuming with a
//    non-empty cart auto-parks the current cart first (swap).
//  • LowStockAlert shown once per session as a dismissible banner.
//
// Cart state is CartCubit (presentation/blocs/cart_cubit.dart). All data
// goes through repository injection; no direct AppDatabase access.
//
// Cross-screen quote loading: QuotesManager (convert/edit) stages a quote in
// `PendingQuoteCubit` then navigates here. On mount we consume it,
// re-validate its items against current stock (the same validateItems used by
// park/resume), load them into the cart at the quoted prices + the quote
// discount, best-effort re-select the customer, then clear the provider —
// mirroring the JS screen's loadQuote/onQuoteLoaded effect.

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';

import '../../core/errors/pos_exception.dart';
import '../../core/network/server_error_resolver.dart';
import '../../core/router/app_router.dart';
import '../../core/theme/app_breakpoints.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/money.dart';
import '../../core/utils/product_image.dart';
import '../../data/db/database.dart';
import '../../data/repositories/api/api_wire.dart' show noOpenShiftForSale;
import '../../data/repositories/customers_repository.dart';
import '../../data/repositories/favorites_repository.dart';
import '../../data/repositories/mechanics_repository.dart';
import '../../data/repositories/parked_repository.dart';
import '../../data/repositories/payment_accounts_repository.dart';
import '../../data/repositories/products_repository.dart';
import '../../data/repositories/quotes_repository.dart';
import '../../data/repositories/sales_repository.dart';
import '../../data/repositories/settings_repository.dart';
import '../../domain/models/aggregates.dart';
import '../blocs/cart_cubit.dart';
import '../blocs/pending_quote_cubit.dart';
import '../widgets/barcode_scan_button.dart';
import '../widgets/device_role_banner.dart';
import '../widgets/instant_keyboard_inset.dart';
import '../widgets/low_stock_alert.dart';
import '../widgets/money_input_formatters.dart';
import '../widgets/money_text.dart';
import '../widgets/product_image.dart';
import '../widgets/qr_payment_panel.dart';
import '../widgets/scan_guard.dart';
import '../widgets/receipt_view.dart';
import '../widgets/sync_status_builder.dart';
import '../widgets/tap_target.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Screen
// ─────────────────────────────────────────────────────────────────────────────

const _orange = AppColors.orange;
const _warnOrange = AppColors.warning;

/// Sell-screen product card (owner sample 2026-10-10): the picture block's
/// height and the card's fixed grid extent (the text block under the picture
/// is ~120 px in Sarabun at font scale 1.0, so 168 px (288 − 120) leaves room for the
/// largest font scale, 1.25). Exposed for the layout tests.
const posCardImageHeight = 120.0;
const posCardExtent = 288.0;

class CheckoutScreen extends StatefulWidget {
  const CheckoutScreen({super.key});

  @override
  State<CheckoutScreen> createState() => _CheckoutScreenState();
}

class _CheckoutScreenState extends State<CheckoutScreen> {
  final _barcodeCtrl = TextEditingController();
  // Kept focused after each scan so a barcode scanner (a keyboard) can ring
  // item after item without a tap in between.
  final _barcodeFocus = FocusNode();
  final _custSearchCtrl = TextEditingController();
  final _mechSearchCtrl = TextEditingController();
  final _cashCtrl = TextEditingController();
  final _cashFocus = FocusNode();
  final _paymentKey = GlobalKey();
  // Pay was pressed with too little cash; cleared by the next cash input.
  bool _cashShort = false;
  // No shift is open and this build refuses a sale without one.
  bool _blockedByNoShift = false;
  StreamSubscription<bool>? _noShiftSub;
  final _discountCtrl = TextEditingController();

  String _search = '';
  String _filterZone = 'ทั้งหมด';
  // Starred products (this device only) and the ⭐ chip; see FavoritesRepository.
  Set<String> _favorites = {};
  bool _onlyFavorites = false;
  // Product picture URLs (API build only; null = placeholders).
  ProductImageUrls? _imageUrls;
  CustomerRow? _selectedCustomer;
  String _custSearch = '';
  MechanicRow? _selectedMechanic;
  String _mechSearch = '';
  String? _editingPriceId;
  String _payMethod = 'เงินสด';
  // QR accounts (owner 2026-10-10): the cached list (watched), and the
  // account the bill records — pinned by [_pinPayAccount], or switched to.
  List<PaymentAccountRow> _accounts = const [];
  String? _payAccountId;
  StreamSubscription<void>? _accountsSub;
  // The bill discount is always stored/sent in baht (`_discount`). Percent mode
  // is UI only: the baht amount is derived from the current subtotal, so it
  // follows cart changes until the cashier switches back to ฿.
  double _discountAmount = 0;
  bool _discountIsPct = false;
  double _discountPct = 0;
  bool _submitting = false;
  bool _parkedBusy = false;
  String? _priceWarning;
  bool _warningIsInfo = false; // a plain notice, not a problem
  bool _lowStockDismissed = false;
  bool _consumingPendingQuote = false;

  // The screen's 6 co-located data loads — each created once in
  // initState/its own targeted refresh method, never inline in build.
  late Future<List<ProductRow>> _productsFuture;
  late Future<List<CustomerRow>> _customersFuture;
  late Future<List<MechanicRow>> _mechanicsFuture;
  late Future<List<String>>
  _categoriesFuture; // truly one-shot, never refreshed
  late Future<List<ParkedSaleRow>> _parkedFuture;
  late Future<Map<String, String>> _catColorsFuture; // truly one-shot

  @override
  void initState() {
    super.initState();
    _productsFuture = _loadProducts();
    _customersFuture = context.read<CustomersRepository>().getCustomers();
    _mechanicsFuture = context.read<MechanicsRepository>().getMechanics();
    _categoriesFuture = context.read<ProductsRepository>().getCategories();
    _parkedFuture = context.read<ParkedRepository>().getParked();
    _catColorsFuture = _loadCatColors();
    final draft = _cart.takeDraft();
    // A staged quote replaces the bill, so nothing of the old one stays.
    if (draft != null && context.read<PendingQuoteCubit>().state == null) {
      _restoreDraft(draft);
    }
    // Subscribed here, not by a StreamBuilder: the body is rebuilt from scratch
    // on every product reload, and the stream may be listened to only once.
    _noShiftSub = context
        .read<SalesRepository>()
        .watchBlockedByNoShift()
        .listen((blocked) => setState(() => _blockedByNoShift = blocked));
    _loadFavorites();
    _loadImageUrls();
    _loadAccounts();
    _accountsSub = context
        .read<PaymentAccountsRepository>()
        .changes
        .listen((_) => _loadAccounts());
    // A quote staged by QuotesManager (convert/edit) is consumed once on mount.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _maybeConsumePendingQuote();
    });
  }

  Future<Map<String, String>> _loadCatColors() async {
    final repo = context.read<ProductsRepository>();
    final cats = await repo.getCategories();
    final out = <String, String>{};
    for (final c in cats) {
      out[c] = await repo.catColor(c);
    }
    return out;
  }

  Future<void> _loadFavorites() async {
    try {
      final favs = await context.read<FavoritesRepository>().getFavorites();
      if (mounted) setState(() => _favorites = favs);
    } catch (_) {
      // Unreadable favorites: the grid simply shows no stars.
    }
  }

  /// The product list — and, while the picture URLs are still unknown (no
  /// tenant id in app_meta yet when the screen opened), another try at them
  /// once this load (a pull, on the API build) is over.
  Future<List<ProductRow>> _loadProducts() {
    final load = context.read<ProductsRepository>().getAll();
    if (_imageUrls == null) {
      load.then(
        (_) => mounted && _imageUrls == null ? _loadImageUrls() : null,
        onError: (Object _) => null, // the grid shows the load error itself
      );
    }
    return load;
  }

  /// Where this shop's product pictures live (API build, signed in); null on
  /// the Drift build — every card then shows the placeholder.
  Future<void> _loadImageUrls() async {
    try {
      final urls = await context.read<ProductsRepository>().getImageUrls();
      if (mounted && urls != null) setState(() => _imageUrls = urls);
    } catch (_) {
      // No URLs: the cards keep their placeholders.
    }
  }

  /// The picture large (`_p.webp`), zoomable, with the name and part number.
  /// Never adds to the cart.
  void _showImagePreview(ProductRow p, String url) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Flexible(
                child: AspectRatio(
                  aspectRatio: 1,
                  child: InteractiveViewer(
                    maxScale: 4,
                    child: ProductImage(
                      key: const Key('pos-image-preview'),
                      url: url,
                      fit: BoxFit.contain,
                      iconSize: 64,
                      fullResolution: true,
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: Text(
                  p.name,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 16,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(
                  p.partNo,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 12,
                    color: AppColors.steelBlue.withValues(alpha: 0.9),
                  ),
                ),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: TextButton(
                    onPressed: () => Navigator.of(ctx).pop(),
                    child: const Text('ปิด'), // agent ร่าง
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _toggleFavorite(String productId) async {
    try {
      final favs = await context.read<FavoritesRepository>().toggle(productId);
      if (mounted) setState(() => _favorites = favs);
    } catch (_) {
      if (!mounted) return;
      // A SnackBar, not _warn: at phone width the cart panel is another tab.
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('บันทึกสินค้าโปรดไม่สำเร็จ'),
        ), // เจ้าของรับรอง 2026-10-08 (PR #672)
      );
    }
  }

  /// The QR payment accounts, from the local cache (so โอน/QR works offline).
  /// Re-read on every [PaymentAccountsRepository.changes] — a pull on login /
  /// reconnect, [_refreshAccounts], or an edit in Settings.
  Future<void> _loadAccounts() async {
    try {
      final list =
          await context.read<PaymentAccountsRepository>().getAccounts();
      if (!mounted) return;
      setState(() {
        _accounts = list;
        _pinPayAccount();
      });
    } catch (_) {
      // Unreadable cache: the QR panel shows the add-an-account hint and the
      // sale still goes through as โอน/QR with no account.
    }
  }

  /// Asks the server for the current accounts when โอน/QR is shown, so an
  /// online till never shows an account edited or deleted elsewhere. While
  /// Degraded it skips the network and answers from the cache.
  Future<void> _refreshAccounts() async {
    try {
      final list =
          await context.read<PaymentAccountsRepository>().getLatestAccounts();
      if (!mounted) return;
      setState(() {
        _accounts = list;
        _pinPayAccount();
      });
    } catch (_) {
      // The cache stays as it was.
    }
  }

  /// Pins the account a โอน/QR bill records the first time one resolves, so a
  /// later cache change (a new default, a refresh) never silently changes the
  /// sale body — and with it the sale's idempotency fingerprint. A pinned
  /// account that has left the cache moves to the default/first only while no
  /// sale attempt is parked: a parked retry must resend the same body, and the
  /// server accepts this shop's soft-deleted account. Call inside setState.
  void _pinPayAccount() {
    if (_payMethod != 'โอน/QR') return;
    if (_accounts.any((a) => a.id == _payAccountId)) return;
    if (_payAccountId != null &&
        context.read<SalesRepository>().hasParkedAttempt) {
      return;
    }
    _payAccountId = defaultPaymentAccount(_accounts)?.id;
  }

  /// The account the QR panel shows: the pinned / switched-to one, else the
  /// default, else the first (contract §5).
  PaymentAccountRow? get _qrAccount =>
      _accounts.where((a) => a.id == _payAccountId).firstOrNull ??
      defaultPaymentAccount(_accounts);

  /// The account id a โอน/QR bill records, else null. The pinned id wins
  /// even when it has left the cache (see [_pinPayAccount]).
  String? get _saleAccountId =>
      _payMethod == 'โอน/QR' ? (_payAccountId ?? _qrAccount?.id) : null;

  /// To the cash drawer with a bill open: this screen is rebuilt on the way
  /// back, so what it holds is kept with the cart.
  void _goToCashDrawer() {
    _cart.keepDraft(
      CheckoutDraft(
        customer: _selectedCustomer,
        mechanic: _selectedMechanic,
        discountAmount: _discountAmount,
        discountIsPct: _discountIsPct,
        discountPct: _discountPct,
        discountText: _discountCtrl.text,
        payMethod: _payMethod,
        payAccountId: _payAccountId,
        cashText: _cashCtrl.text,
      ),
    );
    context.go(AppRoutes.cashDrawer);
  }

  void _restoreDraft(CheckoutDraft d) {
    _selectedCustomer = d.customer;
    _selectedMechanic = d.mechanic;
    _discountAmount = d.discountAmount;
    _discountIsPct = d.discountIsPct;
    _discountPct = d.discountPct;
    _discountCtrl.text = d.discountText;
    _payMethod = d.payMethod;
    _payAccountId = d.payAccountId;
    _cashCtrl.text = d.cashText;
    unawaited(_refreshRestoredPeople());
  }

  /// The kept rows are as old as the trip: take the current ones (credit
  /// balance, points), or none if deleted meanwhile.
  Future<void> _refreshRestoredPeople() async {
    try {
      final customers = await _customersFuture;
      final mechanics = await _mechanicsFuture;
      if (!mounted) return;
      setState(() {
        _selectedCustomer = customers
            .where((c) => c.id == _selectedCustomer?.id)
            .firstOrNull;
        _selectedMechanic = mechanics
            .where((m) => m.id == _selectedMechanic?.id)
            .firstOrNull;
      });
    } catch (_) {
      // Unreadable lists: keep the rows as they were.
    }
  }

  void _refreshParked() => setState(() {
    _parkedFuture = context.read<ParkedRepository>().getParked();
  });

  /// Reset the 3 loads a completed sale can change: stock (products), and
  /// the mechanic/customer stats a sale updates (credit balance, points).
  void _refreshAfterSale() {
    setState(() {
      _productsFuture = _loadProducts();
      _mechanicsFuture = context.read<MechanicsRepository>().getMechanics();
      _customersFuture = context.read<CustomersRepository>().getCustomers();
    });
  }

  @override
  void dispose() {
    _barcodeCtrl.dispose();
    _barcodeFocus.dispose();
    _custSearchCtrl.dispose();
    _mechSearchCtrl.dispose();
    _cashCtrl.dispose();
    _cashFocus.dispose();
    _discountCtrl.dispose();
    _accountsSub?.cancel();
    _noShiftSub?.cancel();
    super.dispose();
  }

  /// The bill discount in baht: the typed amount, or round2(subtotal × % / 100)
  /// in percent mode (never above the subtotal, so the checkout guard holds).
  double get _discount => _discountIsPct
      ? math.min(round2(_subtotal * _discountPct / 100), _subtotal)
      : _discountAmount;

  /// Load a baht discount (quote, parked bill, cleared sale) — always in ฿ mode.
  void _setDiscountAmount(double d) {
    _discountIsPct = false;
    _discountPct = 0;
    _discountAmount = d;
    _syncDiscountText();
  }

  /// Sync the discount field's visible text to [_discount], mirroring the JS
  /// controlled input `value={discount||''}` (0 shows as an empty field).
  void _syncDiscountText() {
    // round2 first: a clamp to a float-noisy subtotal (0.1 + 0.2) must still
    // match moneyInputFormatters (at most 2 decimals) or the next edit is refused.
    final d = round2(_discount);
    _discountCtrl.text = d == 0
        ? ''
        : (d == d.truncateToDouble() ? d.toInt().toString() : d.toString());
  }

  /// The only place that sets the message box, so the text and its tone always
  /// change together. [info] = a plain notice, not a problem.
  void _setWarning(String? msg, {bool info = false}) => setState(() {
    _priceWarning = msg;
    _warningIsInfo = info;
  });

  void _warn(String msg, {bool info = false}) => _setWarning(msg, info: info);

  void _clearWarn() {
    if (_priceWarning != null) _setWarning(null);
  }

  CartCubit get _cart => context.read<CartCubit>();

  // ── Re-validate a saved item list against CURRENT stock. ──
  ({List<CartLine> safe, List<String> issues}) _validateItems(
    List<CartLine> items,
    List<ProductRow> fresh,
  ) {
    final issues = <String>[];
    final safe = <CartLine>[];
    for (final it in items) {
      final p = fresh.where((x) => x.id == it.productId).firstOrNull;
      if (p == null) {
        issues.add('${it.name}: ไม่พบในสต็อกแล้ว');
        continue;
      }
      if (p.stock <= 0) {
        issues.add('${p.name}: หมดสต็อก');
        continue;
      }
      if (p.stock < it.qty) {
        issues.add('${p.name}: ต้องการ ${it.qty} · เหลือ ${p.stock}');
        safe.add(it.copyWith(qty: p.stock));
        continue;
      }
      safe.add(it);
    }
    return (safe: safe, issues: issues);
  }

  // ── Consume a quote staged by QuotesManager (convert/edit). ──
  // Mirrors the JS loadQuote effect: re-validate the quote items against current
  // stock, load them (at the quoted prices) + the quote discount into the cart,
  // best-effort re-select the customer (quotes persist name/phone, not ids;
  // mechanic context is not stored on a quote), then clear the hand-off
  // provider. The provider is cleared up-front and guarded by a flag so a
  // rebuild or the build-time listener can never double-load.
  Future<void> _maybeConsumePendingQuote() async {
    if (_consumingPendingQuote) return;
    final pendingQuoteCubit = context.read<PendingQuoteCubit>();
    final pending = pendingQuoteCubit.state;
    if (pending == null) return;
    _consumingPendingQuote = true;
    // "→ ขาย" sells against the quote (#27); "✎ แก้ไข" has already deleted it.
    final sellingQuoteId = pendingQuoteCubit.forSale ? pending.quote.id : null;
    pendingQuoteCubit.clear();
    final productsRepo = context.read<ProductsRepository>();
    final customersRepo = context.read<CustomersRepository>();
    try {
      final fresh = await productsRepo.getAll();
      // Build cart lines from the quote; pull partNo/nameTH/cost from the live
      // product. originalPrice = the quoted price, so no spurious override mark.
      final lines = <CartLine>[];
      for (final it in pending.items) {
        final p = fresh.where((x) => x.id == it.productId).firstOrNull;
        lines.add(
          CartLine(
            productId: it.productId ?? '',
            partNo: p?.partNo,
            name: it.name,
            nameTH: p?.nameTH,
            price: it.price,
            originalPrice: it.price,
            cost: p?.cost ?? 0,
            qty: it.qty,
          ),
        );
      }
      final res = _validateItems(lines, fresh);

      // Best-effort customer restore by phone (quotes store name+phone, not id).
      CustomerRow? cust;
      final phone = (pending.quote.customerPhone ?? '').trim();
      if (phone.isNotEmpty) {
        final customers = await customersRepo.getCustomers();
        cust = customers
            .where((c) => (c.phone ?? '').trim() == phone)
            .firstOrNull;
      }

      // Cart state is global (survives a teardown); load it before the mounted
      // guard so the items are never lost. Controllers/setState need mounted.
      _cart.setLines(res.safe, quoteId: sellingQuoteId);
      if (!mounted) return;
      _setDiscountAmount(pending.quote.discount ?? 0);
      setState(() {
        if (cust != null) _selectedCustomer = cust;
      });
      if (res.issues.isNotEmpty) {
        _setWarning(
          'สต็อกเปลี่ยนแปลงตั้งแต่ออกใบเสนอ:\n${res.issues.join('\n')}',
        );
      }
    } finally {
      _consumingPendingQuote = false;
    }
  }

  // ── Cart state helpers ──
  void _clearSaleState() {
    _cart.clear();
    _cashCtrl.clear();
    _cashShort = false;
    _setDiscountAmount(0);
    setState(() {
      _selectedCustomer = null;
      _selectedMechanic = null;
      _payMethod = 'เงินสด';
      _payAccountId = null;
      _editingPriceId = null;
    });
  }

  // Clear-all (owner request): always confirmed, cancel is the default focus.
  // Resets exactly what a finished sale / park resets (_clearSaleState), plus
  // the stale price warning. Touches no repository: PendingWrites keys parked
  // attempts by cart fingerprint, so an unsent bill's id+key stays parked for
  // an identical cart and a different cart can never reuse it.
  Future<void> _confirmClearCart() async {
    final n = _cart.state.length;
    // Not while a sale/park is in flight: a failed sale must keep its cart.
    if (n == 0 || _submitting || _parkedBusy || _consumingPendingQuote) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('ล้างรายการสินค้าทั้งหมด?'),
        content: Text('จะลบสินค้าทั้ง $n รายการออกจากตะกร้า ย้อนกลับไม่ได้'),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('ยกเลิก'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('ล้างรายการ'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    _clearSaleState();
    _clearWarn();
  }

  double get _subtotal => _cart.subtotal;
  double get _total =>
      (_subtotal - _discount) < 0 ? 0 : (_subtotal - _discount);

  ParkedInput _buildParkPayload(List<CartLine> cart) => ParkedInput(
    items: [
      for (final it in cart)
        SaleLineInput(
          productId: it.productId,
          name: it.name,
          qty: it.qty,
          price: it.price,
          partNo: it.partNo,
          nameTH: it.nameTH,
        ),
    ],
    discount: _discount,
    customerId: _selectedCustomer?.id,
    customerName: _selectedCustomer?.nameTH ?? '',
    mechanicId: _selectedMechanic?.id,
    mechanicName: _selectedMechanic?.nameTH ?? '',
    extra: {
      'total': _total,
      // #27: a parked quote cart is still sold against its quote on resume.
      'quoteId': ?_cart.quoteId,
      // Preserve the in-progress payment state so a resume restores it
      // instead of inheriting whatever is left over from the next cart.
      'paymentMethod': _payMethod,
      // The QR account switched to, so a resume restores it (contract §5).
      'paymentAccountId': ?_saleAccountId,
      'cash': _cashCtrl.text,
      // Preserve per-line override context for an exact resume.
      'lines': [
        for (final it in cart)
          {
            'productId': it.productId,
            'partNo': it.partNo,
            'name': it.name,
            'nameTH': it.nameTH,
            'price': it.price,
            'originalPrice': it.originalPrice,
            'cost': it.cost,
            'qty': it.qty,
          },
      ],
    },
  );

  Future<void> _handlePark() async {
    if (_parkedBusy) return;
    final cart = _cart.state;
    if (cart.isEmpty) return;
    setState(() => _parkedBusy = true);
    try {
      await context.read<ParkedRepository>().parkSale(_buildParkPayload(cart));
      if (!mounted) return;
      _refreshParked();
      _clearSaleState();
      _warn('⏸ พักบิลแล้ว — กดที่แถบด้านบนเพื่อเรียกคืน', info: true);
    } catch (e) {
      if (!mounted) return;
      _alert('พักบิลไม่สำเร็จ: ${_msg(e)}');
    } finally {
      if (mounted) setState(() => _parkedBusy = false);
    }
  }

  Future<void> _handleResume(ParkedSaleRow pk) async {
    if (_parkedBusy) return;
    setState(() => _parkedBusy = true);
    try {
      final parkedRepo = context.read<ParkedRepository>();
      final productsRepo = context.read<ProductsRepository>();
      final customersRepo = context.read<CustomersRepository>();
      final mechanicsRepo = context.read<MechanicsRepository>();

      final cart = _cart.state;
      final fresh = await productsRepo.getAll();
      if (!mounted) return;
      // Auto-park current cart first (swap) so nothing is lost — but tell
      // the cashier, so an in-progress cart doesn't just vanish silently.
      if (cart.isNotEmpty) {
        await parkedRepo.parkSale(_buildParkPayload(cart));
        if (!mounted) return;
        _warn(
          '⏸ พักบิลปัจจุบันถูกพักอัตโนมัติก่อนเรียกคืนบิลนี้',
          info: true,
        );
      }
      final lines = _decodeParkedLines(pk, fresh: fresh);
      final res = _validateItems(lines, fresh);
      final issues = [...res.issues];
      // CartCubit is global (survives a teardown of this screen) — load the
      // resumed lines now, before any further mounted-gated widget state, so
      // they're never lost even if the screen is torn down mid-resume.
      final blob = _decodeBlob(pk);
      _cart.setLines(res.safe, quoteId: blob['quoteId'] as String?);

      final discount = (blob['discount'] as num?)?.toDouble() ?? 0;
      final custId = blob['customerId'] as String?;
      final mechId = blob['mechanicId'] as String?;
      final payMethod = (blob['paymentMethod'] as String?) ?? 'เงินสด';
      final payAccountId = blob['paymentAccountId'] as String?;
      final cash = (blob['cash'] as String?) ?? '';
      CustomerRow? cust;
      MechanicRow? mech;
      if (custId != null) {
        final all = await customersRepo.getCustomers();
        if (!mounted) return;
        cust = all.where((c) => c.id == custId).firstOrNull;
        if (cust == null) issues.add('ลูกค้าที่บันทึกไว้ถูกลบไปแล้ว');
      }
      if (mechId != null) {
        final all = await mechanicsRepo.getMechanics();
        if (!mounted) return;
        mech = all.where((m) => m.id == mechId).firstOrNull;
        if (mech == null) issues.add('ช่างที่บันทึกไว้ถูกลบไปแล้ว');
      }
      await parkedRepo.deleteParked(pk.id);
      if (!mounted) return;

      _refreshParked();
      _setDiscountAmount(discount);
      _cashCtrl.text = cash;
      _cashShort = false;
      if (payMethod == 'โอน/QR') unawaited(_refreshAccounts());
      setState(() {
        _selectedCustomer = cust;
        _selectedMechanic = mech;
        _payMethod = payMethod;
        _payAccountId = payAccountId;
        _pinPayAccount();
      });
      _setWarning(
        issues.isNotEmpty
            ? 'ข้อมูลเปลี่ยนระหว่างพักบิล:\n${issues.join('\n')}'
            : null,
      );
    } catch (e) {
      if (!mounted) return;
      _alert('เรียกคืนบิลไม่สำเร็จ: ${_msg(e)}');
    } finally {
      if (mounted) setState(() => _parkedBusy = false);
    }
  }

  Future<void> _handleDeleteParked(ParkedSaleRow pk) async {
    if (_parkedBusy) return;
    final repo = context.read<ParkedRepository>();
    final lines = _decodeParkedLines(pk);
    final blob = _decodeBlob(pk);
    final total = (blob['total'] as num?)?.toDouble() ?? 0;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Text('ลบบิลที่พัก (${lines.length} รายการ · ${baht(total)})?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('ยกเลิก'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('ลบ'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _parkedBusy = true);
    try {
      await repo.deleteParked(pk.id);
      if (!mounted) return;
      _refreshParked();
    } catch (e) {
      if (!mounted) return;
      _alert('ลบบิลที่พักไม่สำเร็จ: ${_msg(e)}');
    } finally {
      if (mounted) setState(() => _parkedBusy = false);
    }
  }

  Map<String, dynamic> _decodeBlob(ParkedSaleRow pk) {
    try {
      final decoded = jsonDecode(pk.payload);
      return decoded is Map<String, dynamic> ? decoded : {};
    } catch (_) {
      return {};
    }
  }

  /// Decode parked lines, preferring the rich 'lines' blob (keeps override
  /// context) and falling back to the contract 'items' shape. [fresh], when
  /// given, backfills cost for the 'items' fallback (e.g. a legacy-imported
  /// parked bill) so the below-cost override guard still applies on resume.
  List<CartLine> _decodeParkedLines(
    ParkedSaleRow pk, {
    List<ProductRow>? fresh,
  }) {
    final blob = _decodeBlob(pk);
    final rich = blob['lines'];
    if (rich is List) {
      return [
        for (final l in rich)
          CartLine(
            productId: (l['productId'] ?? '').toString(),
            partNo: l['partNo'] as String?,
            name: (l['name'] ?? '').toString(),
            nameTH: l['nameTH'] as String?,
            price: (l['price'] as num?)?.toDouble() ?? 0,
            originalPrice:
                (l['originalPrice'] as num?)?.toDouble() ??
                (l['price'] as num?)?.toDouble() ??
                0,
            cost: (l['cost'] as num?)?.toDouble() ?? 0,
            qty: (l['qty'] as num?)?.toInt() ?? 0,
          ),
      ];
    }
    final items = blob['items'];
    if (items is List) {
      return [
        for (final l in items)
          CartLine(
            productId: (l['productId'] ?? '').toString(),
            partNo: l['partNo'] as String?,
            name: (l['name'] ?? '').toString(),
            nameTH: l['nameTH'] as String?,
            price: (l['price'] as num?)?.toDouble() ?? 0,
            originalPrice: (l['price'] as num?)?.toDouble() ?? 0,
            cost:
                fresh
                    ?.where((p) => p.id == (l['productId'] ?? '').toString())
                    .firstOrNull
                    ?.cost ??
                0,
            qty: (l['qty'] as num?)?.toInt() ?? 0,
          ),
      ];
    }
    return const [];
  }

  Future<void> _handleSaveQuote() async {
    if (context.isDegraded) {
      _warn('ระบบอยู่ในสถานะออฟไลน์ ไม่สามารถบันทึกใบเสนอราคาได้');
      return;
    }
    final quotesRepo = context.read<QuotesRepository>();
    final settingsRepo = context.read<SettingsRepository>();
    final cart = _cart.state;
    if (cart.isEmpty) {
      _warn('ตะกร้าว่าง');
      return;
    }
    // #464: pass the shop's configured "ใบเสนอราคา · มีอายุ (วัน)" setting
    // instead of leaving validDays null — QuotesRepository.saveQuote's own
    // fallback (`validDays ?? 30`) never reads settings itself, exactly as
    // db.js's DB.saveQuote never did; CheckoutScreen.jsx passed
    // `DB.getSettings().quoteValidDays || 30`, so this call is the port of
    // that, not a new behaviour.
    try {
      final settings = await settingsRepo.getSettings();
      await quotesRepo.saveQuote(
        QuoteInput(
          subtotal: _subtotal,
          discount: _discount,
          total: _total,
          customerName: _selectedCustomer?.nameTH ?? '',
          customerPhone: _selectedCustomer?.phone ?? '',
          validDays: settings.quoteValidDays,
          items: [
            for (final it in cart)
              QuoteLineInput(
                productId: it.productId,
                name: it.name,
                qty: it.qty,
                price: it.price,
              ),
          ],
        ),
      );
    } catch (e) {
      if (mounted) _alert(_msg(e));
      return;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('บันทึกใบเสนอราคาแล้ว')));
  }

  /// The pay button and F9. Busy from the first press until everything it
  /// started is over, the questions included: a second press before the screen
  /// redraws would otherwise ask again and save the same bill twice.
  Future<void> _handleCheckout() async {
    if (_submitting || _cart.state.isEmpty) return;
    setState(() => _submitting = true);
    try {
      await _checkout();
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  /// Only through [_handleCheckout], which holds [_submitting].
  Future<void> _checkout() async {
    final salesRepo = context.read<SalesRepository>();
    final settingsRepo = context.read<SettingsRepository>();
    final customersRepo = context.read<CustomersRepository>();
    final cart = _cart.state;
    // #476: a session that is not a `pos` device can neither sell nor open
    // the shift the local pre-check would ask for — say the real reason first.
    if (isNotPosSession(context)) {
      await showNotPosDeviceDialog(context);
      return;
    }
    final subtotal = _subtotal;
    final total = _total;
    final discount = _discount;
    if (discount > subtotal) {
      _alert('ส่วนลด ${baht(discount)} เกินยอดรวม ${baht(subtotal)}');
      return;
    }
    final cash = double.tryParse(_cashCtrl.text.trim()) ?? 0;
    if (_payMethod == 'เงินสด' && cash < total) {
      // Say it at the cash box, which can be scrolled off the pane, instead of
      // in a dialog. Focus synchronously: Safari opens the keyboard only from
      // inside the tap.
      setState(() => _cashShort = true);
      _cashFocus.requestFocus();
      _revealPayment();
      return;
    }
    if (_payMethod == 'เงินสด' &&
        isImplausibleCash(cash, total) &&
        !await _confirmCash(cash, total)) {
      return;
    }
    // The counter's answer to 'ยืนยันขายเครดิต?', carried into SaleInput below.
    // It is a value rather than something the repository works out for itself
    // because consent cannot be re-derived: this screen tests the MechanicRow it
    // captured when its list loaded, and any later reader sees a different row
    // (a prior bill on this very screen moves it). See SaleInput.overrideCreditLimit.
    var overrideCreditLimit = false;
    if (_payMethod == 'เครดิตช่าง') {
      final m = _selectedMechanic;
      if (m == null) {
        _alert('ต้องเลือกช่างก่อนใช้เครดิต');
        return;
      }
      final newBal = m.creditBalance + total;
      if (newBal > m.creditLimit) {
        if (!await _confirmOverLimit(newBal, m.creditLimit)) return;
        overrideCreditLimit = true;
      }
    }

    try {
      final mechanicDelta = round2(_cart.mechanicDelta);
      SaleInput buildInput(bool override) => SaleInput(
        subtotal: subtotal,
        discount: discount,
        total: total,
        paymentMethod: _payMethod,
        customerId: _selectedCustomer?.id,
        customerName: _selectedCustomer?.nameTH,
        mechanicId: _selectedMechanic?.id,
        mechanicName: _selectedMechanic?.nameTH,
        mechanicDelta: _selectedMechanic != null ? mechanicDelta : null,
        overrideCreditLimit: override,
        quoteId: _cart.quoteId,
        paymentAccountId: _saleAccountId,
        items: [
          for (final it in cart)
            SaleLineInput(
              productId: it.productId,
              name: it.name,
              qty: it.qty,
              price: it.price,
              partNo: it.partNo,
              nameTH: it.nameTH,
            ),
        ],
      );

      // Returns null when the counter answers the server's over-limit dialog
      // with 'ยกเลิก' — the one path here that is a decision, not a failure.
      Future<SaleRow?> submit() async {
        try {
          return await salesRepo.saveSale(buildInput(overrideCreditLimit));
        } on PosException catch (e) {
          // The dialog above tests the `MechanicRow` THIS screen captured
          // when its list loaded; the server tests the row as it is now, and
          // in a multi-device shop those differ. Another counter puts the
          // mechanic at 9,900 of a 10,000 limit, this screen still believes 0,
          // so no dialog is shown and the bill goes out with
          // `overrideCreditLimit: false`. The server is right to refuse it —
          // but without this branch the refusal is a dead end that repeats on
          // every press, and selling over a regular mechanic's limit is a daily
          // operation here (`02_API_SCREENS.md` 8.2). So ask the same question
          // again with the SERVER's numbers and resend only on a yes. Consent
          // is still given by a human, never inferred.
          if (e.code != 'CREDIT_LIMIT_EXCEEDED') rethrow;
          final d = e.details;
          final serverNewBal = _detailMoney(d is Map ? d['newBalance'] : null);
          final serverLimit = _detailMoney(d is Map ? d['creditLimit'] : null);
          if (serverNewBal == null || serverLimit == null) rethrow;
          if (!await _confirmOverLimit(serverNewBal, serverLimit)) return null;
          return await salesRepo.saveSale(buildInput(true));
        }
      }

      final sale = await submit();
      if (sale == null) return;

      // Build receipt context from the just-completed sale (cart + cash/change).
      final receiptLines = [
        for (final it in cart)
          ReceiptLine(
            name: it.name,
            nameTH: it.nameTH,
            partNo: it.partNo,
            qty: it.qty,
            price: it.price,
          ),
      ];
      final settings = await settingsRepo.getSettings();
      // Re-fetch customer for updated point balance after the sale.
      int? custPoints;
      String? custName = _selectedCustomer?.nameTH;
      if (_selectedCustomer != null) {
        final all = await customersRepo.getCustomers();
        final c = all.where((x) => x.id == _selectedCustomer!.id).firstOrNull;
        custPoints = c?.points ?? _selectedCustomer!.points;
        custName = c?.nameTH ?? custName;
      }
      final change = _payMethod == 'เงินสด' && (cash - total) > 0
          ? (cash - total)
          : 0.0;
      final receiptData = ReceiptData(
        sale: sale,
        items: receiptLines,
        settings: settings,
        customerName: custName,
        customerPoints: custPoints,
        cashReceived: _payMethod == 'เงินสด'
            ? cash
            : (_payMethod == 'เครดิตช่าง' ? 0 : total),
        change: change,
      );

      // Reset sale state (mirrors JS post-checkout reset).
      _clearSaleState();
      if (!mounted) return;
      _refreshAfterSale();
      await showReceiptDialog(context, receiptData);
      // Ready for the next customer: back to the scan field (two-pane; on a
      // phone the field is on the other tab).
      if (mounted && _isWide) _barcodeFocus.requestFocus();
    } catch (e) {
      if (mounted) {
        setState(() {
          _productsFuture = _loadProducts();
        });
      }
      if (isDeviceRoleRefusal(e)) {
        // The server's word for the same thing (#476): not a dead end.
        if (mounted) await showNotPosDeviceDialog(context);
      } else {
        _alert('ขายไม่สำเร็จ: ${_msg(e)}');
      }
    }
  }

  /// 'ยืนยันขายเครดิต?' — the one dialog that authorises a bill over a
  /// mechanic's credit limit. Asked either from this screen's cached row before
  /// sending, or from the server's own numbers after it answers 409.
  Future<bool> _confirmOverLimit(double newBal, double creditLimit) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Text(
          'เกินวงเงินเครดิต! ยอดค้างใหม่ ${baht(newBal)} > วงเงิน ${baht(creditLimit)}\n\nยืนยันขายเครดิต?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('ยกเลิก'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('ยืนยัน'),
          ),
        ],
      ),
    );
    return ok == true;
  }

  /// One money field out of a server `error.details`. The wire form is the
  /// two-decimal string of `02_API_SCREENS.md` 1.1; a handler that sent a JSON
  /// number is accepted too. Anything else is not a number this dialog may show.
  double? _detailMoney(Object? wire) {
    if (wire is num) return wire.toDouble();
    if (wire is String) return double.tryParse(wire);
    return null;
  }

  String _msg(Object e) => ServerErrorResolver.resolveCounterError(e);

  /// Cash far above the total ([isImplausibleCash]): a slip or a scanned code.
  /// 'แก้ไข' has the focus, so a stray Enter cannot confirm. A scan cancels the
  /// question and adds its item.
  Future<bool> _confirmCash(double cash, double total) async {
    final burst = ScanBurst();
    String? scanned;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => Focus(
        canRequestFocus: false,
        onKeyEvent: (_, event) {
          final code = burst.add(event);
          if (code == null) return KeyEventResult.ignored;
          // Already closing: a second pop would take the screen below.
          if (scanned != null) return KeyEventResult.handled;
          scanned = code;
          Navigator.pop(ctx, false);
          return KeyEventResult.handled;
        },
        child: AlertDialog(
          // agent ร่าง — owner approval (title, text, แก้ไข)
          title: const Text('ตรวจจำนวนเงินที่รับ'),
          content: Text(
            'รับเงิน ${baht(cash)}\n'
            'ยอดบิล ${baht(total)}\n'
            'เงินทอน ${baht(cash - total)}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('ยืนยัน'),
            ),
            FilledButton(
              autofocus: true,
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('แก้ไข'),
            ),
          ],
        ),
      ),
    );
    // Another item was scanned: not paid yet, so it goes on the bill.
    if (scanned != null) {
      final products = await _productsFuture;
      if (!mounted) return false;
      _barcodeCtrl.text = scanned!;
      _handleBarcode(products);
    }
    return ok ?? false;
  }

  /// Scroll the cart pane until the end of the payment section (cash box, quick
  /// amounts, change) is in view; no move when it already is.
  void _revealPayment() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _paymentKey.currentContext;
      if (ctx == null) return;
      Scrollable.ensureVisible(
        ctx,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      );
    });
  }

  /// The change row appears under the cash box, so keep it in view too.
  void _onCashChanged() {
    setState(() => _cashShort = false);
    _revealPayment();
  }

  void _alert(String msg) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Text(msg),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('ตกลง'),
          ),
        ],
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Build
  // ─────────────────────────────────────────────────────────────────────────
  /// Product grid and cart side by side; below this the cart is a second tab.
  bool get _isWide =>
      MediaQuery.of(context).size.width >= AppBreakpoints.checkoutTwoPane;

  @override
  Widget build(BuildContext context) {
    final isWide = _isWide;
    final cart = context.watch<CartCubit>().state;

    // Catch a quote staged while this screen is already alive; the initState
    // post-frame handles the normal fresh-build navigation case.
    return BlocListener<PendingQuoteCubit, QuoteWithItems?>(
      listener: (context, state) {
        if (state != null) _maybeConsumePendingQuote();
      },
      // Desktop keys: F2 = back to the scan field, F9 = the pay button (the
      // same handler and guards as a tap). Two-pane only, where the cart and
      // its total are on screen when the key is pressed.
      child: CallbackShortcuts(
        bindings: {
          if (isWide) ...{
            const SingleActivator(LogicalKeyboardKey.f2): () =>
                _barcodeFocus.requestFocus(),
            // Not while a line price is being edited: a click on the pay
            // button commits that edit first (onTapOutside), a key press
            // would not — the bill would go out at the old price.
            const SingleActivator(LogicalKeyboardKey.f9): () {
              if (_cart.state.isNotEmpty &&
                  !_submitting &&
                  _editingPriceId == null) {
                _handleCheckout();
              }
            },
          },
        },
        child: _scaffold(isWide, cart),
      ),
    );
  }

  Widget _scaffold(bool isWide, List<CartLine> cart) {
    return Scaffold(
      backgroundColor: Theme.of(context).colorScheme.surface,
      body: FutureBuilder<List<ProductRow>>(
        future: _productsFuture,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snap.hasError) {
            return Center(child: Text('โหลดสินค้าไม่สำเร็จ: ${snap.error}'));
          }
          final products = snap.data!;
          return Column(
            children: [
              const NotPosDeviceBanner(),
              _noShiftBanner(),
              _lowStockBanner(products),
              Expanded(
                child: isWide
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(child: _leftPanel(products)),
                          const VerticalDivider(width: 1),
                          SizedBox(width: 400, child: _rightPanel(products)),
                        ],
                      )
                    : DefaultTabController(
                        length: 2,
                        child: Column(
                          children: [
                            TabBar(
                              tabs: [
                                const Tab(text: 'สินค้า'),
                                Tab(child: _cartTabLabel(cart)),
                              ],
                            ),
                            Expanded(
                              child: TabBarView(
                                children: [
                                  // The cart is the other tab here: a bar
                                  // under the grid keeps its count and
                                  // total in sight, one tap away.
                                  // Not on a very short screen (e.g. 3x
                                  // zoom): the grid needs the room more,
                                  // and the tab's badge still shows the count.
                                  LayoutBuilder(
                                    builder: (tabCtx, box) => Column(
                                      children: [
                                        Expanded(child: _leftPanel(products)),
                                        if (cart.isNotEmpty &&
                                            box.maxHeight >= 360)
                                          _phoneCartBar(tabCtx, cart),
                                      ],
                                    ),
                                  ),
                                  _rightPanel(products),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// 'ตะกร้า' plus a count badge, so a tap on a product visibly lands even
  /// while the cart tab is hidden.
  Widget _cartTabLabel(List<CartLine> cart) {
    final pieces = cart.fold<int>(0, (n, l) => n + l.qty);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Flexible(child: Text('ตะกร้า', overflow: TextOverflow.ellipsis)),
        if (pieces > 0) ...[
          const SizedBox(width: 6),
          Badge(
            key: const Key('cart-tab-count'),
            backgroundColor: _orange,
            textColor: Colors.white,
            label: Text('$pieces'),
          ),
        ],
      ],
    );
  }

  /// Phone width, products tab: the cart's line count and total, and a
  /// button that opens the cart tab.
  Widget _phoneCartBar(BuildContext tabCtx, List<CartLine> cart) {
    return Material(
      key: const Key('phone-cart-bar'),
      color: AppColors.navy,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
          child: Row(
            children: [
              const Icon(Icons.shopping_cart, color: Colors.white, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: '${cart.length} รายการ  ',
                          style: const TextStyle(color: Colors.white70),
                        ),
                        TextSpan(
                          text: baht(_total),
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w800,
                            fontSize: 18,
                          ),
                        ),
                      ],
                    ),
                    maxLines: 1,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                key: const Key('phone-cart-bar-open'),
                style: FilledButton.styleFrom(
                  backgroundColor: _orange,
                  foregroundColor: Colors.white,
                ),
                onPressed: () => DefaultTabController.of(tabCtx).animateTo(1),
                icon: const Icon(Icons.arrow_forward, size: 18),
                label: const Text('ดูตะกร้า'), // owner-ratified 2026-10-12
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── No open shift: said up front, not only when a sale is refused ──
  Widget _noShiftBanner() {
    // A non-POS device cannot open a shift; its own banner says so.
    if (!_blockedByNoShift || isNotPosSession(context)) {
      return const SizedBox.shrink();
    }
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fg = isDark ? AppColors.warningTextOnDark : AppColors.warningText;
    return Container(
      key: const Key('no-shift-banner'),
      color: isDark ? AppColors.warningBannerDark : AppColors.warningBanner,
      padding: const EdgeInsets.fromLTRB(16, 4, 12, 4),
      child: Row(
        children: [
          Icon(Icons.lock_clock, color: fg, size: 22),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              noOpenShiftForSale, // the refusal's own words
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: fg,
              ),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(64, 48)),
            onPressed: _goToCashDrawer,
            child: const Text('ไปหน้าลิ้นชัก'), // agent ร่าง — owner approval
          ),
        ],
      ),
    );
  }

  // ── LowStock banner (once per session) ──
  Widget _lowStockBanner(List<ProductRow> products) {
    if (lowStockShownThisSession || _lowStockDismissed) {
      return const SizedBox.shrink();
    }
    final buckets = lowStockBuckets(products);
    if (buckets.out.isEmpty && buckets.low.isEmpty) {
      return const SizedBox.shrink();
    }
    return FutureBuilder<Map<String, String>>(
      future: _catColorsFuture,
      builder: (context, snap) {
        final catColors = snap.data ?? const <String, String>{};
        return LowStockBanner(
          outOfStock: buckets.out,
          lowStock: buckets.low,
          catColors: catColors,
          onClose: () {
            lowStockShownThisSession = true;
            setState(() => _lowStockDismissed = true);
          },
          onOrder: () {
            lowStockShownThisSession = true;
            setState(() => _lowStockDismissed = true);
            context.go(AppRoutes.purchaseOrders);
          },
        );
      },
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // LEFT: products
  // ─────────────────────────────────────────────────────────────────────────
  Widget _leftPanel(List<ProductRow> products) {
    final q = _search.toLowerCase();
    final matched = products.where((p) {
      final catOk = _filterZone == 'ทั้งหมด' || p.category == _filterZone;
      final searchOk =
          q.isEmpty ||
          p.name.toLowerCase().contains(q) ||
          p.nameTH.contains(q) ||
          p.partNo.toLowerCase().contains(q);
      return catOk && searchOk;
    }).toList();
    // Starred first (stable), or only starred with the ⭐ chip on.
    final filtered = favoritesFirst(
      matched,
      _favorites,
      onlyFavorites: _onlyFavorites,
    );

    final isDark = Theme.of(context).brightness == Brightness.dark;
    // Qty already in the cart per product, shown on its card.
    final inCart = {
      for (final l in context.watch<CartCubit>().state) l.productId: l.qty,
    };

    return FutureBuilder<Map<String, String>>(
      future: _catColorsFuture,
      builder: (context, catColorsSnap) {
        final catColors = catColorsSnap.data ?? const <String, String>{};
        return _leftPanelBody(products, filtered, catColors, isDark, inCart);
      },
    );
  }

  Widget _leftPanelBody(
    List<ProductRow> products,
    List<ProductRow> filtered,
    Map<String, String> catColors,
    bool isDark,
    Map<String, int> inCart,
  ) {
    return Container(
      color: Theme.of(context).colorScheme.surface,
      child: Column(
        children: [
          // ── Search area ──
          Container(
            margin: const EdgeInsets.fromLTRB(16, 14, 16, 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.05)
                  : Colors.white,
              borderRadius: BorderRadius.circular(14),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.2 : 0.06),
                  blurRadius: 12,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Row(
              children: [
                Expanded(
                  flex: 6,
                  child: TextField(
                    controller: _barcodeCtrl,
                    focusNode: _barcodeFocus,
                    autofocus: true,
                    decoration: InputDecoration(
                      hintText: 'สแกนบาร์โค้ด / รหัสอะไหล่',
                      hintStyle: TextStyle(
                        fontSize: 13,
                        color: Theme.of(
                          context,
                        ).colorScheme.onSurface.withValues(alpha: 0.4),
                      ),
                      prefixIcon: Container(
                        padding: const EdgeInsets.all(10),
                        child: const Icon(
                          Icons.qr_code_scanner,
                          color: _orange,
                          size: 20,
                        ),
                      ),
                      suffixIcon: BarcodeScanButton(
                        onScanned: (v) async {
                          // Same path as typed / USB-scanner input. Products
                          // are read after the dialog closed, not as captured
                          // when the button was tapped.
                          _barcodeCtrl.text = v;
                          final fresh = await _productsFuture;
                          if (!mounted) return;
                          _submitBarcode(fresh);
                        },
                      ),
                      filled: true,
                      fillColor: isDark
                          ? Colors.white.withValues(alpha: 0.06)
                          : AppColors.gray100.withValues(alpha: 0.5),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide.none,
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: const BorderSide(
                          color: _orange,
                          width: 1.5,
                        ),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: const BorderSide(color: _orange, width: 2),
                      ),
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                    ),
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _submitBarcode(products),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 5,
                  child: TextField(
                    decoration: InputDecoration(
                      hintText: 'ค้นหาชื่อสินค้า…',
                      hintStyle: TextStyle(
                        fontSize: 13,
                        color: Theme.of(
                          context,
                        ).colorScheme.onSurface.withValues(alpha: 0.4),
                      ),
                      prefixIcon: Icon(
                        Icons.search,
                        color: Theme.of(
                          context,
                        ).colorScheme.onSurface.withValues(alpha: 0.4),
                        size: 20,
                      ),
                      filled: true,
                      fillColor: isDark
                          ? Colors.white.withValues(alpha: 0.06)
                          : AppColors.gray100.withValues(alpha: 0.5),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide.none,
                      ),
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                    ),
                    onChanged: (v) => setState(() => _search = v),
                  ),
                ),
              ],
            ),
          ),
          // ── Category chips ──
          FutureBuilder<List<String>>(
            future: _categoriesFuture,
            builder: (context, snap) {
              if (snap.connectionState != ConnectionState.done ||
                  snap.hasError) {
                return const SizedBox(height: 8);
              }
              final all = ['ทั้งหมด', ...snap.data ?? const <String>[]];
              return SizedBox(
                height: 46,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  children: [
                    for (final z in all) ...[
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: _categoryChip(z, catColors),
                      ),
                      if (z == 'ทั้งหมด')
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: _favoritesChip(),
                        ),
                    ],
                  ],
                ),
              );
            },
          ),
          const SizedBox(height: 8),
          // Phone width: the cart (and its warning) is the other tab, so a
          // refusal from a card tap ('สต็อกไม่พอ…') is shown here too.
          if (!_isWide && _priceWarning != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 60),
                child: SingleChildScrollView(child: _warningBanner()),
              ),
            ),
          // ── Product grid ──
          Expanded(
            child: filtered.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.search_off_rounded,
                          size: 56,
                          color: Theme.of(
                            context,
                          ).colorScheme.onSurface.withValues(alpha: 0.2),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'ไม่พบสินค้า',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: Theme.of(
                              context,
                            ).colorScheme.onSurface.withValues(alpha: 0.4),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          _onlyFavorites &&
                                  !products.any(
                                    (p) => _favorites.contains(p.id),
                                  )
                              // เจ้าของรับรอง 2026-10-08 (PR #672)
                              ? 'แตะ ☆ บนการ์ดสินค้าเพื่อเพิ่มเป็นสินค้าโปรด'
                              : 'ลองค้นหาด้วยคำอื่น หรือเปลี่ยนหมวดหมู่',
                          style: TextStyle(
                            fontSize: 13,
                            color: Theme.of(
                              context,
                            ).colorScheme.onSurface.withValues(alpha: 0.3),
                          ),
                        ),
                      ],
                    ),
                  )
                : GridView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 200,
                          mainAxisExtent: posCardExtent,
                          crossAxisSpacing: 10,
                          mainAxisSpacing: 10,
                        ),
                    itemCount: filtered.length,
                    itemBuilder: (ctx, i) => _productTile(
                      filtered[i],
                      catColors,
                      inCart[filtered[i].id] ?? 0,
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _categoryChip(String name, Map<String, String> catColors) {
    final isSelected = _filterZone == name;
    final isAll = name == 'ทั้งหมด';
    final catColor = isAll
        ? _orange
        : (_parseColor(catColors[name]) ?? AppColors.navyLight);

    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () => setState(() => _filterZone = name),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
            decoration: BoxDecoration(
              color: isSelected ? catColor : catColor.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: isSelected ? catColor : catColor.withValues(alpha: 0.25),
                width: isSelected ? 1.5 : 1,
              ),
            ),
            child: Text(
              name,
              style: TextStyle(
                color: isSelected ? Colors.white : catColor,
                fontWeight: isSelected ? FontWeight.w700 : FontWeight.w600,
                fontSize: 13,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The ⭐ chip: toggles "starred only"; combines with the selected category.
  Widget _favoritesChip() {
    final on = _onlyFavorites;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: const Key('pos-favorites-chip'),
        borderRadius: BorderRadius.circular(20),
        onTap: () => setState(() => _onlyFavorites = !on),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: on ? _orange : _orange.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: on ? _orange : _orange.withValues(alpha: 0.25),
              width: on ? 1.5 : 1,
            ),
          ),
          child: Icon(
            on ? Icons.star : Icons.star_border,
            size: 18,
            color: on ? Colors.white : _orange,
          ),
        ),
      ),
    );
  }

  Widget _productTile(
    ProductRow p,
    Map<String, String> catColors,
    int qtyInCart,
  ) {
    final isFavorite = _favorites.contains(p.id);
    final outOfStock = p.stock == 0;
    final catColor = _parseColor(catColors[p.category]) ?? AppColors.navyLight;
    final lowStock = !outOfStock && p.stock <= p.minStock;
    final stockColor = outOfStock
        ? AppColors.error
        : (lowStock ? _warnOrange : AppColors.successLight);
    final stockLabel = outOfStock
        ? 'หมด'
        : (lowStock ? 'สต็อกต่ำ' : 'มีสินค้า'); // 'มีสินค้า': agent ร่าง
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final muted = Theme.of(context).colorScheme.onSurface;
    final thumbUrl = _imageUrls?.thumb(p.imageKey);
    final previewUrl = _imageUrls?.preview(p.imageKey);
    // A dark disc behind an overlay icon keeps it readable on any picture.
    final overlayDisc = Colors.black.withValues(alpha: 0.35);

    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: Theme.of(context).dividerColor.withValues(alpha: 0.15),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.15 : 0.04),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: outOfStock
              ? null
              : () {
                  final err = _cart.add(p);
                  if (err != null) _warn(err);
                },
          splashColor: _orange.withValues(alpha: 0.15),
          highlightColor: _orange.withValues(alpha: 0.05),
          child: Stack(
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Picture (or the placeholder) — top of the card.
                  SizedBox(
                    key: Key('pos-card-image-${p.id}'),
                    height: posCardImageHeight,
                    child: ProductImage(url: thumbUrl),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // Part number + stock status
                          Row(
                            children: [
                              // 2:1 with the status label, which may shrink
                              // (ellipsis) on a narrow card at large text.
                              Expanded(
                                flex: 2,
                                child: Text(
                                  p.partNo,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontFamily: 'monospace',
                                    fontSize: 10,
                                    color: AppColors.steelBlue.withValues(
                                      alpha: 0.9,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                              Container(
                                width: 7,
                                height: 7,
                                decoration: BoxDecoration(
                                  color: stockColor,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 3),
                              Flexible(
                                child: Text(
                                  stockLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                    color: stockColor,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            p.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 13,
                              height: 1.25,
                            ),
                          ),
                          Text(
                            p.nameTH,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: muted.withValues(alpha: 0.55),
                            ),
                          ),
                          const Spacer(),
                          Text(
                            'คงเหลือ ${p.stock}',
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 11,
                              color: muted.withValues(alpha: 0.6),
                            ),
                          ),
                          Text(
                            baht(p.price),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 18,
                              color: _orange,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              // Category badge — top left of the picture, clear of the star.
              Positioned(
                top: 8,
                left: 8,
                right: 48,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: catColor,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      p.category,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
              // Already in the cart: how many — bottom left of the picture,
              // clear of the preview button.
              if (qtyInCart > 0)
                Positioned(
                  left: 8,
                  top: posCardImageHeight - 30,
                  child: Container(
                    key: Key('pos-card-in-cart-${p.id}'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: _orange,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.shopping_cart,
                          size: 13,
                          color: Colors.white,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '$qtyInCart',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              // Out-of-stock overlay
              if (outOfStock)
                Positioned.fill(
                  child: Container(
                    color: (isDark ? Colors.black : Colors.white).withValues(
                      alpha: 0.65,
                    ),
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.error,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: const Text(
                          'สินค้าหมด',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              // Favorite star — top right of the picture, its own 40 px tap
              // target (never the card's add-to-cart); drawn after the
              // out-of-stock overlay so a sold-out item can be starred.
              Positioned(
                top: 0,
                right: 0,
                child: SizedBox(
                  width: 40,
                  height: 40,
                  child: InkResponse(
                    key: Key('fav-star-${p.id}'),
                    radius: 20,
                    onTap: () => _toggleFavorite(p.id),
                    child: Center(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: overlayDisc,
                          shape: BoxShape.circle,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(
                            isFavorite ? Icons.star : Icons.star_border,
                            size: 20,
                            color: isFavorite ? _orange : Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              // Preview — bottom right of the picture, only when there is
              // one; its own 40 px tap, never the card's add-to-cart.
              if (previewUrl != null)
                Positioned(
                  top: posCardImageHeight - 40,
                  right: 0,
                  child: SizedBox(
                    width: 40,
                    height: 40,
                    child: Tooltip(
                      message: 'ดูรูป', // agent ร่าง
                      child: InkResponse(
                        key: Key('pos-image-preview-${p.id}'),
                        radius: 20,
                        onTap: () => _showImagePreview(p, previewUrl),
                        child: Center(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: overlayDisc,
                              shape: BoxShape.circle,
                            ),
                            child: const Padding(
                              padding: EdgeInsets.all(4),
                              child: Icon(
                                Icons.zoom_in,
                                size: 20,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// Enter in the field and a camera scan both land here.
  void _submitBarcode(List<ProductRow> products) {
    // Two-pane (keyboard / scanner): Enter unfocuses the field, so take it
    // back for the next scan — before a not-found dialog, which hands focus
    // back on close.
    if (_isWide) _barcodeFocus.requestFocus();
    // A sale in flight clears the cart when it lands, so a line added now
    // would vanish. Keep the scanned code in the field; Enter again once the
    // receipt is closed.
    if (_submitting) return;
    _handleBarcode(products);
  }

  void _handleBarcode(List<ProductRow> products) {
    final val = _barcodeCtrl.text.trim();
    if (val.isEmpty) return;
    final p = products
        .where((p) => p.partNo.toLowerCase() == val.toLowerCase())
        .firstOrNull;
    if (p != null) {
      final err = _cart.add(p);
      if (err != null) _warn(err);
      _barcodeCtrl.clear();
    } else {
      _alert('ไม่พบรหัส: $val');
      _barcodeCtrl.clear();
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // RIGHT: cart + payment
  // ─────────────────────────────────────────────────────────────────────────
  Widget _rightPanel(List<ProductRow> products) {
    final cart = context.watch<CartCubit>().state;
    final mechanicDelta = _cart.mechanicDelta;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Container(
      decoration: BoxDecoration(
        color: isDark
            ? Theme.of(context).colorScheme.surfaceContainerLowest
            : const Color(0xFFF8F6F2),
        border: Border(
          left: BorderSide(
            color: Theme.of(context).dividerColor.withValues(alpha: 0.15),
          ),
        ),
      ),
      // Park / quote / pay are pinned under the scrolling sections, so the
      // change row appearing (or anything else growing) never pushes the pay
      // button below the fold or moves it under a pointer mid-click (#476).
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: ListView(
              // Keep the payment section built while it is scrolled off, so a
              // short payment can focus the cash box ([_revealPayment]).
              scrollCacheExtent: const ScrollCacheExtent.pixels(2000),
              children: [
                // Parked strip
                FutureBuilder<List<ParkedSaleRow>>(
                  future: _parkedFuture,
                  builder: (context, snap) {
                    final parked = snap.data ?? const <ParkedSaleRow>[];
                    return parked.isEmpty
                        ? const SizedBox.shrink()
                        : _parkedStrip(parked);
                  },
                ),
                _customerSection(),
                _mechanicSection(),
                _cartSection(cart, products),
                _totalsSection(cart, mechanicDelta),
                _paymentSection(products),
              ],
            ),
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(
                  color: Theme.of(context).dividerColor.withValues(alpha: 0.15),
                ),
              ),
            ),
            child: _actionButtons(cart),
          ),
        ],
      ),
    );
  }

  Widget _section({Key? key, required Widget child}) => Container(
    key: key,
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    decoration: BoxDecoration(
      border: Border(
        bottom: BorderSide(
          color: Theme.of(context).dividerColor.withValues(alpha: 0.12),
        ),
      ),
    ),
    child: child,
  );

  Widget _label(String t) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Row(
      children: [
        Container(
          width: 3,
          height: 14,
          decoration: BoxDecoration(
            color: _orange,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 8),
        // Wraps instead of overflowing on a phone at large text; no letter
        // spacing — it pulls Thai tone marks off their letters.
        Flexible(
          child: Text(
            t,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: Theme.of(
                context,
              ).colorScheme.onSurface.withValues(alpha: 0.6),
            ),
          ),
        ),
      ],
    ),
  );

  Widget _parkedStrip(List<ParkedSaleRow> parked) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            _warnOrange.withValues(alpha: 0.08),
            _warnOrange.withValues(alpha: 0.03),
          ],
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
        ),
        border: Border(
          bottom: BorderSide(color: _warnOrange.withValues(alpha: 0.15)),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _label('⏸ บิลที่พัก (${parked.length})'),
          SizedBox(
            height: 48,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemCount: parked.length,
              itemBuilder: (ctx, i) => _parkedChip(parked[i]),
            ),
          ),
        ],
      ),
    );
  }

  Widget _parkedChip(ParkedSaleRow pk) {
    final lines = _decodeParkedLines(pk);
    final blob = _decodeBlob(pk);
    final total = (blob['total'] as num?)?.toDouble() ?? 0;
    final custName = (blob['customerName'] as String?)?.trim();
    final mechName = (blob['mechanicName'] as String?)?.trim();
    final firstName = lines.isNotEmpty ? lines.first.name : 'บิล';
    final title = (custName?.isNotEmpty == true)
        ? custName!
        : (mechName?.isNotEmpty == true ? mechName! : firstName);
    final suffix = lines.length > 1 ? ' +${lines.length - 1}' : '';
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => _handleResume(pk),
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 4, 2, 4),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: _warnOrange.withValues(alpha: 0.35)),
            boxShadow: [
              BoxShadow(
                color: _warnOrange.withValues(alpha: 0.08),
                blurRadius: 6,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.receipt_long, size: 15, color: _warnOrange),
              const SizedBox(width: 6),
              Text(
                '$title$suffix',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 12,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                baht(total),
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: _warnOrange,
                ),
              ),
              const SizedBox(width: 2),
              // Its own 36 px target: a 14 px ✕ next to "resume" was easy to
              // miss — and a miss resumes the bill instead.
              Tooltip(
                message: 'ลบบิลที่พัก', // owner-ratified 2026-10-12
                child: TapTarget(
                  minSize: 36,
                  onTap: () => _handleDeleteParked(pk),
                  child: Icon(
                    Icons.close,
                    size: 18,
                    color: Theme.of(
                      context,
                    ).colorScheme.onSurface.withValues(alpha: 0.55),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Customer ──
  Widget _customerSection() {
    return _section(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _label('ลูกค้า'),
          if (_selectedCustomer != null)
            _selectedChip(
              icon: Icons.person,
              title: _selectedCustomer!.nameTH,
              subtitle:
                  '${_selectedCustomer!.phone ?? ''} · ${_selectedCustomer!.points} แต้ม',
              onClear: () => setState(() => _selectedCustomer = null),
              clearKey: const Key('customer-chip-clear'),
            )
          else
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _custSearchCtrl,
                  decoration: InputDecoration(
                    hintText: 'ค้นหาลูกค้า / เบอร์โทร…',
                    hintStyle: TextStyle(
                      fontSize: 13,
                      color: Theme.of(
                        context,
                      ).colorScheme.onSurface.withValues(alpha: 0.4),
                    ),
                    prefixIcon: Icon(
                      Icons.person_search,
                      size: 18,
                      color: Theme.of(
                        context,
                      ).colorScheme.onSurface.withValues(alpha: 0.4),
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(
                        color: Theme.of(
                          context,
                        ).dividerColor.withValues(alpha: 0.3),
                      ),
                    ),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                  ),
                  onChanged: (v) => setState(() => _custSearch = v),
                ),
                if (_custSearch.isNotEmpty)
                  FutureBuilder<List<CustomerRow>>(
                    future: _customersFuture,
                    builder: (context, snap) {
                      if (!snap.hasData) return const SizedBox.shrink();
                      final customers = snap.data!;
                      final q = _custSearch.toLowerCase();
                      final list = customers
                          .where(
                            (c) =>
                                c.name.toLowerCase().contains(q) ||
                                c.nameTH.contains(q) ||
                                (c.phone ?? '').contains(q) ||
                                c.code.toLowerCase().contains(q),
                          )
                          .take(4)
                          .toList();
                      if (list.isEmpty) {
                        return Padding(
                          padding: const EdgeInsets.all(12),
                          child: Text(
                            'ไม่พบลูกค้า',
                            style: TextStyle(
                              fontSize: 12,
                              color: Theme.of(
                                context,
                              ).colorScheme.onSurface.withValues(alpha: 0.5),
                            ),
                          ),
                        );
                      }
                      return Container(
                        margin: const EdgeInsets.only(top: 6),
                        decoration: BoxDecoration(
                          color: Theme.of(
                            context,
                          ).colorScheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(10),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.06),
                              blurRadius: 8,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        child: Column(
                          children: [
                            for (final c in list)
                              InkWell(
                                borderRadius: BorderRadius.circular(8),
                                onTap: () {
                                  _custSearchCtrl.clear();
                                  setState(() {
                                    _selectedCustomer = c;
                                    _custSearch = '';
                                  });
                                },
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 10,
                                  ),
                                  child: Row(
                                    children: [
                                      CircleAvatar(
                                        radius: 14,
                                        backgroundColor: AppColors.steelBlue
                                            .withValues(alpha: 0.15),
                                        child: Icon(
                                          Icons.person,
                                          size: 14,
                                          color: AppColors.steelBlue,
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Text(
                                          c.nameTH,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w600,
                                            fontSize: 13,
                                          ),
                                        ),
                                      ),
                                      Text(
                                        c.phone ?? '',
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: Theme.of(context)
                                              .colorScheme
                                              .onSurface
                                              .withValues(alpha: 0.5),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
              ],
            ),
        ],
      ),
    );
  }

  // ── Mechanic ──
  Widget _mechanicSection() {
    return _section(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _label('🔧 ช่าง (ปรับราคาช่าง)'),
          if (_selectedMechanic != null)
            _selectedChip(
              icon: Icons.build,
              title:
                  '${_selectedMechanic!.nameTH ?? _selectedMechanic!.name} (${_selectedMechanic!.code})',
              subtitle:
                  _selectedMechanic!.shopName ?? _selectedMechanic!.phone ?? '',
              highlight: true,
              onClear: () => setState(() => _selectedMechanic = null),
              clearKey: const Key('mechanic-chip-clear'),
            )
          else
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _mechSearchCtrl,
                  decoration: InputDecoration(
                    hintText: 'ค้นหาช่าง / ชื่อเล่น / เบอร์…',
                    hintStyle: TextStyle(
                      fontSize: 13,
                      color: Theme.of(
                        context,
                      ).colorScheme.onSurface.withValues(alpha: 0.4),
                    ),
                    prefixIcon: Icon(
                      Icons.build,
                      size: 18,
                      color: Theme.of(
                        context,
                      ).colorScheme.onSurface.withValues(alpha: 0.4),
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(
                        color: Theme.of(
                          context,
                        ).dividerColor.withValues(alpha: 0.3),
                      ),
                    ),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                  ),
                  onChanged: (v) => setState(() => _mechSearch = v),
                ),
                if (_mechSearch.isNotEmpty)
                  FutureBuilder<List<MechanicRow>>(
                    future: _mechanicsFuture,
                    builder: (context, snap) {
                      if (!snap.hasData) return const SizedBox.shrink();
                      final mechanics = snap.data!;
                      final q = _mechSearch.toLowerCase();
                      final list = mechanics
                          .where(
                            (m) =>
                                (m.nameTH ?? '').contains(q) ||
                                (m.nickname ?? '').contains(q) ||
                                (m.phone ?? '').contains(q) ||
                                m.code.toLowerCase().contains(q) ||
                                (m.shopName ?? '').toLowerCase().contains(q),
                          )
                          .take(5)
                          .toList();
                      if (list.isEmpty) {
                        return Padding(
                          padding: const EdgeInsets.all(12),
                          child: Text(
                            'ไม่พบช่าง — เพิ่มในเมนู "ลูกค้า·ช่าง"',
                            style: TextStyle(
                              fontSize: 12,
                              color: Theme.of(
                                context,
                              ).colorScheme.onSurface.withValues(alpha: 0.5),
                            ),
                          ),
                        );
                      }
                      return Container(
                        margin: const EdgeInsets.only(top: 6),
                        decoration: BoxDecoration(
                          color: Theme.of(
                            context,
                          ).colorScheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(10),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.06),
                              blurRadius: 8,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        child: Column(
                          children: [
                            for (final m in list)
                              InkWell(
                                borderRadius: BorderRadius.circular(8),
                                onTap: () {
                                  _mechSearchCtrl.clear();
                                  setState(() {
                                    _selectedMechanic = m;
                                    _mechSearch = '';
                                  });
                                },
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 10,
                                  ),
                                  child: Row(
                                    children: [
                                      CircleAvatar(
                                        radius: 14,
                                        backgroundColor: _orange.withValues(
                                          alpha: 0.12,
                                        ),
                                        child: const Icon(
                                          Icons.build,
                                          size: 14,
                                          color: _orange,
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Text(
                                          m.nameTH ?? m.name,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w600,
                                            fontSize: 13,
                                          ),
                                        ),
                                      ),
                                      Text(
                                        m.shopName ?? m.phone ?? '',
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: Theme.of(context)
                                              .colorScheme
                                              .onSurface
                                              .withValues(alpha: 0.5),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _selectedChip({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onClear,
    bool highlight = false,
    Key? clearKey,
  }) {
    final accentColor = highlight ? _orange : AppColors.steelBlue;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: accentColor.withValues(alpha: highlight ? 0.08 : 0.06),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: accentColor.withValues(alpha: highlight ? 0.35 : 0.2),
        ),
      ),
      child: Row(
        children: [
          CircleAvatar(
            radius: 16,
            backgroundColor: accentColor.withValues(alpha: 0.15),
            child: Icon(icon, size: 16, color: accentColor),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                  ),
                ),
                if (subtitle.isNotEmpty)
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(
                        context,
                      ).colorScheme.onSurface.withValues(alpha: 0.55),
                    ),
                  ),
              ],
            ),
          ),
          // 36 px circle drawn inside a 48x48 hit area (UX review R10).
          IconButton(
            key: clearKey,
            padding: EdgeInsets.zero,
            visualDensity: VisualDensity.standard,
            constraints: const BoxConstraints.tightFor(width: 48, height: 48),
            icon: Container(
              width: 36,
              height: 36,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: Theme.of(
                  context,
                ).colorScheme.onSurface.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(18),
              ),
              child: const Icon(Icons.close, size: 18),
            ),
            onPressed: onClear,
          ),
        ],
      ),
    );
  }

  // ── Cart items ──
  Widget _cartSection(List<CartLine> cart, List<ProductRow> products) {
    return _section(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              // Wrap: with a mechanic picked the chip drops under the title
              // on a narrow pane instead of overflowing it.
              Expanded(
                child: Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _label('รายการสินค้า (${cart.length})'),
                    if (_selectedMechanic != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: _orange.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Text(
                            'คลิกราคาเพื่อปรับ',
                            style: TextStyle(
                              color: _orange,
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (cart.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  // Icon-only (tooltip 'ล้างรายการ') to fit the 400 px pane.
                  child: IconButton(
                    key: const Key('cart-clear-all'),
                    tooltip: 'ล้างรายการ',
                    onPressed: (_submitting || _parkedBusy)
                        ? null
                        : _confirmClearCart,
                    // 48x48 hit area (UX review R10); the icon stays 20 px.
                    visualDensity: VisualDensity.standard,
                    constraints: const BoxConstraints.tightFor(
                      width: 48,
                      height: 48,
                    ),
                    padding: EdgeInsets.zero,
                    color: Theme.of(context).colorScheme.error,
                    icon: const Icon(Icons.delete_sweep_outlined, size: 20),
                  ),
                ),
            ],
          ),
          if (cart.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 28),
              child: Column(
                children: [
                  Icon(
                    Icons.shopping_cart_outlined,
                    size: 40,
                    color: Theme.of(
                      context,
                    ).colorScheme.onSurface.withValues(alpha: 0.15),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'ยังไม่มีสินค้า',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: Theme.of(
                        context,
                      ).colorScheme.onSurface.withValues(alpha: 0.35),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'สแกนหรือเลือกสินค้าด้านซ้าย',
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(
                        context,
                      ).colorScheme.onSurface.withValues(alpha: 0.25),
                    ),
                  ),
                ],
              ),
            )
          else
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 320),
              child: ListView(
                shrinkWrap: true,
                children: [for (final it in cart) _cartRow(it, products)],
              ),
            ),
          if (_priceWarning != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: _warningBanner(),
            ),
        ],
      ),
    );
  }

  /// The message box ([_priceWarning]) with its close button: red with ⚠, or
  /// neutral for a plain notice ([_warningIsInfo]). The light
  /// theme uses the error red itself for the text: the dark theme's pale red
  /// is unreadable on a light pink box.
  Widget _warningBanner() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final scheme = Theme.of(context).colorScheme;
    final info = _warningIsInfo;
    final fg = info
        ? scheme.onSurface
        : (isDark ? const Color(0xFFFF8B7A) : AppColors.error);
    return Container(
      key: const Key('checkout-warning'),
      padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
      decoration: BoxDecoration(
        color: info
            ? scheme.surfaceContainerHigh
            : AppColors.error.withValues(alpha: isDark ? 0.15 : 0.08),
        border: Border.all(
          color: info ? Theme.of(context).dividerColor : AppColors.error,
        ),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text(
                info ? _priceWarning! : '⚠ $_priceWarning',
                style: TextStyle(
                  color: fg,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          TapTarget(
            key: const Key('price-warning-close'),
            minSize: 48,
            onTap: _clearWarn,
            child: Icon(Icons.close, size: 18, color: fg),
          ),
        ],
      ),
    );
  }

  Widget _cartRow(CartLine item, List<ProductRow> products) {
    final isEditing = _editingPriceId == item.productId;
    final product = products.where((p) => p.id == item.productId).firstOrNull;
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: Theme.of(context).dividerColor.withValues(alpha: 0.08),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
                if (item.partNo != null)
                  Text(
                    item.partNo!,
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 10,
                      color: AppColors.steelBlue.withValues(alpha: 0.7),
                    ),
                  ),
                const SizedBox(height: 3),
                _linePriceControl(item, isEditing),
              ],
            ),
          ),
          const SizedBox(width: 8),
          // qty control — pill shape
          Container(
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // At qty 1 the minus removes the line (setQty → 0), so it
                // shows a bin instead of a minus.
                _qtyBtn(
                  item.qty <= 1 ? Icons.delete_outline : Icons.remove,
                  () {
                    final err = _cart.setQty(
                      item.productId,
                      item.qty - 1,
                      product,
                    );
                    if (err != null) _warn(err);
                  },
                  color: item.qty <= 1
                      ? Theme.of(context).colorScheme.error
                      : null,
                ),
                // Tap the number to type a quantity (12 bolts = one entry,
                // not 11 taps on +).
                Tooltip(
                  message: 'แตะเพื่อพิมพ์จำนวน', // owner-ratified 2026-10-12
                  child: InkWell(
                    key: Key('cart-qty-${item.productId}'),
                    borderRadius: BorderRadius.circular(6),
                    onTap: () => _promptQty(item, product),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minWidth: 28,
                        minHeight: 30,
                      ),
                      child: Center(
                        widthFactor: 1,
                        child: Text(
                          '${item.qty}',
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 15,
                            decoration: TextDecoration.underline,
                            decorationStyle: TextDecorationStyle.dotted,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                _qtyBtn(Icons.add, () {
                  final err = _cart.setQty(
                    item.productId,
                    item.qty + 1,
                    product,
                  );
                  if (err != null) _warn(err);
                }),
              ],
            ),
          ),
          const SizedBox(width: 10),
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 65),
            child: MoneyText(
              item.price * item.qty,
              scaleDown: true,
              color: _orange,
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
            ),
          ),
        ],
      ),
    );
  }

  Widget _linePriceControl(CartLine item, bool isEditing) {
    if (isEditing) {
      final ctrl = TextEditingController(text: item.price.toString());
      return SizedBox(
        width: 90,
        child: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: moneyInputFormatters,
          decoration: const InputDecoration(
            isDense: true,
            border: OutlineInputBorder(),
            enabledBorder: OutlineInputBorder(
              borderSide: BorderSide(color: _orange, width: 2),
            ),
            focusedBorder: OutlineInputBorder(
              borderSide: BorderSide(color: _orange, width: 2),
            ),
            contentPadding: EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          ),
          onSubmitted: (v) => _commitPrice(item.productId, v),
          onTapOutside: (_) => _commitPrice(item.productId, ctrl.text),
        ),
      );
    }
    final mechSel = _selectedMechanic != null;
    final priceButton = OutlinedButton(
      key: Key('cart-price-${item.productId}'),
      onPressed: mechSel
          ? () => setState(() => _editingPriceId = item.productId)
          : null,
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        minimumSize: const Size(0, 28),
        // The outline stays 28 px tall; `padded` + standard density give it
        // a 48x48 hit area on every platform (UX review R10) — desktop/web
        // otherwise default to compact + shrinkWrap.
        visualDensity: VisualDensity.standard,
        tapTargetSize: MaterialTapTargetSize.padded,
        side: BorderSide(
          color: item.overridden ? _orange : Theme.of(context).dividerColor,
        ),
        backgroundColor: item.overridden
            ? _orange.withValues(alpha: 0.18)
            : null,
        foregroundColor: item.overridden
            ? _orange
            : Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.7),
      ),
      child: Text(
        '${baht(item.price)}${item.overridden ? ' ✎' : ''}',
        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
      ),
    );
    if (!item.overridden) {
      return Align(alignment: Alignment.centerLeft, child: priceButton);
    }
    // Overridden: keep the "ปกติ ฿…" annotation + reset on a SECOND line so the
    // button and its annotation never have to share one line in the narrow
    // (~140–180dp) cart name column — the old single Row overflowed here.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        priceButton,
        const SizedBox(height: 2),
        // Wrap, not Row: the reset keeps its 48 px hit area (UX review R10)
        // and drops under the annotation when the name column is narrower
        // than both (a 320 px phone) instead of overflowing.
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              'ปกติ ${baht(item.originalPrice)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                decoration: TextDecoration.lineThrough,
                color: Theme.of(
                  context,
                ).colorScheme.onSurface.withValues(alpha: 0.5),
              ),
            ),
            TapTarget(
              key: Key('cart-price-reset-${item.productId}'),
              minSize: 48,
              onTap: () => _cart.resetPrice(item.productId),
              child: const Icon(Icons.refresh, size: 18),
            ),
          ],
        ),
      ],
    );
  }

  void _commitPrice(String productId, String value) {
    final p = double.tryParse(value) ?? 0;
    final err = _cart.setPrice(productId, p);
    setState(() => _editingPriceId = null);
    if (err != null) _warn(err);
  }

  // 30dp visual chip kept, but TapTarget gives it a ≥48dp hit area — these are
  // the most-tapped controls on a touch POS.
  Widget _qtyBtn(IconData icon, VoidCallback onTap, {Color? color}) =>
      TapTarget(
        minSize: 48,
        onTap: onTap,
        child: Container(
          width: 30,
          height: 30,
          alignment: Alignment.center,
          child: Icon(
            icon,
            size: 18,
            color:
                color ??
                Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.7),
          ),
        ),
      );

  /// Type a line's quantity. The typed number goes through the same
  /// [CartCubit.setQty] as the +/- buttons (stock check; 0 removes the line).
  Future<void> _promptQty(CartLine item, ProductRow? product) async {
    final qty = await showDialog<int>(
      context: context,
      builder: (ctx) => _QtyDialog(item: item, product: product),
    );
    if (qty == null || qty == item.qty || !mounted) return;
    final err = _cart.setQty(item.productId, qty, product);
    if (err != null) _warn(err);
  }

  // ── Totals ──
  Widget _totalsSection(List<CartLine> cart, double mechanicDelta) {
    final subtotal = _subtotal;
    final total = _total;
    return _section(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _totalRow('ยอดรวม', baht(subtotal)),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'ส่วนลด',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: Theme.of(
                    context,
                  ).colorScheme.onSurface.withValues(alpha: 0.55),
                ),
              ),
              const SizedBox(width: 8),
              // The field shrinks below 110 rather than overflow a phone row.
              Expanded(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    SegmentedButton<bool>(
                      key: const Key('discountModeToggle'),
                      showSelectedIcon: false,
                      // 48 px tall hit area (UX review R10); stays
                      // horizontally compact so it fits a 320 px phone.
                      style: const ButtonStyle(
                        visualDensity: VisualDensity(horizontal: -2),
                        tapTargetSize: MaterialTapTargetSize.padded,
                      ),
                      segments: const [
                        ButtonSegment(
                          value: false,
                          label: Text('฿'),
                          tooltip: 'ส่วนลดเป็นบาท',
                        ),
                        ButtonSegment(
                          value: true,
                          label: Text('%'),
                          tooltip: 'ส่วนลดเป็นเปอร์เซ็นต์',
                        ),
                      ],
                      selected: {_discountIsPct},
                      onSelectionChanged: (sel) {
                        final toPct = sel.first;
                        if (toPct == _discountIsPct) return;
                        setState(() {
                          if (toPct) {
                            // A fresh percent: the old baht figure is not a percent.
                            _discountIsPct = true;
                            _discountPct = 0;
                            _discountAmount = 0;
                            _discountCtrl.clear();
                          } else {
                            // Keep the amount the percent produced, now as baht.
                            _setDiscountAmount(_discount);
                          }
                        });
                      },
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: SizedBox(
                        width: 110,
                        child: TextField(
                          controller: _discountCtrl,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          inputFormatters: _discountIsPct
                              ? percentInputFormatters
                              : moneyInputFormatters,
                          textAlign: TextAlign.right,
                          decoration: InputDecoration(
                            prefixText: _discountIsPct ? null : '฿',
                            suffixText: _discountIsPct ? '%' : null,
                            isDense: true,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                              borderSide: BorderSide(
                                color: Theme.of(
                                  context,
                                ).dividerColor.withValues(alpha: 0.3),
                              ),
                            ),
                            hintText: '0',
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                          ),
                          onChanged: (v) {
                            final raw = double.tryParse(v) ?? 0;
                            if (_discountIsPct) {
                              // 0–100 is enforced by percentInputFormatters.
                              setState(() => _discountPct = raw);
                              return;
                            }
                            final d = raw < 0
                                ? 0.0
                                : (raw > subtotal ? subtotal : raw);
                            setState(() => _discountAmount = d);
                            if (d != raw) {
                              _syncDiscountText();
                              _discountCtrl.selection = TextSelection.collapsed(
                                offset: _discountCtrl.text.length,
                              );
                            }
                          },
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (_discountIsPct)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '= ${baht(_discount)}',
                key: const Key('discountPctBaht'),
                textAlign: TextAlign.right,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: Theme.of(
                    context,
                  ).colorScheme.onSurface.withValues(alpha: 0.7),
                ),
              ),
            ),
          if (_selectedMechanic != null && mechanicDelta.abs() > 0.01) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: mechanicDelta > 0
                    ? AppColors.successLight.withValues(alpha: 0.1)
                    : _warnOrange.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: mechanicDelta > 0
                      ? AppColors.successLight.withValues(alpha: 0.25)
                      : _warnOrange.withValues(alpha: 0.3),
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    mechanicDelta > 0
                        ? '↑ ช่างได้ส่วนต่าง'
                        : '↓ เครดิตช่าง (ลดราคา)',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: mechanicDelta > 0
                          ? const Color(0xFF2ECC71)
                          : _warnOrange,
                    ),
                  ),
                  Text(
                    '${mechanicDelta > 0 ? '+' : ''}${baht(mechanicDelta.abs())}',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: mechanicDelta > 0
                          ? const Color(0xFF2ECC71)
                          : _warnOrange,
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          // Grand total — navy gradient container
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [AppColors.navyDeep, AppColors.navyMid],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(12),
              boxShadow: [
                BoxShadow(
                  color: AppColors.navy.withValues(alpha: 0.25),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'รวมทั้งสิ้น',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: Colors.white70,
                  ),
                ),
                const SizedBox(width: 12),
                // The number the clerk reads out: as large as the pane
                // allows, shrinking instead of overflowing on a phone.
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: Text(
                      baht(total),
                      key: const Key('checkout-grand-total'),
                      style: const TextStyle(
                        fontSize: 30,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                      ),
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

  Widget _totalRow(String l, String r) => Row(
    mainAxisAlignment: MainAxisAlignment.spaceBetween,
    children: [
      Text(
        l,
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          color: Theme.of(
            context,
          ).colorScheme.onSurface.withValues(alpha: 0.55),
        ),
      ),
      Text(
        r,
        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
      ),
    ],
  );

  // ── Payment ──
  Widget _paymentSection(List<ProductRow> products) {
    final total = _total;
    final baseMethods = ['เงินสด', 'โอน/QR'];
    final methods = _selectedMechanic != null
        ? [...baseMethods, 'เครดิตช่าง']
        : baseMethods;

    return _section(
      key: _paymentKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _label('ชำระเงิน'),
          // Segmented-control-style payment buttons
          Container(
            decoration: BoxDecoration(
              color: Theme.of(
                context,
              ).colorScheme.surfaceContainerHigh.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                for (var i = 0; i < methods.length; i++)
                  Expanded(child: _payButton(methods[i], total)),
              ],
            ),
          ),
          if (_payMethod == 'เครดิตช่าง' && _selectedMechanic != null)
            _creditPanel(total),
          if (_payMethod == 'โอน/QR')
            QrPaymentPanel(
              accounts: _accounts,
              selected: _qrAccount,
              total: total,
              onSelect: (a) => setState(() => _payAccountId = a.id),
            ),
          if (_payMethod == 'เงินสด') ...[
            const SizedBox(height: 12),
            ScanGuard(
              controller: _cashCtrl,
              onScan: (code) {
                _barcodeCtrl.text = code;
                _submitBarcode(products);
                setState(() {}); // the change row, back to the earlier cash
              },
              child: TextField(
                controller: _cashCtrl,
                focusNode: _cashFocus,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: moneyInputFormatters,
                textAlign: TextAlign.right,
                style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
                decoration: InputDecoration(
                  hintText: 'รับเงิน ฿…',
                  errorText:
                      _cashShort &&
                          (double.tryParse(_cashCtrl.text.trim()) ?? 0) < total
                      ? 'รับเงินไม่ครบ'
                      : null,
                  hintStyle: TextStyle(
                    fontSize: 20,
                    color: Theme.of(
                      context,
                    ).colorScheme.onSurface.withValues(alpha: 0.3),
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(
                      color: Theme.of(
                        context,
                      ).dividerColor.withValues(alpha: 0.3),
                    ),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: const BorderSide(color: _orange, width: 1.5),
                  ),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 14,
                  ),
                ),
                onChanged: (_) => _onCashChanged(),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                for (final v in _quickCash(total))
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 3),
                      child: _quickBtn(v),
                    ),
                  ),
              ],
            ),
            _changeRow(total),
          ],
        ],
      ),
    );
  }

  Widget _payButton(String m, double total) {
    final isCredit = m == 'เครดิตช่าง';
    final active = _payMethod == m;
    final wouldExceed =
        isCredit &&
        _selectedMechanic != null &&
        (_selectedMechanic!.creditBalance + total) >
            _selectedMechanic!.creditLimit;
    final IconData icon = m == 'เงินสด'
        ? Icons.payments_outlined
        : m == 'โอน/QR'
        ? Icons.qr_code
        : Icons.credit_score;

    // InkWell, not a bare GestureDetector: a ripple on touch, and reachable
    // with Tab + Enter on a keyboard.
    return Padding(
      padding: const EdgeInsets.all(3),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () {
            setState(() {
              _payMethod = m;
              _pinPayAccount();
            });
            if (m == 'โอน/QR') unawaited(_refreshAccounts());
          },
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 2),
            decoration: BoxDecoration(
              color: active
                  ? (isCredit ? _warnOrange : _orange)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
              boxShadow: active
                  ? [
                      BoxShadow(
                        color: (isCredit ? _warnOrange : _orange).withValues(
                          alpha: 0.2,
                        ),
                        blurRadius: 6,
                        offset: const Offset(0, 2),
                      ),
                    ]
                  : null,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icon,
                  size: 20,
                  color: active
                      ? Colors.white
                      : Theme.of(
                          context,
                        ).colorScheme.onSurface.withValues(alpha: 0.5),
                ),
                const SizedBox(height: 3),
                Text(
                  '$m${wouldExceed ? ' ⚠' : ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                    fontSize: 13,
                    color: active
                        ? Colors.white
                        : Theme.of(
                            context,
                          ).colorScheme.onSurface.withValues(alpha: 0.7),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _creditPanel(double total) {
    final m = _selectedMechanic!;
    final after = m.creditBalance + total;
    final exceed = after > m.creditLimit;
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _warnOrange.withValues(alpha: 0.07),
        border: Border.all(color: _warnOrange.withValues(alpha: 0.3)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _creditRow('ยอดค้างเดิม', baht(m.creditBalance)),
          const SizedBox(height: 6),
          _creditRow('+ บิลนี้', baht(total)),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.only(top: 6),
            decoration: const BoxDecoration(
              border: Border(
                top: BorderSide(
                  color: Color(0x66D4820A),
                  style: BorderStyle.solid,
                ),
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'ยอดค้างหลังบิลนี้',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 14,
                    color: _warnOrange,
                  ),
                ),
                Text(
                  baht(after),
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 16,
                    color: _warnOrange,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'วงเงิน ${baht(m.creditLimit)}',
            style: TextStyle(
              fontSize: 11,
              color: Theme.of(
                context,
              ).colorScheme.onSurface.withValues(alpha: 0.45),
            ),
          ),
          if (exceed)
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text(
                '⚠ เกินวงเงินเครดิต!',
                style: TextStyle(
                  color: AppColors.error,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _creditRow(String l, String r) => Row(
    mainAxisAlignment: MainAxisAlignment.spaceBetween,
    children: [
      Text(
        l,
        style: TextStyle(
          fontSize: 12,
          color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6),
        ),
      ),
      Text(
        r,
        style: TextStyle(
          fontSize: 12,
          color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6),
        ),
      ),
    ],
  );

  List<num> _quickCash(double total) {
    final raw = <num>[
      total,
      (total / 100).ceil() * 100,
      (total / 500).ceil() * 500,
      1000,
    ];
    final seen = <num>{};
    final out = <num>[];
    for (final v in raw) {
      // An empty cart totals 0: a "฿0" chip is no amount to receive (#476).
      if (v > 0 && v >= total && !seen.contains(v)) {
        seen.add(v);
        out.add(v);
      }
    }
    return out.take(4).toList();
  }

  Widget _quickBtn(num v) => Material(
    color: Colors.transparent,
    child: InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () {
        _cashCtrl.text = v.toString();
        _onCashChanged();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: Theme.of(
            context,
          ).colorScheme.surfaceContainerHigh.withValues(alpha: 0.6),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Center(
          child: Text(
            baht(v),
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
          ),
        ),
      ),
    ),
  );

  Widget _changeRow(double total) {
    final cash = double.tryParse(_cashCtrl.text.trim()) ?? 0;
    final change = cash - total;
    if (_cashCtrl.text.isEmpty) return const SizedBox.shrink();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    // Short: say by how much now, instead of only 'รับเงินไม่ครบ' on pay.
    final short = change < 0;
    // The bright green reads on navy; on the light cream it needs the
    // darker brand green to be legible.
    final Color tone = short
        ? Theme.of(context).colorScheme.error
        : (isDark ? const Color(0xFF2ECC71) : AppColors.success);
    return Container(
      key: Key(short ? 'cash-short' : 'cash-change'),
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tone.withValues(alpha: 0.3)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            short ? 'ยังขาด' : 'เงินทอน', // 'ยังขาด': owner-ratified 2026-10-12
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 16,
              color: tone,
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Text(
                baht(change.abs()),
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 24,
                  color: tone,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── Action buttons ──
  Widget _actionButtons(List<CartLine> cart) {
    final empty = cart.isEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: empty ? null : _handlePark,
                  icon: const Icon(Icons.pause_circle_outline, size: 18),
                  label: const Text(
                    'พักบิล',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                  ),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: _warnOrange,
                    side: BorderSide(
                      color: _warnOrange.withValues(alpha: 0.5),
                      width: 1.5,
                    ),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: SyncStatusBuilder(
                  builder: (context, status, isDegraded) {
                    final disabled = empty || isDegraded;
                    return OutlinedButton.icon(
                      onPressed: disabled ? null : _handleSaveQuote,
                      icon: const Icon(Icons.description_outlined, size: 18),
                      label: const Text(
                        'ใบเสนอราคา',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                        ),
                      ),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF5B97F0),
                        side: BorderSide(
                          color: const Color(0xFF2A6FDB).withValues(alpha: 0.5),
                          width: 1.5,
                        ),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          // Checkout button — gradient + glow
          SizedBox(
            width: double.infinity,
            child: Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: (empty || _submitting)
                      ? [Colors.grey.shade400, Colors.grey.shade500]
                      : [_orange, AppColors.orangeDark],
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                ),
                borderRadius: BorderRadius.circular(12),
                boxShadow: (empty || _submitting)
                    ? null
                    : [
                        BoxShadow(
                          color: _orange.withValues(alpha: 0.35),
                          blurRadius: 14,
                          offset: const Offset(0, 4),
                        ),
                      ],
              ),
              child: Material(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(12),
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: (empty || _submitting) ? null : _handleCheckout,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          _submitting
                              ? Icons.hourglass_top
                              : Icons.check_circle,
                          color: Colors.white,
                          size: 22,
                        ),
                        const SizedBox(width: 8),
                        // Shrinks rather than overflows for a big total on a
                        // phone or under whole-screen zoom.
                        Flexible(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              _submitting
                                  ? 'กำลังบันทึก…'
                                  // agent ร่าง — owner approval
                                  : 'ชำระเงิน  ${baht(_total)} · $_payMethod',
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 20,
                                letterSpacing: 0.3,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                        // The F9 shortcut (two-pane only, see build).
                        if (_isWide && !empty && !_submitting) ...[
                          const SizedBox(width: 10),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(color: Colors.white70),
                            ),
                            child: const Text(
                              'F9',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: Colors.white70,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The qty-entry dialog behind a tap on a cart line's number. Pops the typed
/// quantity (null on cancel / blank); the caller applies it via setQty.
class _QtyDialog extends StatefulWidget {
  const _QtyDialog({required this.item, required this.product});

  final CartLine item;
  final ProductRow? product;

  @override
  State<_QtyDialog> createState() => _QtyDialogState();
}

class _QtyDialogState extends State<_QtyDialog> {
  // The whole current qty starts selected, so typing replaces it — mobile
  // does not select on focus ("1" then typing 12 would read 112).
  late final _ctrl = TextEditingController(text: '${widget.item.qty}')
    ..selection = TextSelection(
      baseOffset: 0,
      extentOffset: '${widget.item.qty}'.length,
    );

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() => Navigator.pop(context, int.tryParse(_ctrl.text.trim()));

  @override
  Widget build(BuildContext context) {
    final product = widget.product;
    // iPad keyboard: scroll the field into view above it.
    return InstantKeyboardInset(child: AlertDialog(
      scrollable: true,
      title: Text(
        widget.item.name,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      content: TextField(
        key: const Key('cart-qty-input'),
        controller: _ctrl,
        autofocus: true,
        keyboardType: TextInputType.number,
        inputFormatters: [
          FilteringTextInputFormatter.digitsOnly,
          LengthLimitingTextInputFormatter(5),
        ],
        textAlign: TextAlign.center,
        style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w800),
        decoration: InputDecoration(
          labelText: 'จำนวน', // owner-ratified 2026-10-12
          helperText: product == null ? null : 'คงเหลือ ${product.stock}',
          border: const OutlineInputBorder(),
        ),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('ยกเลิก'),
        ),
        FilledButton(onPressed: _submit, child: const Text('ตกลง')),
      ],
    ));
  }
}

Color? _parseColor(String? hex) {
  if (hex == null) return null;
  var h = hex.replaceFirst('#', '');
  if (h.length == 6) h = 'FF$h';
  final v = int.tryParse(h, radix: 16);
  return v == null ? null : Color(v);
}
