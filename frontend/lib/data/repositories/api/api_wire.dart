// The wire conventions every ApiRepository shares (#56, ADR-0010).
//
// Three things live here and nowhere else, because two repositories getting
// them subtly different is exactly the "invariant ชุดที่สอง" ADR-0010 §3 bans:
//
//  1. **Money crosses the wire as a string** (`"1234.50"`, 02_API_SCREENS.md
//     §1.1). The server parses a JSON number too, but `0.1 + 0.2` is how a
//     receipt total ends up a satang off the paper in the customer's hand, so
//     the client sends the string form and never the double.
//  2. **Timestamps are ISO-8601 UTC** and become local `DateTime`s here.
//  3. **A field the response omits leaves its row alone** — `keepMoney` below.
//  4. **An `ApiException` must never reach a screen.** Checkout / Returns /
//     Cash Drawer all render a failure as
//     `e.toString().replaceFirst('Exception: ', '')` — see
//     `returns_screen.dart:242` and `cash_drawer_screen.dart:211`. A raw
//     `ApiException.toString()` would print `ApiException(status: 409,
//     code: …)` at the counter. Every conversion goes through
//     `posExceptionFromApi` (api_exception.dart), which re-throws a
//     [PosException] whose `toString()` is the resolved Thai sentence alone.
//     4xx/429 read the same either way; a 5xx has two texts, and which one a
//     path uses is fixed by what it has always shown:
//      - [rethrowThai] / `rethrowServerRefusal` — the server's text
//        (`thaiMessage`, e.g. the 503 IN_FLIGHT sentence). Sales, returns,
//        shifts, settings, product delete, PIN setup, and every 4xx verdict.
//      - [rethrowCounterError] / `posExceptionFromApi(e)` — the connection
//        sentence (`resolveCounterError`). Every path that used to let the
//        raw exception reach the screen (#644), and the parked 5xx of a
//        customer or credit-payment write (08 §5).
//     503 `IDEMPOTENCY_KEY_IN_FLIGHT` reads its own "wait" sentence either
//     way (owner 2026-10-06).
//     A new path picks the one matching what its screen showed before; a new
//     screen uses [rethrowCounterError]. `api_exception_never_escapes_test`
//     pins both texts per path.
//  5. **Only a 4xx is a verdict** — [isVerdict] and [PendingWrites]. A write
//     whose reply was lost has NOT necessarily failed, and the retry must
//     carry the first attempt's id and `Idempotency-Key` or it becomes a
//     second bill. This is the money rule of the whole slice.
//     A parked attempt is closed only after its local apply has succeeded,
//     and a newer edit of the same record supersedes its parked older edits
//     (closed when the newer one is sent): a PATCH replaces whole values, so
//     the older edit pressed again goes out under a NEW key — its old key
//     would only replay a stale stored reply (08 §5, owner 2026-10-07).

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../../core/network/api_exception.dart';
import '../../../core/network/server_error_resolver.dart';
import '../../../core/utils/ids.dart';
import '../../db/database.dart';
import 'reply_figures.dart';

/// Parses a `NUMERIC` as the API hands it back (`"1234.50"`, or a JSON number
/// from a handler that skipped the string form). `null` → 0.
double money(Object? wire) {
  if (wire == null) return 0;
  if (wire is num) return wire.toDouble();
  return double.parse(wire as String);
}

/// Same as [money] but keeps `null` as `null` — for the nullable columns
/// (`physicalCash`, `mechanicCreditBalanceAfter`, `mechanicDelta`).
double? moneyOrNull(Object? wire) => wire == null ? null : money(wire);

/// Baht → the wire's two-decimal string. `1250.5` → `"1250.50"`.
///
/// Rounds through integer satang rather than `toStringAsFixed`, which is a
/// float formatting of a float and rounds half-to-even on some inputs; the
/// server's `toSatang` refuses anything with a third decimal, so a value that
/// formats a hair off is a 400 at the counter.
String wireMoney(num baht) {
  final satang = (baht * 100).round();
  final sign = satang < 0 ? '-' : '';
  final abs = satang.abs();
  return '$sign${abs ~/ 100}.${(abs % 100).toString().padLeft(2, '0')}';
}

/// ISO-8601 from the server → a local `DateTime`, which is what every Drift
/// `DateTimeColumn` in this app holds.
DateTime stamp(Object? wire) => DateTime.parse(wire as String).toLocal();

DateTime? stampOrNull(Object? wire) => wire == null ? null : stamp(wire);

/// A fresh `Idempotency-Key` header for one money/stock write.
///
/// One key per logical attempt, generated BEFORE the request and reused
/// verbatim on every retry of that same attempt — that is the whole point of
/// the header (`server/README.md` *Idempotency*). Minting one per call would
/// hand the server a new key each time and ring the bill up twice, which is
/// #56 AC2 — so the money paths do not call this directly, they go through
/// [PendingWrites], which is what remembers the attempt across presses.
Map<String, String> idempotencyKey() => {'Idempotency-Key': newIdempotencyKey('idem')};

/// Runs [body] and converts an [ApiException] into the plain `Exception` the
/// screens already know how to display. Everything else (a `SocketException`,
/// a `TimeoutException`) is left alone: it is not a server verdict and has no
/// Thai sentence of its own. A 5xx keeps the server's text
/// (`posExceptionFromApi(keepServerTextOn5xx: true)`) — what these paths have
/// always shown.
Future<T> rethrowThai<T>(Future<T> Function() body) async {
  try {
    return await body();
  } on ApiException catch (e) {
    throw posExceptionFromApi(e, keepServerTextOn5xx: true);
  }
}

/// [rethrowThai] for the paths that used to let the raw [ApiException] reach
/// the screen: a 5xx reads as the connection sentence, exactly what the
/// screen's `ServerErrorResolver.resolveCounterError` rendered for it.
Future<T> rethrowCounterError<T>(Future<T> Function() body) async {
  try {
    return await body();
  } on ApiException catch (e) {
    throw posExceptionFromApi(e);
  }
}

/// A 2xx whose body is not what the call returns: the server answered and may
/// have committed, so this is never queued or retried as a new write. The
/// sentence is the connection one — what the counter has always read here.
PosException unreadableResponse() =>
    PosException('UNREADABLE_RESPONSE', ServerErrorResolver.resolve(null));

/// Whether [e] is the server's FINAL answer about a money/stock write — that
/// is, whether the attempt that raised it can safely be forgotten.
///
/// 🔴 Only a 4xx is a verdict. A 5xx (including nginx's own 502/504 —
/// `ApiClient`'s write timeout sits above nginx's, so a proxy read-timeout is
/// the likeliest shape of a lost reply) and a 429 both leave the bill's fate
/// UNKNOWN: the transaction may have committed and only the reply was lost.
/// Forgetting the attempt there means the counter's next press mints a fresh
/// id and a fresh `Idempotency-Key`, which misses both of the server's defences
/// at once and rings the customer up twice.
///
/// 503 `IDEMPOTENCY_KEY_IN_FLIGHT` is the sharpest case and falls out of the
/// same rule: it means *the original is still running*, so it is the one reply
/// that must never close an attempt.
bool isVerdict(ApiException e) => e.statusCode < 500 && e.statusCode != 429;

/// What the counter reads when it tries to take money with no drawer open
/// (owner's decision, 2026-09-13). The server answers `409 NO_OPEN_SHIFT` to
/// both writes; these are the per-action sentences, used for the pre-check below
/// AND for that 409, so the counter reads the same words either way.
const noOpenShiftForSale = 'กรุณาเปิดกะก่อนขาย';
const noOpenShiftForCreditPayment = 'กรุณาเปิดกะก่อนรับชำระ';

/// Whether this device's cache holds an OPEN drawer — the server's own test
/// (`requireOpenShiftIdFor`): `isActive` and `closedAt IS NULL`, no date check.
///
/// Read from Drift, never from the network, so it answers offline — which is the
/// point: an offline credit payment is queued, and without this it would be
/// refused only later, during a flush, with the cash already in the drawer.
///
/// ⚠️ It is a cache. `ApiShiftsRepository` patches the row from every
/// open/close reply and nothing else writes shifts on the API build (ADR-0004:
/// one `pos` device), so it goes stale only when that device's own reply was
/// lost or the cache was wiped. Stale-open → the server still refuses with
/// `NO_OPEN_SHIFT`; stale-closed (wiped cache) → pressing เปิดร้าน re-reads the
/// server's same-day shift and patches it back.
Future<bool> hasOpenShift(AppDatabase db) async {
  final open =
      await (db.select(db.shifts)
            ..where((t) => t.isActive.equals(true) & t.closedAt.isNull())
            ..limit(1))
          .getSingleOrNull();
  return open != null;
}

/// A value to write, or [Value.absent] when the response did not carry the
/// field at all.
///
/// 🔴 Absent must leave the column as it is. Writing a default (0, or a locally
/// derived number) for a missing field is the silent-corruption path the ADR
/// forbids: a stale figure is visibly old, a fabricated one is not.
Value<double> keepMoney(double? v) =>
    v == null ? const Value.absent() : Value(v);

/// A sale reply's `customerAfter` → the local customer row: points and spend
/// AS THE SERVER HAS THEM. Shared by the online sale (`ApiSalesRepository`) and
/// the pushed offline one (`patchSaleFromPushReply`, #455) so the two cannot
/// drift. `updatedAt` is not touched: it is a sync cursor and the reply has none.
Future<void> patchCustomerAfter(AppDatabase db, Map<dynamic, dynamic> c) async {
  final id = c['id'];
  if (id is! String) return;
  final points = c['points'];
  final companion = CustomersCompanion(
    points: points is int ? Value(points) : const Value.absent(),
    totalSpend: keepMoney(moneyOrNull(c['totalSpend'])),
  );
  if (companion == const CustomersCompanion()) return;
  await (db.update(db.customers)..where((t) => t.id.equals(id))).write(companion);
}

/// A sale reply's `mechanicAfter` → all four running totals as the server has
/// them (#82). 🔴 `totalCredit` is NOT written: it is the legacy alias of
/// `totalDiscount` settled in #11, and the server never moves it either.
Future<void> patchMechanicAfter(AppDatabase db, Map<dynamic, dynamic> m) async {
  final id = m['id'];
  if (id is! String) return;
  final companion = MechanicsCompanion(
    totalSales: keepMoney(moneyOrNull(m['totalSales'])),
    totalDiscount: keepMoney(moneyOrNull(m['totalDiscount'])),
    totalMarkup: keepMoney(moneyOrNull(m['totalMarkup'])),
    creditBalance: keepMoney(moneyOrNull(m['creditBalance'])),
  );
  if (companion == const MechanicsCompanion()) return;
  await (db.update(db.mechanics)..where((t) => t.id.equals(id))).write(companion);
}

/// One `movements[]` entry from a server response → the local log row.
///
/// Every number is the server's: `delta` and `stockAfter` are what it actually
/// wrote, and `type` is its own label ('sale' / 'return' / 'void' — migration
/// `1788652800003` separated void from return precisely so reports stop counting
/// one as the other, so it is copied, never inferred from which endpoint replied).
MovementRow movementRowFromWire(Map<String, dynamic> mv) => MovementRow(
  id: mv['id'] as String,
  productId: mv['productId'] as String,
  partNo: mv['partNo'] as String? ?? '',
  name: mv['name'] as String? ?? '',
  delta: mv['delta'] as int,
  type: mv['type'] as String,
  note: mv['note'] as String?,
  stockAfter: mv['stockAfter'] as int,
  date: stamp(mv['date']),
);

/// One attempt at a money/stock write: the id the endpoint is to record it
/// under and the `Idempotency-Key` it is sent with.
class PendingWrite {
  PendingWrite._({
    required this.fingerprint,
    required this.id,
    required this.headers,
  });

  /// What identifies "this same action, sent again". See [PendingWrites].
  final String fingerprint;

  /// The client-generated document id. Used by `POST /sales`, which takes the
  /// bill id from the client so the server can recognise a replay by it
  /// (`existingSale`); ignored by the endpoints that mint their own id, where
  /// the `Idempotency-Key` is the only defence.
  final String id;

  /// The `Idempotency-Key` header, minted once and reused on every retry.
  final Map<String, String> headers;

  /// What was here before it was sent for the first time.
  ReplyFigures? figures;
}

/// The money/stock writes this device has sent and never got a verdict for.
///
/// 🔴 This is what stops a cashier's second press after a lost reply from
/// becoming a second bill, a second credit note, or a second drawer entry.
/// The shop's link is not reliable and `ApiClient` gives up after a timeout,
/// so the ordinary failure is: the request commits server-side, the reply is
/// lost, the counter reads `ขายไม่สำเร็จ…` and presses again. Re-sending the SAME id and
/// the SAME `Idempotency-Key` makes that second press replay the first write.
/// Minting a fresh pair defeats both of the server's defences at once.
///
/// An entry is dropped the moment the server gives a verdict ([isVerdict]) — and
/// otherwise after [_ttl], because the fingerprint is a value, not an identity:
/// two genuinely different walk-ins buying one ฿250 oil filter for cash produce
/// the same fingerprint, and without an expiry the second one would replay the
/// first one's bill hours later. Ten minutes is far longer than a counter takes
/// to press again and far shorter than the gap between two coincidentally
/// identical carts.
///
/// 🔴 A page that was left open with its ลองอีกครั้ง asks later than that, and a new
/// pair then writes it twice. So a caller that can say so names the `action`: one
/// `Object()` for as long as the page or dialog is open. Sent again by the same
/// one it is the same write, however late. With `expires: false` every one is.
class PendingWrites {
  PendingWrites({this.expires = true});

  /// False where the server tells two writes apart by more than the key.
  final bool expires;

  final Map<String, _Parked> _open = {};

  static const Duration _ttl = Duration(minutes: 10);

  /// The server forgets a key after 24 hours (`IDEMPOTENCY_TTL_SECONDS`), and
  /// then does the same write once more.
  static const Duration _serverKnows = Duration(hours: 23);

  /// Tests move it.
  @visibleForTesting
  static DateTime Function() now = DateTime.now;

  bool _fresh(_Parked p) => !expires || now().difference(p.at) < _ttl;

  /// The id + `Idempotency-Key` [fingerprint] should be sent under: a new pair
  /// the first time, the SAME pair while the first attempt's fate is unknown.
  PendingWrite of(String fingerprint, {Object? action}) {
    final parked = _open[fingerprint];
    if (parked != null) {
      final same = action != null && identical(parked.action, action);
      if (same && now().difference(parked.at) >= _serverKnows) {
        throw const PosException(
          'RETRY_TOO_LATE',
          // agent ร่าง — owner approval
          'ผ่านมานานเกินไป จึงไม่รู้ว่าครั้งก่อนบันทึกแล้วหรือยัง '
              'กรุณาปิดหน้านี้ ตรวจยอดล่าสุด แล้วทำใหม่',
        );
      }
      if (same || _fresh(parked)) {
        parked.action = action ?? parked.action;
        return parked.write;
      }
    }
    final write = PendingWrite._(
      fingerprint: fingerprint,
      id: newUuid(),
      headers: idempotencyKey(),
    );
    _open[fingerprint] = _Parked(write, now(), action);
    return write;
  }

  /// The server answered: the next press is a new action, not a retry.
  void close(PendingWrite write) => _open.remove(write.fingerprint);

  /// Close every attempt whose fingerprint matches [test] — for a write that
  /// supersedes other parked ones (a later edit of the same record).
  void closeWhere(bool Function(String fingerprint) test) =>
      _open.removeWhere((fingerprint, _) => test(fingerprint));

  /// Whether the attempt with [id] may still be sent again. For a caller that
  /// keeps something per attempt beside this class and must drop it once the
  /// attempt is gone.
  bool isParked(String id) => _open.values.any(
        (p) => p.write.id == id && (p.action != null || _fresh(p)),
      );

  /// Whether any attempt is still parked (neither closed nor past its TTL).
  bool get anyParked =>
      _open.values.any(_fresh);

  /// When the last live attempt stops counting as parked (its TTL runs out),
  /// or `null` when none is parked — for a caller that shows [anyParked] and
  /// must refresh it when it turns false on its own.
  DateTime? get parkedUntil {
    final now = PendingWrites.now();
    DateTime? until;
    for (final p in _open.values) {
      final end = p.at.add(_ttl);
      if (end.isAfter(now) && (until == null || end.isAfter(until))) until = end;
    }
    return until;
  }

  /// Close the attempt only if [e] is a verdict. A 5xx or a 429 leaves it
  /// parked, which is the entire point of this class — see [isVerdict].
  void closeIfVerdict(PendingWrite write, ApiException e) {
    if (isVerdict(e)) close(write);
  }
}

class _Parked {
  _Parked(this.write, this.at, this.action);
  final PendingWrite write;
  final DateTime at;

  /// The page or dialog that sent it last.
  Object? action;
}
