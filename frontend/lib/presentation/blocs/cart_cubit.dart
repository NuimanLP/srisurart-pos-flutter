// CartCubit — checkout cart state. flutter_bloc port of CartNotifier
// (formerly in checkout_screen.dart). Self-contained: no repository/context
// dependency, pure synchronous mutations, every mutation creates a new List
// instance (so Cubit's `==` emit-skip never suppresses a rebuild). Validation
// methods (add/setQty/setPrice) return a String? error alongside emitting,
// mirroring the JS addToCart/setQty/setPrice stock/cost guards.

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../data/db/database.dart';
import '../../domain/models/aggregates.dart' show UnclearSale;

/// One cart line. Mirrors the JS cart item shape (productId, partNo, name,
/// nameTH, price, originalPrice, cost, qty).
class CartLine {
  final String productId;
  final String? partNo;
  final String name;
  final String? nameTH;
  final double price;
  final double originalPrice;
  final double cost;
  final int qty;

  /// Put on the bill from this device's products, before the server had said
  /// what they cost now. Not a line of a quote or a parked bill: its price is
  /// agreed.
  final bool unchecked;

  const CartLine({
    required this.productId,
    this.partNo,
    required this.name,
    this.nameTH,
    required this.price,
    required this.originalPrice,
    required this.cost,
    required this.qty,
    this.unchecked = false,
  });

  CartLine copyWith({double? price, int? qty}) => CartLine(
    productId: productId,
    partNo: partNo,
    name: name,
    nameTH: nameTH,
    price: price ?? this.price,
    originalPrice: originalPrice,
    cost: cost,
    qty: qty ?? this.qty,
    unchecked: unchecked,
  );

  bool get overridden => price != originalPrice;
}

/// The rest of an open bill, which lives in the checkout screen: kept here
/// while the counter looks at another screen, or while it is saved.
class CheckoutDraft {
  final CustomerRow? customer;
  final MechanicRow? mechanic;
  final double discountAmount;
  final bool discountIsPct;
  final double discountPct;
  final String discountText;
  final String payMethod;
  final String? payAccountId;
  final String cashText;

  const CheckoutDraft({
    required this.customer,
    required this.mechanic,
    required this.discountAmount,
    required this.discountIsPct,
    required this.discountPct,
    required this.discountText,
    required this.payMethod,
    required this.payAccountId,
    required this.cashText,
  });
}

class CartCubit extends Cubit<List<CartLine>> {
  CartCubit() : super(const []);

  double get subtotal => state.fold(0, (s, i) => s + i.price * i.qty);
  double get originalSubtotal =>
      state.fold(0, (s, i) => s + i.originalPrice * i.qty);
  double get mechanicDelta =>
      state.fold(0, (s, i) => s + (i.price - i.originalPrice) * i.qty);

  /// The quote this cart is being sold against ("→ ขาย", #27), or null. Lives
  /// with the cart — not the checkout screen — because the cart survives a
  /// teardown of that screen, and a cart that lost its quote id would be sold
  /// as a plain bill and leave the quote open. Reset only by [clear] (a
  /// finished sale, a park, ล้างรายการ, sign-out) or a new [setLines].
  String? get quoteId => _quoteId;
  String? _quoteId;

  /// Belongs to the current lines, so it goes with them: dropped by [clear]
  /// (sign-out included) and [setLines].
  CheckoutDraft? _draft;

  void keepDraft(CheckoutDraft draft) => _draft = draft;

  /// What the open sell screen holds of this bill. It is asked for when that
  /// screen goes, so the bill is whole again wherever the counter went.
  CheckoutDraft Function()? _screen;

  /// A sell screen opens: what the last one kept, or holds still (a page that
  /// is left stays for the time of its animation).
  CheckoutDraft? openScreen(CheckoutDraft Function() holds) {
    final draft = takeDraft() ?? _screen?.call();
    _screen = holds;
    return draft;
  }

  /// The screen that [holds] the bill goes. Nothing is kept when another one has
  /// taken over, or the till was handed over ([signedOut]).
  void closeScreen(CheckoutDraft Function() holds) {
    if (_screen != holds) return;
    _screen = null;
    if (!saving) _draft = holds();
  }

  /// The kept draft, once; while [saving] as often as a screen opens.
  CheckoutDraft? takeDraft() {
    final draft = _draft;
    if (!saving) _draft = null;
    return draft;
  }

  // ── Saving ──
  //
  // Kept here because a save outlives the screen that started it: a screen
  // opened meanwhile must not sell, or change, the same bill again.

  /// The lines of the bill being saved: the very list, as its identity.
  List<CartLine>? _saving;

  /// This bill is on its way: nothing may change it, sell it or replace it.
  bool get saving => _saving != null;

  /// Scanned codes that wait for a dialog, a save or the product list.
  final heldScans = <String>[];

  /// What a save has to say that ended after its screen was left. [unclear]:
  /// the bill, when nobody knows yet whether it was recorded.
  ({String text, bool sold, UnclearSale? unclear})? saveNote;

  /// Sets [saveNote], and tells the screen that is open by now, if any.
  void tell(({String text, bool sold, UnclearSale? unclear}) note) {
    saveNote = note;
    emit(List.of(state));
  }

  /// These very lines, as the bill they were sent as, when its answer was lost.
  /// They must not be sold before that bill's fate is known, whoever finds it
  /// out: another tab may, and then nothing else on this device tells. The goods
  /// do not either: the next customer may buy the same. Goes as soon as the lines
  /// are others.
  UnclearSale? unclear;

  String? get sentAs => unclear?.id;

  /// Locks the bill; returns its lines, which [endSaving] wants back.
  List<CartLine> startSaving(CheckoutDraft draft) {
    _draft = draft;
    final bill = _saving = List.of(state);
    emit(bill);
    return bill;
  }

  bool isSaving(List<CartLine> bill) => identical(_saving, bill);

  /// Unlocks [bill], and clears it when [sold]. False, with nothing touched,
  /// when it is no longer the bill in the cart (signed out meanwhile).
  bool endSaving(List<CartLine> bill, {required bool sold}) {
    if (!isSaving(bill)) return false;
    _saving = null;
    sold ? clear() : emit(List.of(bill));
    return true;
  }

  void clear() {
    _quoteId = null;
    unclear = null;
    _draft = null;
    _saving = null;
    emit(const []);
  }

  /// The till is handed over: nothing of the last person's bill stays.
  /// A failed save is still told: it is money that may have been taken.
  void signedOut() {
    heldScans.clear();
    if (saveNote?.sold ?? false) saveNote = null;
    _screen = null;
    clear();
  }

  void setLines(List<CartLine> lines, {String? quoteId}) {
    _quoteId = quoteId;
    unclear = null;
    _draft = null;
    emit(lines);
  }

  /// The same bill with other [lines].
  void changeLines(List<CartLine> lines) {
    unclear = null;
    emit(lines);
  }

  /// Add one unit of [p]. Returns an error string when it would exceed stock,
  /// else null (mirrors JS addToCart's stock-cap warning). A new line is
  /// [CartLine.unchecked] when told so; one that is there stays what it is.
  String? add(ProductRow p, {bool unchecked = false}) {
    final existing = state.where((i) => i.productId == p.id).firstOrNull;
    final newQty = (existing?.qty ?? 0) + 1;
    if (newQty > p.stock) {
      return 'สต็อก "${p.name}" เหลือเพียง ${p.stock} ชิ้น';
    }
    if (existing != null) {
      changeLines([
        for (final i in state)
          i.productId == p.id ? i.copyWith(qty: newQty) : i,
      ]);
    } else {
      changeLines([
        ...state,
        CartLine(
          productId: p.id,
          partNo: p.partNo,
          name: p.name,
          nameTH: p.nameTH,
          price: p.price,
          originalPrice: p.price,
          cost: p.cost,
          qty: 1,
          unchecked: unchecked,
        ),
      ]);
    }
    return null;
  }

  /// Set qty; qty<=0 removes the line. Returns an error when over stock.
  String? setQty(String productId, int qty, ProductRow? product) {
    if (qty <= 0) {
      changeLines(state.where((i) => i.productId != productId).toList());
      return null;
    }
    if (product != null && qty > product.stock) {
      return 'สต็อก "${product.name}" เหลือเพียง ${product.stock} ชิ้น';
    }
    changeLines([
      for (final i in state)
        i.productId == productId ? i.copyWith(qty: qty) : i,
    ]);
    return null;
  }

  /// Price override — blocks below cost. Returns an error string when blocked.
  String? setPrice(String productId, double newPrice) {
    final item = state.where((i) => i.productId == productId).firstOrNull;
    if (item == null) return null;
    if (newPrice < item.cost) {
      return 'ราคา ฿$newPrice ต่ำกว่าทุน ฿${item.cost} — ห้ามขายต่ำกว่าทุน';
    }
    changeLines([
      for (final i in state)
        i.productId == productId ? i.copyWith(price: newPrice) : i,
    ]);
    return null;
  }

  void resetPrice(String productId) {
    changeLines([
      for (final i in state)
        i.productId == productId ? i.copyWith(price: i.originalPrice) : i,
    ]);
  }
}
