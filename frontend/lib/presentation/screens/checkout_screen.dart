// checkout_screen.dart — POS Checkout / Sales (port of pos/CheckoutScreen.jsx;
// layout: UX stage C, docs/report/ux-overhaul-2026-12-25/PLAN.md §3).
//
// Two steps on one screen:
//  • The bill: products (search + scan, categories, cards) beside the bill
//    (customer, mechanic with per-line PRICE OVERRIDE, lines, discount, total,
//    park, pay). Phone width: two tabs.
//  • Paying: PaymentStep covers the products, the bill stays beside it
//    read-only. Going back loses nothing.
//
// This file owns the state and the rules; the widgets take values and
// callbacks:
//    checkout_product_pane.dart  search box, category chips, product grid
//    checkout_product_card.dart  one product, the picture preview
//    checkout_bill_pane.dart     the bill, the parked bills
//    checkout_cart_line.dart     one line, the quantity dialog
//    checkout_party_picker.dart  customer / mechanic picker
//    payment_step.dart           cash, transfer, credit
//    scan_keys.dart              tells a USB scan from typing
//
// JS behaviour parity:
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
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';

import '../../core/errors/pos_exception.dart';
import '../../core/network/server_error_resolver.dart';
import '../../core/router/app_router.dart';
import '../../core/theme/app_breakpoints.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tones.dart';
import '../../core/theme/app_type.dart';
import '../../core/utils/ids.dart';
import '../../core/utils/money.dart';
import '../../core/utils/product_image.dart';
import '../../data/db/database.dart';
import '../../data/repositories/api/api_wire.dart' show noOpenShiftForSale;
import '../../data/repositories/api_settings_repository.dart';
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
import '../../domain/search/product_search.dart';
import '../blocs/cart_cubit.dart';
import '../blocs/pending_quote_cubit.dart';
import '../widgets/checkout_bill_pane.dart';
import '../widgets/checkout_cart_line.dart' show thaiNameFirst;
import '../widgets/checkout_party_picker.dart';
import '../widgets/checkout_product_pane.dart';
import '../widgets/device_role_banner.dart';
import '../widgets/instant_keyboard_inset.dart';
import '../widgets/low_stock_alert.dart';
import '../widgets/not_loaded.dart' show mayBeOnServer;
import '../widgets/payment_step.dart';
import '../widgets/receipt_view.dart';
import '../widgets/scan_guard.dart' show isImplausibleCash;
import '../widgets/scan_keys.dart';
import '../widgets/sync_status_builder.dart';
import '../widgets/tap_target.dart';
import '../widgets/unclear_sale_dialog.dart';

class CheckoutScreen extends StatefulWidget {
  const CheckoutScreen({super.key, this.search = ''});

  /// In the search box when the screen opens (a part number from ค้นหาตามรุ่นรถ).
  final String search;

  @override
  State<CheckoutScreen> createState() => _CheckoutScreenState();
}

class _CheckoutScreenState extends State<CheckoutScreen> {
  // One box: typing searches, Enter on an exact part number adds it.
  final _searchCtrl = TextEditingController();
  final _searchFocus = FocusNode();
  // No shift is open and this build refuses a sale without one.
  bool _blockedByNoShift = false;
  StreamSubscription<bool>? _noShiftSub;
  // A bill was sent and its answer was lost (API build). [_settling] while it
  // is being asked about.
  List<UnclearSale> _unclear = const [];
  StreamSubscription<List<UnclearSale>>? _unclearSub;
  bool _settling = false;
  final _discountCtrl = TextEditingController();

  /// The payment step is open.
  bool _paying = false;

  /// The pay button was pressed before the products were current: payment opens
  /// when they are ([_afterLoad]), unless the bill has changed by then.
  bool _payWaits = false;
  String _cashText = '';
  // Products and bill side by side; set by the layout, read by the shortcuts.
  bool _twoPane = false;

  // The dialog that the held scans wait for ([_releaseScans]).
  Route<Object?>? _awaited;

  String _category = allCategories;
  // Starred products (this device only) and the ⭐ chip; see FavoritesRepository.
  Set<String> _favorites = {};
  bool _onlyFavorites = false;
  // Product picture URLs (API build only; null = placeholders).
  ProductImageUrls? _imageUrls;
  CustomerRow? _selectedCustomer;
  MechanicRow? _selectedMechanic;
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
  bool _parkedBusy = false;
  String? _priceWarning;
  bool _warningIsInfo = false; // a plain notice, not a problem
  bool _lowStockDismissed = false;
  bool _consumingPendingQuote = false;

  // The last products that loaded stay on screen while they are reloaded, so a
  // reload never takes the bill or the payment step away.
  List<ProductRow>? _products;
  ProductSearchIndex? _index;
  Object? _loadError;
  int _productsLoad = 0;

  /// Until the first [_loadProducts] is over, [_products] is only what was on
  /// this device: a part can be missing from it, or be sold out in it alone.
  bool _productsCurrent = false;

  /// The server has given the whole list since this screen opened. Until then a
  /// price is what this device had ([CartLine.unchecked]), also when the load
  /// has failed and is tried again.
  bool _pricesKnown = false;
  StreamSubscription<void>? _caughtUpSub;

  List<String>? _categories;
  List<ParkedSaleRow> _parked = const [];

  late Future<List<CustomerRow>> _customersFuture;
  late Future<List<MechanicRow>> _mechanicsFuture;

  @override
  void initState() {
    super.initState();
    _searchCtrl.text = widget.search;
    _loadProducts();
    _caughtUpSub = context.read<ProductsRepository>().caughtUp.listen(
      (_) => _showTheRest(),
    );
    _customersFuture = context.read<CustomersRepository>().getCustomers()
      ..ignore(); // a failure shows in the picker
    _mechanicsFuture = context.read<MechanicsRepository>().getMechanics()
      ..ignore();
    _loadCategories();
    _refreshParked();
    final draft = _cart.openScreen(_draft);
    // A staged quote replaces the bill, so nothing of the old one stays — but
    // it waits for one that is being saved, or whose save failed.
    if (draft != null &&
        (_submitting ||
            _cart.saveNote != null ||
            context.read<PendingQuoteCubit>().state == null)) {
      _restoreDraft(draft);
    }
    _noShiftSub = context
        .read<SalesRepository>()
        .watchBlockedByNoShift()
        .listen((blocked) => setState(() => _blockedByNoShift = blocked));
    _unclearSub = context.read<SalesRepository>().watchUnclearSales().listen(
      (sales) => setState(() => _unclear = sales),
    );
    _loadFavorites();
    _loadImageUrls();
    _loadAccounts();
    unawaited(_refreshAccounts());
    _refreshSettings();
    _accountsSub = context.read<PaymentAccountsRepository>().changes.listen(
      (_) => _loadAccounts(),
    );
    // A quote staged by QuotesManager (convert/edit) is consumed once on mount.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _onCart(opened: true);
    });
  }

  /// After every change of the cart: what had to wait for a save goes on.
  void _onCart({bool opened = false}) {
    if (_payWaits) setState(() => _payWaits = false); // it was for that bill
    if (_submitting) return;
    _cart.takeDraft(); // this screen holds the details now
    final note = _cart.saveNote;
    _cart.saveNote = null;
    if (note != null && note.sold) {
      _clearSaleState();
      _refreshAfterSale();
      _warn(note.text, info: true);
    } else if (note != null) {
      unawaited(_refreshParked()); // it may be there now
      unawaited(_sayFailure(_showFailed(note.text, note.unclear)));
    } else if (opened) {
      // Of this cart, or left by a page that was refreshed.
      unawaited(_settleUnclear(sale: _cart.unclear));
    }
    if (_cart.state.isEmpty || (opened && note == null)) {
      _maybeConsumePendingQuote();
    }
    _releaseScans();
  }

  Future<void> _loadCategories() async {
    try {
      final repo = context.read<ProductsRepository>();
      // With the first cards, or the chips would push them down later.
      final here = await repo.getCachedCategories();
      if (mounted && _categories == null) setState(() => _categories = here);
      final cats = await repo.getCategories();
      if (!mounted) return;
      setState(() => _categories = cats);
    } catch (_) {
      // No chips: search still finds everything.
    }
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
  /// once this load (a pull, on the API build) is over. The first load shows
  /// what is on the device meanwhile; an empty device waits.
  Future<void> _loadProducts() async {
    final load = ++_productsLoad;
    final repo = context.read<ProductsRepository>();
    try {
      if (_products == null) {
        final here = await repo.getCached();
        if (!mounted) return;
        if (_products == null && (here?.isNotEmpty ?? false)) {
          _showProducts(here!, current: false);
          _releaseScans();
        }
      }
      final list = await repo.getAll();
      if (!mounted || load != _productsLoad) return;
      _showProducts(list, current: true);
    } catch (e) {
      if (!mounted || load != _productsLoad) return;
      setState(() {
        _loadError = e;
        _productsCurrent = true; // as current as it gets
      });
      _afterLoad();
      return;
    }
    if (_imageUrls == null) unawaited(_loadImageUrls());
    _afterLoad();
  }

  void _showProducts(List<ProductRow> list, {required bool current}) {
    final known = context.read<ProductsRepository>().upToDate;
    setState(() {
      _products = list;
      _index = ProductSearchIndex(list);
      _loadError = null;
      _productsCurrent = current;
      _pricesKnown = _pricesKnown || (current && known);
    });
  }

  /// A load that had failed or ended short has been finished by itself, so the
  /// whole list is on the device now.
  Future<void> _showTheRest() async {
    final load = ++_productsLoad;
    final list = await context.read<ProductsRepository>().getCached();
    if (list == null || !mounted || load != _productsLoad) return;
    _showProducts(list, current: true);
    if (_imageUrls == null) unawaited(_loadImageUrls());
    _afterLoad();
  }

  /// What [_afterLoad] did to the bill, for one notice. Null outside it.
  List<({String text, bool info})>? _news;

  /// The products are current, or as current as they get. The bill follows:
  /// the prices, then the scans that waited. Payment that waited opens only for
  /// the bill it was asked for; else the cashier reads the notice and presses
  /// again, for the total that is there now.
  void _afterLoad() {
    final pay = _payWaits;
    final waited = _cart.heldScans.isNotEmpty;
    setState(() => _payWaits = false);
    final news = _news = [
      for (final text in _takeCurrentPrices()) (text: text, info: false),
    ];
    _releaseScans();
    _news = null;
    if (news.isNotEmpty) {
      _warn(
        [for (final n in news) n.text].join('\n'),
        info: news.every((n) => n.info),
      );
    } else if (pay &&
        !waited &&
        _editingPriceId == null &&
        _overlay() == null) {
      unawaited(_openPayment());
    }
  }

  /// Brings the [CartLine.unchecked] lines up to the current products; what
  /// changed, one text for each part. Nothing yet for a bill that is being saved
  /// or put away, or whose fate is unknown.
  List<String> _takeCurrentPrices() {
    final products = _products;
    if (products == null ||
        !_productsCurrent ||
        !_pricesKnown ||
        _submitting ||
        _parkedBusy ||
        _cart.unclear != null ||
        !_cart.state.any((l) => l.unchecked)) {
      return const [];
    }
    double? edited() => _cart.state
        .where((l) => l.productId == _editingPriceId)
        .firstOrNull
        ?.price;
    final before = edited();
    final now = _withCurrentPrices(_cart.state, products);
    _cart.changeLines(now.lines);
    // The open price field still holds the old one, and would put it back.
    if (edited() != before) setState(() => _editingPriceId = null);
    return now.news;
  }

  /// [lines] at the prices of [fresh], where that is still to be done
  /// ([CartLine.unchecked]). A price set by hand stays, and stays unchecked: the
  /// one under it is taken when it is reset. A part that is gone leaves the bill.
  static ({List<CartLine> lines, List<String> news}) _withCurrentPrices(
    List<CartLine> lines,
    List<ProductRow> fresh,
  ) {
    final news = <String>[];
    final now = <CartLine>[];
    for (final l in lines) {
      final p = l.unchecked
          ? fresh.where((x) => x.id == l.productId).firstOrNull
          : null;
      final name = thaiNameFirst(l.nameTH, l.name);
      if (l.unchecked && p == null) {
        news.add('$name: ไม่พบในสต็อกแล้ว');
      } else if (p == null || l.overridden) {
        now.add(l);
      } else {
        if (p.price != l.price) {
          // agent ร่าง — owner approval
          news.add('$name: ราคาเปลี่ยนจาก ${baht(l.price)} เป็น ${baht(p.price)}');
        }
        now.add(
          CartLine(
            productId: l.productId,
            partNo: l.partNo,
            name: l.name,
            nameTH: l.nameTH,
            price: p.price,
            originalPrice: p.price,
            cost: p.cost,
            qty: l.qty,
          ),
        );
      }
    }
    return (lines: now, news: news);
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
  /// reconnect / opening this screen, [_refreshAccounts], or an edit in Settings.
  Future<void> _loadAccounts() async {
    try {
      final list = await context
          .read<PaymentAccountsRepository>()
          .getAccounts();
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

  /// The shop's settings (a receipt prints them), for a till that stays on this
  /// screen all day. Never throws; the cache stays when it fails.
  void _refreshSettings() {
    final settings = context.read<SettingsRepository>();
    if (settings is ApiSettingsRepository) unawaited(settings.pullFromServer());
  }

  /// Asks the server for the current accounts when โอน/QR is shown, so an
  /// online till never shows an account edited or deleted elsewhere. While
  /// Degraded it skips the network and answers from the cache.
  Future<void> _refreshAccounts() async {
    try {
      final list = await context
          .read<PaymentAccountsRepository>()
          .getLatestAccounts();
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

  /// What this screen holds of the bill: it goes with the cart when the counter
  /// looks at another screen, which takes this one down.
  CheckoutDraft _draft() => CheckoutDraft(
    customer: _selectedCustomer,
    mechanic: _selectedMechanic,
    discountAmount: _discountAmount,
    discountIsPct: _discountIsPct,
    discountPct: _discountPct,
    discountText: _discountCtrl.text,
    payMethod: _payMethod,
    payAccountId: _payAccountId,
    cashText: _cashText,
  );

  void _restoreDraft(CheckoutDraft d) {
    _selectedCustomer = d.customer;
    _selectedMechanic = d.mechanic;
    _discountAmount = d.discountAmount;
    _discountIsPct = d.discountIsPct;
    _discountPct = d.discountPct;
    _discountCtrl.text = d.discountText;
    _payMethod = d.payMethod;
    _payAccountId = d.payAccountId;
    _cashText = d.cashText;
    _paying = _submitting; // back where it was left, locked
    unawaited(_refreshRestoredPeople());
  }

  /// A picker's list: who is on this device, then again once [pull] is over.
  static Stream<List<T>> _hereFirst<T>(
    Future<List<T>?> Function() here,
    Future<List<T>> pull,
  ) async* {
    final rows = await here();
    if (rows != null) yield rows;
    final pulled = await pull;
    // Not [pulled] itself: that is the list as it was when the pull ended, and a
    // reconnect may have brought someone since.
    yield await here() ?? pulled;
  }

  /// The kept rows are as old as the trip, or were picked before the server had
  /// answered: take the current ones (credit balance, points), or none if
  /// deleted meanwhile. Whoever is on the bill when that is known, not before.
  Future<void> _refreshRestoredPeople() async {
    final customersHere = context.read<CustomersRepository>().getCached;
    final mechanicsHere = context.read<MechanicsRepository>().getCached;
    try {
      final customersPulled = await _customersFuture;
      final mechanicsPulled = await _mechanicsFuture;
      // Both pulls are over: what the device holds now (see [_hereFirst]).
      final customers = await customersHere() ?? customersPulled;
      final mechanics = await mechanicsHere() ?? mechanicsPulled;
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

  Future<void> _refreshParked() async {
    try {
      final parked = await context.read<ParkedRepository>().getParked();
      if (mounted) setState(() => _parked = parked);
    } catch (_) {
      // Unreadable: the list stays as it was.
    }
  }

  /// Reset the 3 loads a completed sale can change: stock (products), and
  /// the mechanic/customer stats a sale updates (credit balance, points).
  void _refreshAfterSale() {
    _loadProducts();
    _refreshSettings();
    setState(() {
      _mechanicsFuture = context.read<MechanicsRepository>().getMechanics()
        ..ignore();
      _customersFuture = context.read<CustomersRepository>().getCustomers()
        ..ignore(); // a failure shows in the picker
    });
  }

  @override
  void dispose() {
    _cart.closeScreen(_draft);
    _searchCtrl.dispose();
    _searchFocus.dispose();
    _discountCtrl.dispose();
    _accountsSub?.cancel();
    _caughtUpSub?.cancel();
    _noShiftSub?.cancel();
    _unclearSub?.cancel();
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
    _discountCtrl.text = _moneyText(round2(_discount));
  }

  static String _moneyText(double d) => d == 0
      ? ''
      : (d == d.truncateToDouble() ? d.toInt().toString() : d.toString());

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

  late final CartCubit _cart = context.read<CartCubit>();

  /// This bill is being saved, by this screen or by one that was left.
  bool get _submitting => _cart.saving;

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
  // provider. The provider is cleared in the same step that loads the cart, and
  // a flag guards the time between, so a rebuild or the build-time listener can
  // never double-load.
  Future<void> _maybeConsumePendingQuote() async {
    if (_consumingPendingQuote || _submitting) return;
    final pendingQuoteCubit = context.read<PendingQuoteCubit>();
    final pending = pendingQuoteCubit.state;
    if (pending == null) return;
    _consumingPendingQuote = true;
    final held = List.of(_cart.heldScans); // for the bill it takes the place of
    // "→ ขาย" sells against the quote (#27); "✎ แก้ไข" has already deleted it.
    final sellingQuoteId = pendingQuoteCubit.forSale ? pending.quote.id : null;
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

      // Left meanwhile, or a bill is being saved: the quote stays staged, for
      // the next time this screen opens or the save ends.
      if (!mounted || _submitting) return;
      pendingQuoteCubit.clear();
      _cart.setLines(res.safe, quoteId: sellingQuoteId);
      _setDiscountAmount(pending.quote.discount ?? 0);
      setState(() {
        _paying = false;
        if (cust != null) _selectedCustomer = cust;
      });
      if (res.issues.isNotEmpty) {
        _setWarning(
          'สต็อกเปลี่ยนแปลงตั้งแต่ออกใบเสนอ:\n${res.issues.join('\n')}',
        );
      }
      _tellNotAdded(_cart, held);
    } finally {
      _consumingPendingQuote = false;
      _releaseScans();
    }
  }

  // ── Cart state helpers ──
  void _clearSaleState() {
    _cart.clear();
    _clearWarn(); // it was about that bill
    _setDiscountAmount(0);
    setState(() {
      _paying = false;
      _cashText = '';
      _selectedCustomer = null;
      _selectedMechanic = null;
      _payMethod = 'เงินสด';
      _payAccountId = null;
      _editingPriceId = null;
    });
  }

  // Clear-all (owner request): always confirmed, cancel is the default focus.
  // Resets exactly what a finished sale / park resets (_clearSaleState).
  // Touches no repository: a bill whose result is unknown is kept by
  // SalesRepository.unclearSale, not by the cart.
  Future<void> _confirmClearCart() async {
    final n = _cart.state.length;
    // Not while a sale/park is in flight: a failed sale must keep its cart.
    if (n == 0 || _submitting || _parkedBusy || _consumingPendingQuote) return;
    final held = List.of(_cart.heldScans); // of this bill, so they go with it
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
    _takeNotAdded(_cart, held);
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
      'cash': _cashText,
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
            if (it.unchecked) 'unchecked': true,
          },
      ],
    },
  );

  void _parkedDone() {
    if (!mounted) return;
    setState(() => _parkedBusy = false);
    _checkPrices();
    _releaseScans();
  }

  Future<void> _handlePark() async {
    if (_parkedBusy) return;
    final cartCubit = _cart;
    final cart = cartCubit.state;
    if (cart.isEmpty) return;
    // Still waiting for the products. Said now, while the customer is here; a
    // scan made from here on is for the next bill.
    final held = List.of(cartCubit.heldScans);
    setState(() => _parkedBusy = true);
    try {
      await context.read<ParkedRepository>().parkSale(_buildParkPayload(cart));
      if (!mounted) {
        // Left meanwhile: it is in the list now, so not in the cart too.
        if (identical(cartCubit.state, cart)) {
          cartCubit.clear();
          _tellNotAdded(cartCubit, held);
        }
        return;
      }
      unawaited(_refreshParked());
      _clearSaleState();
      _warn('พักบิลแล้ว — กด "บิลที่พัก" เพื่อเรียกคืน', info: true);
      _tellNotAdded(cartCubit, held);
    } catch (e) {
      if (!mounted) return;
      unawaited(_alert('พักบิลไม่สำเร็จ: ${_msg(e)}'));
    } finally {
      _parkedDone();
    }
  }

  Future<void> _handleResume(ParkedSaleRow pk) async {
    if (_parkedBusy) return;
    final held = List.of(_cart.heldScans); // for the bill that is put away
    setState(() => _parkedBusy = true);
    try {
      final parkedRepo = context.read<ParkedRepository>();
      final productsRepo = context.read<ProductsRepository>();
      final customersRepo = context.read<CustomersRepository>();
      final mechanicsRepo = context.read<MechanicsRepository>();

      final cartCubit = _cart;

      // First everything that is only read. It can take long (a pull, on the
      // API build), and until takeParked nothing has changed: whoever leaves
      // meanwhile finds both bills where they were.
      final fresh = await productsRepo.getAll();
      final lines = _decodeParkedLines(pk, fresh: fresh);
      final now = productsRepo.upToDate
          ? _withCurrentPrices(lines, fresh)
          : (lines: lines, news: const <String>[]);
      final res = _validateItems(now.lines, fresh);
      final issues = [...now.news, ...res.issues];
      final blob = _decodeBlob(pk);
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
        cust = all.where((c) => c.id == custId).firstOrNull;
        if (cust == null) issues.add('ลูกค้าที่บันทึกไว้ถูกลบไปแล้ว');
      }
      if (mechId != null) {
        final all = await mechanicsRepo.getMechanics();
        mech = all.where((m) => m.id == mechId).firstOrNull;
        if (mech == null) issues.add('ช่างที่บันทึกไว้ถูกลบไปแล้ว');
      }
      if (!mounted) return;

      // Swap: the current cart takes the place of the recalled one in the
      // list, so nothing is lost — and the cashier is told, so an in-progress
      // cart doesn't just vanish silently.
      final cart = cartCubit.state;
      final swapped = await parkedRepo.takeParked(
        pk.id,
        current: cart.isEmpty ? null : _buildParkPayload(cart),
        go: () => mounted,
      );
      if (!swapped) return;
      cartCubit.setLines(res.safe, quoteId: blob['quoteId'] as String?);
      if (!mounted) {
        // Left while that was being written: the details go with the lines.
        cartCubit.keepDraft(
          CheckoutDraft(
            customer: cust,
            mechanic: mech,
            discountAmount: discount,
            discountIsPct: false,
            discountPct: 0,
            discountText: _moneyText(discount),
            payMethod: payMethod,
            payAccountId: payAccountId,
            cashText: cash,
          ),
        );
        _tellNotAdded(cartCubit, held);
        return;
      }

      unawaited(_refreshParked());
      _setDiscountAmount(discount);
      if (payMethod == 'โอน/QR') unawaited(_refreshAccounts());
      setState(() {
        _selectedCustomer = cust;
        _selectedMechanic = mech;
        _cashText = cash;
        _payMethod = payMethod;
        _payAccountId = payAccountId;
        _pinPayAccount();
      });
      if (issues.isNotEmpty) {
        _warn('ข้อมูลเปลี่ยนระหว่างพักบิล:\n${issues.join('\n')}');
      } else if (cart.isNotEmpty) {
        _warn('พักบิลปัจจุบันถูกพักอัตโนมัติก่อนเรียกคืนบิลนี้', info: true);
      } else {
        _setWarning(null);
      }
      _tellNotAdded(cartCubit, held);
    } catch (e) {
      if (!mounted) return;
      unawaited(_refreshParked());
      unawaited(_alert('เรียกคืนบิลไม่สำเร็จ: ${_msg(e)}'));
    } finally {
      _parkedDone();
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
      unawaited(_refreshParked());
    } catch (e) {
      if (!mounted) return;
      unawaited(_alert('ลบบิลที่พักไม่สำเร็จ: ${_msg(e)}'));
    } finally {
      _parkedDone();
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
            unchecked: l['unchecked'] == true,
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
    if (!_productsCurrent) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          // agent ร่าง — owner approval
          content: Text('กำลังตรวจราคากับระบบ รอสักครู่แล้วลองอีกครั้ง'),
        ),
      );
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
      if (mounted) unawaited(_alert(_msg(e)));
      return;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('บันทึกใบเสนอราคาแล้ว')));
  }

  Future<void> _handleCheckout() async {
    final salesRepo = context.read<SalesRepository>();
    final settingsRepo = context.read<SettingsRepository>();
    final parkedRepo = context.read<ParkedRepository>();
    final cartCubit = _cart;
    if (_submitting || cartCubit.state.isEmpty) return;
    final subtotal = _subtotal;
    final total = _total;
    final discount = _discount;
    // Rounded to satang: 300 is enough for a total of 100.1 + 199.9.
    final change = cashChange(total, _cashText);
    // The pay button is disabled then, and says how much is missing.
    if (_payMethod == 'เงินสด' && change < 0) return;

    final cash = round2(total + change);
    final customer = _selectedCustomer;
    final payMethod = _payMethod;
    final quoteId = cartCubit.quoteId;
    final mechanicDelta = round2(cartCubit.mechanicDelta);
    // Before anything is awaited: it reads the context, and this screen may be
    // left while a question is open.
    final parkPayload = ParkedRepository.payloadOf(
      _buildParkPayload(cartCubit.state),
    );

    // From here until it is saved the bill cannot change: scans are held
    // ([_onScan]). Before the questions, so that a second press in the same
    // frame cannot ask again and save the bill twice.
    final cart = cartCubit.startSaving(_draft());
    SaleRow? sale;
    SaleInput? sent;
    late final SettingsRowData settings;
    try {
      if (!await _maySell()) return;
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
          unawaited(_alert('ต้องเลือกช่างก่อนใช้เครดิต'));
          return;
        }
        final newBal = m.creditBalance + total;
        if (newBal > m.creditLimit) {
          if (!await _confirmOverLimit(newBal, m.creditLimit)) return;
          overrideCreditLimit = true;
        }
      }

      SaleInput buildInput(bool override) => sent = SaleInput(
        id: newUuid(),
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
        quoteId: quoteId,
        paymentAccountId: _saleAccountId,
        cart: parkPayload,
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
          if (!mounted) rethrow; // nobody here to ask
          if (!await _confirmOverLimit(serverNewBal, serverLimit)) return null;
          return await salesRepo.saveSale(buildInput(true));
        }
      }

      // Before the sale: after it, nothing may stand in the way of the bill
      // being cleared.
      settings = await settingsRepo.getSettings();
      sale = await submit();
    } catch (e) {
      var text = _msg(e);
      final roleDialog = mounted && isDeviceRoleRefusal(e);
      final unclear = sent != null && salesRepo.wasLeftUnclear(sent!.id!)
          ? UnclearSale(sent!.id!, sent!)
          : null;
      // Not when signed out meanwhile: that cart is another person's.
      if (cartCubit.isSaving(cart)) cartCubit.unclear = unclear;
      // Not for an unclear bill: whether they go on this one is still open.
      if (!roleDialog &&
          unclear == null &&
          cartCubit.isSaving(cart) &&
          cartCubit.heldScans.isNotEmpty) {
        text += '\n\n${_takeNotAdded(cartCubit, cartCubit.heldScans)}';
      }
      if (!mounted) {
        // agent ร่าง — owner approval (บิล ฿…)
        text = 'ขายไม่สำเร็จ (บิล ${baht(total)}): $text';
        // Signed out meanwhile: the cart is gone from the till, not the customer.
        if (unclear == null && sent != null && !cartCubit.isSaving(cart)) {
          text = await _giveBack(
            UnclearSale(sent!.id!, sent),
            text,
            cartCubit,
            parkedRepo,
          );
        }
        cartCubit.tell((text: text, sold: false, unclear: unclear));
        return;
      }
      unawaited(_loadProducts());
      unawaited(
        _sayFailure(
          roleDialog
              // The server's word for the same thing (#476): not a dead end.
              ? showNotPosDeviceDialog(context)
              : _showFailed('ขายไม่สำเร็จ: $text', unclear),
        ),
      );
    } finally {
      if (cartCubit.endSaving(cart, sold: sale != null) &&
          sale != null &&
          !mounted) {
        cartCubit.saveNote = (
          text: 'ขายสำเร็จ ${baht(total)}', // agent ร่าง — owner approval
          sold: true,
          unclear: null,
        );
      }
    }
    if (sale == null || !mounted) return;

    _clearSaleState();
    _refreshAfterSale();
    await _showReceipt(
      sale,
      [
        for (final it in cart)
          ReceiptLine(
            name: it.name,
            nameTH: it.nameTH,
            partNo: it.partNo,
            qty: it.qty,
            price: it.price,
          ),
      ],
      settings,
      customer: customer,
      cashReceived: payMethod == 'เงินสด'
          ? cash
          : (payMethod == 'เครดิตช่าง' ? 0 : total),
      change: payMethod == 'เงินสด' ? change : 0,
    );
  }

  Future<void> _showReceipt(
    SaleRow sale,
    List<ReceiptLine> lines,
    SettingsRowData settings, {
    CustomerRow? customer,
    required double cashReceived,
    required double change,
  }) async {
    // Read again for the points after the sale.
    var after = customer;
    if (sale.customerId != null) {
      try {
        final all = await context.read<CustomersRepository>().getCustomers();
        after =
            all.where((x) => x.id == sale.customerId).firstOrNull ?? customer;
      } catch (_) {
        // The bill is sold: the receipt goes out with the points as loaded.
      }
      if (!mounted) return;
    }
    await showReceiptDialog(
      context,
      ReceiptData(
        sale: sale,
        items: lines,
        settings: settings,
        customerName: after?.nameTH ?? sale.customerName,
        customerPoints: after?.points,
        cashReceived: cashReceived,
        change: change,
      ),
    );
    if (mounted) _focusScanField(); // ready for the next customer
  }

  // ─────────────────────────────────────────────────────────────────────────
  // A bill whose result is unknown
  // ─────────────────────────────────────────────────────────────────────────

  /// Says [text], why a bill was not sold — or, when it is [unclear] whether it
  /// was, finds out.
  Future<void> _showFailed(String text, UnclearSale? unclear) async {
    if (unclear != null) {
      await _settleUnclear(sale: unclear);
    } else if (mounted) {
      await _alert(text);
    }
  }

  /// Finds out about [sale], or else about the stored bill, when there is one,
  /// that stands in the way of [selling] (null: about any). True when
  /// there was one, whatever became of it: the caller stops, and the cashier
  /// starts again.
  Future<bool> _settleUnclear({
    UnclearSale? sale,
    Set<String>? selling,
  }) async {
    if (_settling) return true;
    _settling = true;
    final sales = context.read<SalesRepository>();
    final parkedRepo = context.read<ParkedRepository>();
    final cartCubit = _cart;
    try {
      final open = sale ?? await sales.unclearSale(selling: selling);
      if (!mounted) return true;
      if (open == null) return false;

      // The session can end under the dialog and take this screen away. What is
      // found out then is acted on here, not further down.
      Future<UnclearSaleResult> ask(
        Future<UnclearSaleResult> Function() how,
      ) async {
        final result = await how();
        if (mounted) return result;
        final bill = result.recorded;
        if (bill == null) {
          cartCubit.saveNote = (
            text: await _giveBack(open, result.why, cartCubit, parkedRepo),
            sold: false,
            unclear: null,
          );
        } else if (cartCubit.sentAs == open.id) {
          cartCubit.clear();
          cartCubit.saveNote = (
            text: 'ขายสำเร็จ ${baht(bill.sale.total)}', // agent ร่าง — owner approval
            sold: true,
            unclear: null,
          );
        }
        return result;
      }

      Future<UnclearSaleResult> check() =>
          ask(() => sales.checkUnclearSale(open.id));
      Future<UnclearSaleResult> resend() =>
          ask(() => sales.resendUnclearSale(open.id));
      final result = await showDialog<UnclearSaleResult>(
        context: context,
        barrierDismissible: false,
        builder: (_) => UnclearSaleDialog(
          sale: open,
          check: check,
          resend: resend,
        ),
      );
      if (!mounted) return true;
      final bill = result?.recorded;
      if (bill != null) {
        await _unclearRecorded(open, bill);
      } else if (result != null) {
        final text = await _giveBack(open, result.why, cartCubit, parkedRepo);
        if (!mounted) return true;
        unawaited(_refreshParked());
        await _alert(text);
      } else if (open.input?.cart != null && cartCubit.sentAs == open.id) {
        // Put off: kept with the open question, not in the cart, where it could
        // be changed, parked or sold beside it. Or another tab has ended it, and
        // parked it there if it was not recorded.
        _clearSaleState();
        unawaited(_refreshParked());
        _focusScanField(); // ready for the next customer
      }
      return true;
    } catch (e) {
      if (mounted) await _alert(_msg(e));
      return true;
    } finally {
      _settling = false;
      if (mounted) {
        setState(() {}); // the banner
        _releaseScans();
      }
    }
  }

  Future<void> _unclearRecorded(UnclearSale open, SaleWithItems bill) async {
    final settingsRepo = context.read<SettingsRepository>();
    final sale = bill.sale;
    // agent ร่าง — owner approval (both notices)
    final done = 'บิล ${sale.receiptNo} ${baht(sale.total)} บันทึกแล้ว';
    if (_cart.sentAs == open.id) {
      _clearSaleState();
      _warn(done, info: true);
    } else if (_cart.state.isEmpty) {
      _warn(done, info: true);
    } else {
      _warn('$done\nถ้าของในตะกร้านี้เป็นชุดเดียวกัน อย่าขายซ้ำ');
    }
    _refreshAfterSale();
    final settings = await settingsRepo.getSettings();
    if (!mounted) return;
    final cashText = open.input?.cart?['cash'];
    final change = sale.paymentMethod == 'เงินสด' && cashText is String
        ? math.max(0.0, cashChange(sale.total, cashText))
        : 0.0;
    await _showReceipt(
      sale,
      [
        for (final it in bill.items)
          ReceiptLine(
            name: it.name,
            nameTH: it.nameTH,
            partNo: it.partNo,
            qty: it.qty,
            price: it.price,
          ),
      ],
      settings,
      cashReceived: sale.paymentMethod == 'เครดิตช่าง'
          ? 0
          : round2(sale.total + change),
      change: change,
    );
  }

  /// The bill [open] was not recorded: it stays in the cart when it is the one
  /// there, else it becomes a parked bill, to sell or delete. Says so.
  Future<String> _giveBack(
    UnclearSale open,
    String? why,
    CartCubit cartCubit,
    ParkedRepository parkedRepo,
  ) async {
    final sold = open.input;
    final cart = sold?.cart;
    // agent ร่าง — owner approval (every string here)
    why ??= 'ตรวจสอบแล้ว ระบบไม่ได้บันทึกบิลนี้';
    if (sold == null) return why;
    final total = baht(sold.total);
    if (cartCubit.sentAs == open.id) {
      cartCubit.unclear = null;
      return '$why\n\nบิล $total ยังอยู่ในตะกร้า ขายใหม่ได้';
    }
    if (cart == null) return '$why\n\nบิล $total';
    final twice = cartCubit.state.any(
      (l) => sold.items.any((i) => i.productId == l.productId),
    );
    try {
      await parkedRepo.parkPayload(cart);
      return '$why\n\nเก็บบิล $total ไว้ใน "บิลที่พัก" แล้ว'
          '${twice ? '\n\nถ้าของในตะกร้านี้เป็นชุดเดียวกัน อย่าขายซ้ำ' : ''}';
    } catch (e) {
      return '$why\n\nเก็บบิล $total ไว้ใน "บิลที่พัก" ไม่ได้: ${_msg(e)}';
    }
  }

  /// Shown while a bill's result is unknown and nobody is asking about it.
  Widget _unclearBanner() {
    final sales = _unclear;
    if (sales.isEmpty || _submitting || _settling) {
      return const SizedBox.shrink();
    }
    final more = sales.length == 1 ? '' : ' (และอีก ${sales.length - 1} บิล)';
    return _noticeBanner(
      key: const Key('unclear-sale-banner'),
      icon: Icons.help_outline,
      // agent ร่าง — owner approval (text, button)
      text:
          'ยังไม่รู้ว่าบิล${unclearBillName(sales.first)}$more บันทึกแล้วหรือยัง',
      button: 'ตรวจสอบบิล',
      onPressed: () async {
        for (final sale in sales) {
          if (mounted) await _settleUnclear(sale: sale);
        }
      },
    );
  }

  /// 'ยืนยันขายเครดิต?' — the one dialog that authorises a bill over a
  /// mechanic's credit limit. Asked either from this screen's cached row before
  /// sending, or from the server's own numbers after it answers 409.
  Future<bool> _confirmOverLimit(
    double newBal,
    double creditLimit,
  ) => _askBeforePaying(
    (ctx) => AlertDialog(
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
  /// 'แก้ไข' has the focus, so a scanner's Enter cannot confirm.
  Future<bool> _confirmCash(double cash, double total) => _askBeforePaying(
    (ctx) => AlertDialog(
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
  );

  Future<void> _alert(String msg) {
    return showDialog<void>(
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
  // Payment step
  // ─────────────────────────────────────────────────────────────────────────

  /// The pay button (and F9): the second step. Nothing is saved yet.
  Future<void> _openPayment() async {
    if (_submitting || _parkedBusy || _cart.state.isEmpty) return;
    if (_consumingPendingQuote) return; // about to replace this bill
    if (!_productsCurrent) {
      setState(() => _payWaits = true);
      return;
    }
    if (_checkPrices()) return;
    if (!await _maySell() || !mounted) return;
    if (_submitting || _parkedBusy || _consumingPendingQuote) return;
    if (_warningIsInfo) _clearWarn();
    setState(() => _paying = true);
  }

  /// [_takeCurrentPrices], for what [_afterLoad] could not do; says it. True
  /// when the bill is not the one that was on the screen.
  bool _checkPrices() {
    final news = _takeCurrentPrices();
    if (news.isNotEmpty) _warn(news.join('\n'));
    return news.isNotEmpty;
  }

  /// Back to the bill: method, cash, account, search and scroll all stay.
  void _closePayment() {
    if (_warningIsInfo) _clearWarn();
    setState(() => _paying = false);
    _focusScanField();
  }

  /// What must stop a sale before any money is taken, said in a dialog.
  Future<bool> _maySell() async {
    // Before the questions: the credit one reads a balance that the unclear
    // bill may already have raised.
    final selling = {for (final l in _cart.state) l.productId};
    final unclear = _cart.unclear;
    if ((unclear != null || _unclear.isNotEmpty) &&
        await _settleUnclear(sale: unclear, selling: selling)) {
      return false;
    }
    if (!mounted) return false;
    // #476: a session that is not a `pos` device can neither sell nor open
    // the shift the local pre-check would ask for — say the real reason first.
    if (isNotPosSession(context)) {
      await showNotPosDeviceDialog(context);
      return false;
    }
    if (_discount > _subtotal) {
      unawaited(
        _alert('ส่วนลด ${baht(_discount)} เกินยอดรวม ${baht(_subtotal)}'),
      );
      return false;
    }
    return true;
  }

  void _setPayMethod(PaymentMethod m) {
    setState(() {
      _payMethod = m.label;
      _pinPayAccount();
    });
    if (m == PaymentMethod.qr) unawaited(_refreshAccounts());
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Scanning
  // ─────────────────────────────────────────────────────────────────────────

  /// Every scan ends here: a USB scanner's ([ScanCatcher]) and
  /// the camera's. It is never dropped: what cannot be added now is kept until
  /// the dialog over the screen closes, the sale is saved, another bill has
  /// taken the place of this one or the products are loaded. A bill must not change under a question or a save; a question
  /// asked before the save ends with "no", so that the item gets on this bill.
  void _onScan(String code) {
    _cart.heldScans.add(code);
    final question = _payQuestion;
    if (question != null && question.mounted) {
      _payQuestion = null; // a second pop would take the screen below
      Navigator.pop(question, false);
    }
    _releaseScans();
  }

  bool _sayingFailure = false;

  /// After a sale that failed. What is scanned until [message] is closed is not
  /// added: whether the server has this bill can be unknown, and only the same
  /// bill can be sent again without selling it twice.
  Future<void> _sayFailure(Future<void> message) async {
    _sayingFailure = true;
    await message;
    while (mounted && _cart.heldScans.isNotEmpty) {
      await _alert(_takeNotAdded(_cart, _cart.heldScans)!);
    }
    _sayingFailure = false;
  }

  /// Drops [codes], as far as they are still held; what to say about them.
  String? _takeNotAdded(CartCubit cart, List<String> codes) {
    final left = [
      for (final code in List.of(codes))
        if (cart.heldScans.remove(code))
          _products == null ? code : _productOf(code)?.partNo ?? code,
    ];
    if (left.isEmpty) return null;
    // agent ร่าง — owner approval
    return 'สแกนแล้ว แต่ยังไม่ได้เพิ่ม: ${left.join(', ')}';
  }

  /// [codes] waited for the products, and their bill has left the screen: they
  /// must not land on the next one. Said here, or on the way back.
  void _tellNotAdded(CartCubit cart, List<String> codes) {
    final text = _takeNotAdded(cart, codes);
    if (text == null) return;
    mounted
        ? unawaited(_alert(text))
        : cart.tell((text: text, sold: false, unclear: null));
  }

  /// The open question of [_askBeforePaying].
  BuildContext? _payQuestion;

  Future<bool> _askBeforePaying(WidgetBuilder dialog) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        _payQuestion = ctx;
        return dialog(ctx);
      },
    );
    _payQuestion = null;
    return ok ?? false;
  }

  /// A dialog, menu or sheet over this screen, or null.
  Route<Object?>? _overlay() {
    for (final root in [false, true]) {
      final top = topRoute(Navigator.of(context, rootNavigator: root));
      if (top is PopupRoute) return top;
    }
    return null;
  }

  void _releaseScans() {
    if (!mounted ||
        _cart.heldScans.isEmpty ||
        _submitting ||
        _parkedBusy ||
        _consumingPendingQuote ||
        _sayingFailure ||
        _settling ||
        _products == null) {
      return;
    }
    final overlay = _overlay();
    if (overlay != null) {
      if (overlay != _awaited) {
        _awaited = overlay;
        overlay.popped.whenComplete(() {
          _awaited = null;
          _releaseScans();
        });
      }
      return;
    }
    // Before the server has answered, only what can be added; the rest waits,
    // it may be a part (or stock) that this device does not have yet.
    final next = _productsCurrent
        ? 0
        : _cart.heldScans.indexWhere((code) {
            final p = _productOf(code);
            final inCart = _cart.state
                .where((l) => l.productId == p?.id)
                .firstOrNull;
            return p != null && p.stock > (inCart?.qty ?? 0);
          });
    if (next < 0) return;
    _addByCode(_cart.heldScans.removeAt(next));
    _releaseScans(); // the next one waits if this one opened a dialog
  }

  ProductRow? _productOf(String code) =>
      _products!
          .where((p) => p.partNo.toLowerCase() == code.toLowerCase())
          .firstOrNull ??
      _products!.where((p) => p.id == code).firstOrNull; // a card tap

  /// An exact part number goes straight onto the bill; anything else is said.
  void _addByCode(String code) {
    final p = _productOf(code);
    if (p == null) {
      _alert(
        context.read<ProductsRepository>().upToDate
            ? 'ไม่พบรหัส: $code'
            : 'ไม่พบรหัส: $code\n$mayBeOnServer',
      );
      return;
    }
    _addProduct(p);
  }

  void _addProduct(ProductRow p) {
    final err = _cart.add(p, unchecked: !_pricesKnown);
    final news = _news;
    // The amount being paid has just changed under the cashier, or a scan that
    // waited has landed.
    if (err == null && !_paying && news == null) return;
    final text =
        err ??
        // agent ร่าง — owner approval
        'เพิ่ม ${thaiNameFirst(p.nameTH, p.name)} แล้ว · ยอดใหม่ ${baht(_total)}';
    news != null
        ? news.add((text: text, info: err == null))
        : _warn(text, info: err == null);
  }

  /// Enter in the search box: an exact part number is added like a scan, any
  /// other text stays as a search when it finds something.
  void _submitSearch() {
    final text = _searchCtrl.text.trim();
    final exact = _products!.any(
      (p) => p.partNo.toLowerCase() == text.toLowerCase(),
    );
    if (text.isEmpty || exact || _index!.search(text).isEmpty) {
      // Keep the box ready for the next code — before a not-found dialog,
      // which hands the focus back on close.
      _twoPane ? _searchFocus.requestFocus() : _searchFocus.unfocus();
      _searchCtrl.clear();
      if (text.isNotEmpty) _onScan(text);
    } else if (isTouchPlatform) {
      _searchFocus.unfocus(); // the on-screen keyboard covers the results
    }
  }

  /// Back to the search box, where that opens no on-screen keyboard. A scan
  /// does not need it ([ScanCatcher]); typing does.
  void _focusScanField() {
    if (!_twoPane || isTouchPlatform) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_paying) _searchFocus.requestFocus();
    });
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Build
  // ─────────────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final cart = context.watch<CartCubit>().state;
    final paying = _paying && cart.isNotEmpty;

    // Catch a quote staged while this screen is already alive; the initState
    // post-frame handles the normal fresh-build navigation case.
    return BlocListener<PendingQuoteCubit, QuoteWithItems?>(
      listener: (context, state) {
        if (state != null) _maybeConsumePendingQuote();
      },
      child: BlocListener<CartCubit, List<CartLine>>(
        listener: (_, _) => _onCart(),
        child: ScanCatcher(
          onScan: _onScan,
          // Android's back button leaves the payment step, not the app.
          child: PopScope(
            canPop: !paying,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop && !_submitting) _closePayment();
            },
            // Desktop keys: F2 = back to the scan field, F9 = the pay button
            // (the same handler and guards as a tap; in the payment step it is
            // the confirm button). Two-pane only, where the bill and its total
            // are on screen when the key is pressed.
            child: CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.f2): () {
                  if (_twoPane && !_paying) _searchFocus.requestFocus();
                },
                // A held key must not run through both steps. Not while a line
                // price is being edited: a click on the pay button commits that
                // edit first (onTapOutside), a key press would not — the bill
                // would go out at the old price.
                const SingleActivator(
                  LogicalKeyboardKey.f9,
                  includeRepeats: false,
                ): () {
                  if (_twoPane && !_paying && _editingPriceId == null) {
                    _openPayment();
                  }
                },
              },
              // Keeps the keys coming through here with no field focused, as
              // on a touch screen.
              child: FocusScope(
                autofocus: true,
                child: _scaffold(cart, paying),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _scaffold(List<CartLine> cart, bool paying) {
    final products = _products;
    return Scaffold(
      body: products == null
          ? Center(
              child: _loadError == null
                  ? const CircularProgressIndicator()
                  : Text('โหลดสินค้าไม่สำเร็จ: $_loadError'),
            )
          : Stack(
              children: [
                Column(
                  children: [
                    const NotPosDeviceBanner(),
                    _noShiftBanner(),
                    _unclearBanner(),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, box) {
                          _twoPane =
                              box.maxWidth >= AppBreakpoints.checkoutTwoPane;
                          return _twoPane
                              ? _sideBySide(
                                  box.maxWidth,
                                  products,
                                  cart,
                                  paying,
                                )
                              : _payOver(paying, _tabs(products, cart));
                        },
                      ),
                    ),
                  ],
                ),
                // Over the rest, so that nothing moves when it goes. It is all
                // that is seen of a scan that waits for the server.
                if (!_productsCurrent)
                  const Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: LinearProgressIndicator(minHeight: 3),
                  ),
              ],
            ),
    );
  }

  Widget _sideBySide(
    double width,
    List<ProductRow> products,
    List<CartLine> cart,
    bool paying,
  ) => Row(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Expanded(child: _payOver(paying, _productPane(products, cart))),
      SizedBox(
        width: (width * 0.38).clamp(340.0, 412.0),
        child: _billPane(products, cart, paying),
      ),
    ],
  );

  /// [below], covered by the payment step while [paying]. It stays mounted, so
  /// going back finds the search, the scroll and the tab as they were.
  Widget _payOver(bool paying, Widget below) => Stack(
    fit: StackFit.expand,
    children: [
      Offstage(
        offstage: paying,
        child: ExcludeFocus(excluding: paying, child: below),
      ),
      if (paying) _paymentStep(),
    ],
  );

  Widget _paymentStep() {
    final total = _total;
    return Column(
      children: [
        if (_priceWarning != null) _shortNotice(),
        Expanded(
          child: PaymentStep(
            total: total,
            method: PaymentMethod.fromLabel(_payMethod),
            onMethodChanged: _setPayMethod,
            cashText: _cashText,
            onCashChanged: (t) => setState(() => _cashText = t),
            mechanic: _selectedMechanic,
            accounts: _accounts,
            selectedAccount: _qrAccount,
            onAccountSelected: (a) => setState(() => _payAccountId = a.id),
            submitting: _submitting,
            onBack: _closePayment,
            // Not for a total that a scan has just changed: the button was
            // still showing the one before it.
            onConfirm: () async {
              if (total == _total) await _handleCheckout();
            },
          ),
        ),
      ],
    );
  }

  /// Phone width: products and bill are two tabs.
  Widget _tabs(List<ProductRow> products, List<CartLine> cart) =>
      DefaultTabController(
        length: 2,
        child: Column(
          children: [
            // Square blocks on the page, as every switcher.
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
              child: TabBar(
                indicator: BoxDecoration(
                  color: Theme.of(context).colorScheme.primary,
                  borderRadius: BorderRadius.circular(8),
                ),
                indicatorSize: TabBarIndicatorSize.tab,
                dividerColor: Colors.transparent,
                labelColor: Theme.of(context).colorScheme.onPrimary,
                labelStyle: AppType.name,
                splashBorderRadius: BorderRadius.circular(8),
                tabs: [
                  const Tab(text: 'สินค้า'),
                  Tab(child: _cartTabLabel(cart)),
                ],
              ),
            ),
            Expanded(
              child: TabBarView(
                children: [
                  // The bill is the other tab here: a bar under the cards
                  // keeps its count and total in sight, one tap away. Not on a
                  // very short screen (e.g. 3x zoom): the cards need the room
                  // more, and the tab's badge still shows the count.
                  LayoutBuilder(
                    builder: (tabCtx, box) => Column(
                      children: [
                        Expanded(child: _productPane(products, cart)),
                        if (cart.isNotEmpty && box.maxHeight >= 360)
                          _phoneCartBar(tabCtx, cart),
                      ],
                    ),
                  ),
                  _billPane(products, cart, false),
                ],
              ),
            ),
          ],
        ),
      );

  Widget _productPane(List<ProductRow> products, List<CartLine> cart) =>
      CheckoutProductPane(
        products: products,
        loading: !_productsCurrent,
        onRetry: context.read<ProductsRepository>().upToDate
            ? null
            : () {
                setState(() => _productsCurrent = false);
                _loadProducts();
              },
        index: _index!,
        search: _searchCtrl,
        searchFocus: _searchFocus,
        onSearchSubmitted: _submitSearch,
        onCameraScan: _onScan,
        categories: _categories,
        category: _category,
        onCategory: (c) => setState(() => _category = c),
        favorites: _favorites,
        onlyFavorites: _onlyFavorites,
        onOnlyFavorites: (on) => setState(() => _onlyFavorites = on),
        onToggleFavorite: _toggleFavorite,
        imageUrls: _imageUrls,
        qtyInCart: {for (final l in cart) l.productId: l.qty},
        // The way of a scan, so that a tap waits, too, for a bill that is
        // loading. By id: a part number need not be there, or be unique.
        onAdd: (p) {
          _cart.heldScans.add(p.id);
          _releaseScans();
          _focusScanField();
        },
        // Phone width: the bill (and its warning) is the other tab, so a
        // refusal from a card tap ('สต็อกไม่พอ…') is shown here too.
        notices: [
          if (!_twoPane && _priceWarning != null) _shortNotice(),
          ?_lowStockBanner(products),
        ],
      );

  Widget _billPane(
    List<ProductRow> products,
    List<CartLine> cart,
    bool paying,
  ) => CheckoutBillPane(
    lines: cart,
    products: products,
    paying: paying,
    submitting: _submitting,
    busy: _parkedBusy,
    checking: _payWaits,
    customer: _selectedCustomer,
    onPickCustomer: () async {
      final here = context.read<CustomersRepository>().getCached;
      final c = await pickCustomer(context, _hereFirst(here, _customersFuture));
      if (c == null || !mounted) return;
      setState(() => _selectedCustomer = c);
      unawaited(_refreshRestoredPeople());
    },
    onClearCustomer: () => setState(() => _selectedCustomer = null),
    mechanic: _selectedMechanic,
    onPickMechanic: () async {
      final here = context.read<MechanicsRepository>().getCached;
      final m = await pickMechanic(context, _hereFirst(here, _mechanicsFuture));
      if (m == null || !mounted) return;
      setState(() => _selectedMechanic = m);
      unawaited(_refreshRestoredPeople());
    },
    onClearMechanic: () => setState(() => _selectedMechanic = null),
    parked: [for (final pk in _parked) _parkedBill(pk)],
    onResume: _handleResume,
    onDeleteParked: _handleDeleteParked,
    notice: _priceWarning == null || paying ? null : _warningBanner(),
    editingPriceId: _editingPriceId,
    onQty: (l, qty) {
      final product = products.where((p) => p.id == l.productId).firstOrNull;
      final err = _cart.setQty(l.productId, qty, product);
      if (err != null) _warn(err);
    },
    onEditPrice: (l) => setState(() => _editingPriceId = l.productId),
    onCommitPrice: (l, v) => _commitPrice(l.productId, v),
    onResetPrice: (l) {
      _cart.resetPrice(l.productId);
      _clearWarn();
      _checkPrices();
    },
    subtotal: _subtotal,
    discount: _discount,
    discountField: CheckoutDiscountField(
      controller: _discountCtrl,
      isPercent: _discountIsPct,
      discount: _discount,
      onMode: _setDiscountMode,
      onChanged: _onDiscountChanged,
    ),
    mechanicDelta: _cart.mechanicDelta,
    total: _total,
    onQuote: _handleSaveQuote,
    onClear: _confirmClearCart,
    onPark: _handlePark,
    onPay: _openPayment,
  );

  void _setDiscountMode(bool toPct) {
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
  }

  void _onDiscountChanged(String v) {
    final raw = double.tryParse(v) ?? 0;
    if (_discountIsPct) {
      // 0–100 is enforced by percentInputFormatters.
      setState(() => _discountPct = raw);
      return;
    }
    final subtotal = _subtotal;
    final d = raw < 0 ? 0.0 : (raw > subtotal ? subtotal : raw);
    setState(() => _discountAmount = d);
    if (d != raw) {
      _syncDiscountText();
      _discountCtrl.selection = TextSelection.collapsed(
        offset: _discountCtrl.text.length,
      );
    }
  }

  void _commitPrice(String productId, String value) {
    final p = double.tryParse(value) ?? 0;
    final err = _cart.setPrice(productId, p);
    setState(() => _editingPriceId = null);
    err != null ? _warn(err) : _clearWarn();
  }

  ParkedBill _parkedBill(ParkedSaleRow pk) {
    final lines = _decodeParkedLines(pk);
    final blob = _decodeBlob(pk);
    final custName = (blob['customerName'] as String?)?.trim() ?? '';
    final mechName = (blob['mechanicName'] as String?)?.trim() ?? '';
    final title = custName.isNotEmpty
        ? custName
        : mechName.isNotEmpty
        ? mechName
        : lines.isEmpty
        ? 'บิล'
        : thaiNameFirst(lines.first.nameTH, lines.first.name);
    return (
      row: pk,
      title: lines.length > 1 ? '$title +${lines.length - 1}' : title,
      total: (blob['total'] as num?)?.toDouble() ?? 0,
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
        // In sight from the products, too.
        if (_parked.isNotEmpty)
          Text(' · พัก ${_parked.length}'), // agent ร่าง — owner approval
        if (pieces > 0) ...[
          const SizedBox(width: 6),
          Badge(
            key: const Key('cart-tab-count'),
            backgroundColor: AppColors.low,
            textColor: AppColors.onLow,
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
    return _noticeBanner(
      key: const Key('no-shift-banner'),
      icon: Icons.lock_clock,
      text: noOpenShiftForSale, // the refusal's own words
      button: 'ไปหน้าลิ้นชัก', // agent ร่าง — owner approval
      onPressed: () => context.go(AppRoutes.cashDrawer),
    );
  }

  Widget _noticeBanner({
    required Key key,
    required IconData icon,
    required String text,
    required String button,
    required VoidCallback onPressed,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fg = isDark ? AppColors.warningTextOnDark : AppColors.warningText;
    return Container(
      key: key,
      color: isDark ? AppColors.warningBannerDark : AppColors.warningBanner,
      padding: const EdgeInsets.fromLTRB(16, 4, 12, 4),
      child: Row(
        children: [
          Icon(icon, color: fg, size: 22),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: fg,
              ),
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton(onPressed: onPressed, child: Text(button)),
        ],
      ),
    );
  }

  // ── LowStock banner (once per session) ──
  Widget? _lowStockBanner(List<ProductRow> products) {
    if (lowStockShownThisSession || _lowStockDismissed) return null;
    final buckets = lowStockBuckets(products);
    if (buckets.out.isEmpty && buckets.low.isEmpty) return null;
    return LowStockBanner(
      outOfStock: buckets.out,
      lowStock: buckets.low,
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
  }

  /// The message box where room is short: over the cards (phone width) and
  /// over the payment step.
  Widget _shortNotice() => Padding(
    padding: const EdgeInsets.fromLTRB(14, 0, 12, 12),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 60),
      child: SingleChildScrollView(child: _warningBanner()),
    ),
  );

  /// The message box ([_priceWarning]) with its close button: red with ⚠, or
  /// neutral for a plain notice ([_warningIsInfo]).
  Widget _warningBanner() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final scheme = Theme.of(context).colorScheme;
    final info = _warningIsInfo;
    final fg = info ? scheme.onSurface : AppTones.of(context).danger;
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
          if (!info) ...[
            Icon(Icons.warning_amber_rounded, size: 20, color: fg),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text(
                _priceWarning!,
                style: TextStyle(
                  color: fg,
                  fontSize: 14,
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
}
