// ApiSalesRepository — `POST /api/v1/sales`, then patch the Drift cache (#56, ADR-0010).
//
// The whole point of this class is what it does NOT do. `SalesRepository.saveSale`
// is a Drift transaction that pre-checks stock, decrements it, grants points and
// moves the customer/mechanic ledgers. Every one of those is now the server's job
// (`server/src/sales/sales.service.ts`), so calling the Drift service after a `201`
// would decrement the stock a second time, and pre-checking stock locally would
// refuse a bill the server would have taken — local stock is a cache, and a cache
// that vetoes the truth is worse than a stale one. So: send, then copy the
// server's answer into the local rows. ADR-0010 §3.
//
// Corollary, applied literally below: **no client-side arithmetic on a
// server-owned number.** `pointsGranted`, the new stock, the customer's points and
// spend, the mechanic's credit balance and the receipt number are all read off the
// response. Where the response does not carry a field, the local row is left
// STALE rather than reconstructed — an invented value is a second set of
// invariants that drifts silently, which is exactly what the ADR bans.
//
// #82 widened `CreateSaleResult` with the four fields #56 had to leave stale —
// `shiftId`, `items[].costAtSale`, `movements[]` and `mechanicAfter` (the
// mechanic's four running totals). All four are patched below, read off the
// response and never worked out here.
//
// 🔴 Each is read DEFENSIVELY: a server that predates #82 answers without them,
// and the counter must not see a crash because a field is missing. Absent means
// the row (or the table) is left exactly as it was — it never means "compute it
// locally". That is ADR-0010 §3 verbatim: a field the response does not carry is
// stale until a read slice refreshes it, and reconstructing it here is the second
// set of invariants the ADR bans.

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:drift/drift.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/network/server_error_resolver.dart';
import '../../../core/network/transport_failure.dart';
import '../../../core/utils/ids.dart';
import '../../../core/utils/money.dart';
import '../../../domain/models/aggregates.dart';
import '../../db/database.dart';
import '../../storage/token_storage.dart' show TokenStoreUnavailableException;
import '../../services/doc_number_service.dart';
import '../../sync/applied_effects.dart';
import '../../sync/sync_facade.dart';
import '../../sync/sync_service.dart';
import '../sales_repository.dart';
import '../shifts_repository.dart';
import 'api_wire.dart';
import 'unclear_sale_store.dart';

class ApiSalesRepository implements SalesRepository {
  ApiSalesRepository({
    required this.api,
    required this.db,
    required this.drift,
    this.syncService,
    this.syncFacade,
    this.docNumberService,
    this.isOffline = false,
  }) {
    unawaited(_publishUnclear()); // one left by the page before a refresh
  }

  final ApiClient api;

  /// Used ONLY for plain row patches. Never `db.transaction` around the network
  /// call, and never a Drift transactional service.
  @override
  final AppDatabase db;

  /// Reads stay on Drift until the read slice (#55) replaces them.
  final SalesRepository drift;

  final SyncService? syncService;
  final SyncFacade? syncFacade;
  final DocNumberService? docNumberService;
  bool isOffline;

  /// The sales that were sent and got no answer. This is what stops the second
  /// press after a lost reply from becoming a second bill.
  late final UnclearSaleStore _store = UnclearSaleStore(db);

  /// The bill this page is waiting for right now. It has an entry already, but
  /// is not unclear yet.
  String? _sending;

  /// The bills this page has sent, less those that the server answered: known
  /// from the sending itself, because the entry may be gone by the time somebody
  /// asks (another tab ended it).
  final _unanswered = <String>{};

  /// After this long, a request that the server has no bill for can no longer
  /// be running, so its 404 is final. The most each step can take, added up:
  /// `ApiClient` aborts the last send after 95 s (40, a refresh of 15, 40);
  /// nginx waits 60 s for the headers and 60 s for the body (its defaults) and
  /// tries 3 connects of 2 s; the api waits 10 s for a connection, then the
  /// transaction ceiling is 25 s, and 25 s for the checks before it and the
  /// commit. Under 5 minutes; the rest is margin.
  ///
  /// 🔴 Measured by the server's clock alone, from one of its answers
  /// ([UnclearSaleEntry.since]) to another. This device's clock can jump.
  static const notRunningAfter = Duration(minutes: 6);

  /// Whether a stored bill can still arrive, or cannot be read.
  bool _open = false;

  @override
  bool get hasParkedAttempt => _open;

  @override
  bool wasLeftUnclear(String id) => _unanswered.contains(id);

  @override
  Stream<bool> watchBlockedByNoShift() =>
      ShiftsRepository(db).watchShiftOpen().map((open) => !open);

  bool get _isDegraded {
    if (isOffline) return true;
    final sync = syncService ??
        (syncFacade is SyncService ? syncFacade as SyncService : null);
    if (sync != null) {
      return sync.currentStatus == SyncStatus.degraded ||
          sync.currentStatus == SyncStatus.syncing ||
          sync.currentOutboxRemaining > 0;
    }
    if (syncFacade != null) {
      try {
        final dynamic facade = syncFacade;
        final status = facade.currentStatus;
        if (status == SyncStatus.degraded || status == SyncStatus.syncing) {
          return true;
        }
      } catch (_) {}
    }
    return false;
  }

  @override
  Future<SaleRow> saveSale(SaleInput input) {
    return rethrowThai(() async {
      // No open drawer, no sale (owner, 2026-09-13). Checked before an attempt is
      // parked, so a refused press leaves nothing to replay.
      final activeShift = await (db.select(db.shifts)
            ..where((t) => t.isActive.equals(true) & t.closedAt.isNull())
            ..limit(1))
          .getSingleOrNull();
      if (activeShift == null) {
        throw const PosException('NO_OPEN_SHIFT', noOpenShiftForSale);
      }

      final offline = _isDegraded;
      final (attempt, before) = await _claim(input, offline: offline);
      if (offline) {
        return _saveOffline(
          saleId: attempt.id,
          idempotencyKey: attempt.key,
          input: input,
          shiftId: activeShift.id,
        );
      }
      return _send(attempt, input, before: before);
    }).whenComplete(_publishUnclear);
  }

  /// Sends [attempt], whose entry is on the device. [before]: that entry as it
  /// was, when the bill had been sent before and that answer was lost.
  Future<SaleRow> _send(
    UnclearSaleEntry attempt,
    SaleInput input, {
    required UnclearSaleEntry? before,
  }) async {
    _sending = attempt.id;
    _unanswered.add(attempt.id);
    try {
      final sale = await _sendOnce(attempt, input, before: before);
      _unanswered.remove(attempt.id);
      return sale;
    } catch (_) {
      // Whatever went wrong here, another tab may have settled this very bill
      // meanwhile, and then it is sold (or was, and [_check] says so).
      final known = await _takeCached(attempt.id);
      if (known != null && !known.sale.voided) return known.sale;
      rethrow;
    } finally {
      _sending = null;
    }
  }

  Future<SaleRow> _sendOnce(
    UnclearSaleEntry attempt,
    SaleInput input, {
    required UnclearSaleEntry? before,
  }) async {
    final Map<String, dynamic> res;
    try {
      res = await _post(attempt.body, {'Idempotency-Key': attempt.key});
    } on ApiException catch (e) {
      // 🔴 A refusal (a verdict: not a 5xx, nginx's own 504 included, nor a 429)
      // says that THIS request is over and recorded nothing. That settles a bill
      // sent once. For one sent [before] it says nothing: the session may have
      // expired, or stock and shift have changed, since that was recorded. The
      // entry is then as it was, and only [checkUnclearSale] can end it. Nor does
      // it when another tab has sent the bill again, or ended it, meanwhile.
      if (isVerdict(e) &&
          await _store.settle(attempt.id, send: attempt.send, next: before) &&
          before == null) {
        _unanswered.remove(attempt.id);
      }
      // The cache said open, the server says closed: same words as the pre-check.
      if (e.code == 'NO_OPEN_SHIFT') {
        throw PosException(e.code, noOpenShiftForSale, e.details);
      }
      rethrow;
    } catch (e) {
      // 🔴 #token-store-unavailable: the web token store (IndexedDB) could not
      // be opened when a 401 on this POST triggered `ApiClient`'s refresh —
      // `_executeRefresh` reads the refresh token from `TokenStorage` BEFORE
      // it sends anything, so this throws before any `/auth/refresh` request
      // goes out. The 401 that triggered it is itself the server's answer to
      // THIS request (unauthenticated → refused before any transaction), so
      // it committed nothing — this is neither a transport failure (nothing
      // is wrong with the socket) nor "the server answered and probably
      // committed" (#413's UNREADABLE_RESPONSE case). Rethrow as-is so the
      // till shows its own Thai sentence ("เปิดที่เก็บข้อมูล…"), never queue
      // offline (there is nothing to replay under an offline receipt number),
      // and keep the id + Idempotency-Key for the retry.
      if (e is TokenStoreUnavailableException) rethrow;
      // 🔴 #409: only a TRANSPORT failure (timeout, dropped socket) may become
      // an offline bill. Anything else here — a 2xx whose body is not a bill,
      // so `_post`'s cast throws — means the server answered and has probably
      // committed; queuing it would push the same id+key later under an offline
      // receipt number the customer already holds. The entry stays.
      // (A 5xx is an ApiException, handled above.)
      if (!isTransportFailure(e)) {
        throw PosException('UNREADABLE_RESPONSE', ServerErrorResolver.resolve(null));
      }
      // Transition to Degraded and queue offline into outbox with same attempt id & key.
      final sync = _sync;
      if (sync != null) {
        sync.recordNonVerdictWrite();
        return await _saveOffline(
          saleId: attempt.id,
          idempotencyKey: attempt.key,
          input: input,
        );
      }
      rethrow;
    }

    // 🔴 The entry goes in the transaction that writes the bill. If the patch
    // throws, the bill is committed but the counter still sees a failure, so
    // it is exactly as unresolved as after a lost socket.
    return _patchFromResponse(attempt.id, input, res);
  }

  SyncService? get _sync =>
      syncService ??
      (syncFacade is SyncService ? syncFacade as SyncService : null);

  /// The id, key and body [input] goes out under, and the entry as it was when
  /// the same bill was sent before. Online it is on the device before anything
  /// is sent.
  ///
  /// 🔴 No other bill goes out while one can still arrive. The shop's link is
  /// not reliable: `POST /sales` hangs or the socket drops, the server may well
  /// have committed the bill, and the reply is what was lost. A fresh pair
  /// defeats BOTH of the server's defences at once (`existingSale` keys on the
  /// bill id, `idempotency_keys` on the header), and the customer is charged
  /// twice for goods that left the shop once. So with an entry on the device:
  ///  - the same bill ([SaleInput.id] and all) is the same request again;
  ///  - anything else is refused with `SALE_UNCLEAR`; the screen settles it
  ///    first ([checkUnclearSale], [resendUnclearSale]);
  ///  - but [_mustSettleFirst] lets other goods through offline, and once the
  ///    unclear one can no longer arrive ([UnclearSaleEntry.gone]). So there can
  ///    be more than one entry; each keeps its own goods back.
  Future<(UnclearSaleEntry, UnclearSaleEntry?)> _claim(
    SaleInput input, {
    required bool offline,
  }) async {
    try {
      await _store.readAllOrDrop(); // not in the transaction: the drop must stay
      return await db.transaction(() async {
        final selling = {for (final i in input.items) i.productId};
        for (final open in await _store.readAll()) {
          if (open.id == input.id &&
              jsonEncode(_saleBody(open.id, input)) == jsonEncode(open.body)) {
            final again = open.sentAgain();
            if (!offline) await _store.write(again);
            return (again, open);
          }
          if (_mustSettleFirst(open, selling, offline: offline)) {
            throw _unclearRefusal;
          }
        }
        final id = input.id ?? newUuid();
        final next = UnclearSaleEntry(
          id: id,
          key: newIdempotencyKey('idem'),
          body: _saleBody(id, input),
          cart: input.cart,
          send: newUuid(),
        );
        // Offline nothing is sent: the bill and its outbox row are one write.
        if (!offline) await _store.write(next);
        return (next, null);
      });
    } on PosException {
      rethrow;
    } catch (_) {
      // Without the entry a lost reply could be sold twice after a refresh, and
      // a device that cannot write it could not store the bill either.
      throw const PosException(
        'LOCAL_STORE_FAILED',
        // agent ร่าง — owner approval
        'บันทึกข้อมูลในเครื่องนี้ไม่ได้ จึงยังไม่ได้ส่งบิล '
            'กรุณารีเฟรชหน้าจอแล้วลองใหม่',
      );
    }
  }

  static const _unclearRefusal = PosException(
    'SALE_UNCLEAR',
    // agent ร่าง — owner approval
    'ยังไม่รู้ว่าบิลก่อนหน้านี้บันทึกแล้วหรือยัง กรุณาตรวจสอบบิลนั้นก่อนขายต่อ',
  );

  /// The shop goes on selling offline, and when [open] can no longer arrive, but
  /// not the goods of that bill: those would be the second bill for them.
  static bool _mustSettleFirst(
    UnclearSaleEntry open,
    Set<String> selling, {
    required bool offline,
  }) =>
      !offline && !open.gone ||
      (open.body['items'] as List).any((i) => selling.contains(i['productId']));

  @override
  Future<bool> hasUnclearSale() async {
    try {
      return (await _store.readAll()).any((e) => !e.gone);
    } catch (_) {
      return true;
    }
  }

  @override
  Future<UnclearSale?> unclearSale({Set<String>? selling}) async {
    final offline = _isDegraded;
    final open = (await _store.readAllOrDrop()).where(
      (e) =>
          e.id != _sending &&
          (selling == null
              ? !e.gone
              : _mustSettleFirst(e, selling, offline: offline)),
    );
    return open.isEmpty ? null : _unclearOf(open.first);
  }

  @override
  Stream<List<UnclearSale>> watchUnclearSales() => _store.watch().map((all) {
    unawaited(_publishUnclear());
    return [for (final e in all) _unclearOf(e)];
  });

  static UnclearSale _unclearOf(UnclearSaleEntry e) =>
      UnclearSale(e.id, _inputFromWire(e.body, cart: e.cart));

  @override
  Future<UnclearSaleResult> checkUnclearSale(String id) =>
      rethrowThai(() => _check(id)).whenComplete(_publishUnclear);

  /// The bill [id] if this device has it by now, else its entry. Both in one
  /// transaction: another tab writes the one and removes the other at once.
  ///
  /// 🔴 With neither, another tab ended it, and this one cannot tell how. That is
  /// never "not recorded": only [_check] says so, of an entry it removed itself.
  Future<(SaleWithItems?, UnclearSaleEntry?)> _look(String id) =>
      db.transaction(() async {
        final known = await _takeCached(id);
        if (known != null) return (known, null);
        final open = await _store.read(id);
        if (open != null) return (null, open);
        throw const PosException(
          'SALE_SETTLED_ELSEWHERE',
          // agent ร่าง — owner approval
          'บิลนี้ถูกจัดการในอีกแท็บหนึ่งไปแล้ว '
              'กรุณาดูที่แท็บนั้นหรือดูรายการบิลก่อนขายของชุดนี้อีก',
        );
      });

  Future<UnclearSaleResult> _check(String id) async {
    final (known, entry) = await _look(id);
    if (known != null) return _resultOf(known);
    final open = entry!;

    DateTime? at;
    final Map<String, dynamic> bill;
    try {
      final res = await api.get(
        '/api/v1/sales/$id',
        onServerTime: (t) => at = t,
      );
      bill = (res as Map).cast<String, dynamic>();
      if (bill['voided'] == true) {
        await _store.settle(id);
        return (recorded: null, why: _voided);
      }
      // What the server recorded, not what this device sent. Stock, points and
      // ledgers are not in this reply; the pull brings them.
      await _patchFromResponse(id, _inputFromWire(bill), bill);
    } on ApiException catch (e) {
      final left = await _leftFor(open, at);
      if (e.code != 'SALE_NOT_FOUND') {
        throw await _noAnswer(
          open,
          left,
          posExceptionFromApi(e, keepServerTextOn5xx: true),
        );
      }
      if (left == Duration.zero && await _store.settle(id, send: open.send)) {
        return (recorded: null, why: null);
      }
      throw PosException(
        'SALE_NOT_FOUND_YET',
        // agent ร่าง — owner approval
        'ระบบยังไม่พบบิลนี้ แต่บิลอาจยังส่งไปไม่ถึง '
            'กด "ส่งบิลเดิมอีกครั้ง" ได้เลย ระบบจะไม่บันทึกซ้ำ '
            'หรือถ้าจะแก้บิล รออีก ${_minutes(left)} นาทีแล้วตรวจสอบใหม่',
      );
    } on TokenStoreUnavailableException {
      rethrow;
    } catch (e) {
      // The server answered, but not with a bill.
      if (e is TypeError || e is FormatException) {
        final left = await _leftFor(open, at);
        throw await _noAnswer(open, left, unreadableResponse());
      }
      if (!isTransportFailure(e)) rethrow;
      _sync?.recordNonVerdictWrite();
      throw const PosException(
        'SALE_CHECK_OFFLINE',
        // agent ร่าง — owner approval
        'ติดต่อระบบไม่ได้ จึงยังไม่รู้ว่าบิลนี้บันทึกแล้วหรือยัง '
            'ถ้าลูกค้ารับของแล้ว กด "ส่งบิลเดิมอีกครั้ง" '
            'บิลจะเก็บในเครื่องและส่งเองเมื่อเน็ตมา ระบบจะไม่บันทึกซ้ำ',
      );
    }
    return _resultOf((await _look(id)).$1!);
  }

  static const _voided =
      'บิลนี้บันทึกไปแล้ว และถูกยกเลิกแล้ว'; // agent ร่าง — owner approval

  /// Of a bill in the cache; it may have been voided since.
  static UnclearSaleResult _resultOf(SaleWithItems bill) => bill.sale.voided
      ? (recorded: null, why: _voided)
      : (recorded: bill, why: null);

  /// How long the last send of [open] can still be running, at the server's time
  /// [at] (null: not known, so the whole of [notRunningAfter]). The first time
  /// since that send is what the next ones are measured from.
  Future<Duration> _leftFor(UnclearSaleEntry open, DateTime? at) async {
    if (at == null) return notRunningAfter;
    final since = open.since;
    // Also when the server's clock was set back: from here, or it never ends.
    if (since == null || at.isBefore(since)) {
      await _store.settle(
        open.id,
        send: open.send,
        next: open.seen(since: at),
      );
      return notRunningAfter;
    }
    final left = notRunningAfter - at.difference(since);
    return left.isNegative ? Duration.zero : left;
  }

  /// [why] the server did not say what became of [open]. Once nothing of it can
  /// arrive any more, it only keeps its own goods back ([_mustSettleFirst]).
  Future<PosException> _noAnswer(
    UnclearSaleEntry open,
    Duration left,
    PosException why,
  ) async {
    final gone =
        left == Duration.zero &&
        await _store.settle(
          open.id,
          send: open.send,
          next: open.seen(gone: true),
        );
    return PosException(
      why.code,
      // agent ร่าง — owner approval (both)
      '${why.message}\n\n${gone ? 'ขายสินค้าอื่นต่อได้ แต่สินค้าในบิลนี้ยังขายไม่ได้จนกว่าจะรู้ผล' : 'ถ้ายังตรวจสอบไม่ได้ รออีก ${_minutes(left)} นาทีแล้วตรวจสอบใหม่ จะขายสินค้าอื่นต่อได้'}',
      why.details,
    );
  }

  static int _minutes(Duration left) =>
      math.max(1, (left.inSeconds / 60).ceil());

  @override
  Future<UnclearSaleResult> resendUnclearSale(String id) => rethrowThai(() async {
    final (known, entry) = await _look(id);
    if (known != null) return _resultOf(known);
    final open = entry!;
    final input = _inputFromWire(open.body);
    if (_isDegraded) {
      if (!await hasOpenShift(db)) {
        throw const PosException('NO_OPEN_SHIFT', noOpenShiftForSale);
      }
      await _saveOffline(
        saleId: open.id,
        idempotencyKey: open.key,
        input: input,
      );
    } else {
      final again = open.sentAgain();
      // Not when another tab has done something about it since.
      if (!await _store.settle(id, send: open.send, next: again)) {
        return _check(id);
      }
      await _send(again, input, before: open);
    }
    return _resultOf((await _look(id)).$1!);
  }).whenComplete(_publishUnclear);

  /// The bill [id] from the cache, which settles its entry: it is there only
  /// when it was recorded or queued, by this tab or another one.
  Future<SaleWithItems?> _takeCached(String id) async {
    final bill = (await drift.getSalesByIds([id])).firstOrNull;
    if (bill != null) await _store.settle(id);
    return bill;
  }

  /// Tells the sync engine whether an unclear sale can still arrive, so the cash-drawer close
  /// button and the status pill count it as unsent — the same rule
  /// `ApiShiftsRepository.closeShift` refuses on (08 §11).
  Future<void> _publishUnclear() async {
    try {
      _open = (await _store.readAll()).any((e) => !e.gone && e.id != _sending);
    } catch (_) {
      _open = true;
    }
    _sync?.setParkedWrites(hasParkedAttempt ? 1 : 0);
  }

  /// The inverse of [_saleBody], which `GET /sales/:id` answers in too.
  static SaleInput _inputFromWire(
    Map<String, dynamic> w, {
    Map<String, dynamic>? cart,
  }) => SaleInput(
    subtotal: money(w['subtotal']),
    discount: money(w['discount']),
    total: money(w['total']),
    paymentMethod: w['paymentMethod'] as String,
    customerId: w['customerId'] as String?,
    customerName: w['customerName'] as String?,
    mechanicId: w['mechanicId'] as String?,
    mechanicName: w['mechanicName'] as String?,
    mechanicDelta: moneyOrNull(w['mechanicDelta']),
    overrideCreditLimit: w['overrideCreditLimit'] == true,
    quoteId: w['quoteId'] as String?,
    paymentAccountId: w['paymentAccountId'] as String?,
    cart: cart,
    items: [
      for (final i in w['items'] as List)
        SaleLineInput(
          productId: i['productId'] as String,
          name: i['name'] as String,
          qty: i['qty'] as int,
          price: money(i['price']),
          partNo: i['partNo'] as String?,
          nameTH: i['nameTH'] as String?,
        ),
    ],
  );

  Future<Map<String, dynamic>> _post(
    Map<String, dynamic> body,
    Map<String, String> headers,
  ) async {
    final res = await api.post('/api/v1/sales', body: body, headers: headers);
    return (res as Map).cast<String, dynamic>();
  }

  /// Exactly the fields `parseCreateSale` reads. `receiptNo`, `shiftId` and
  /// anything naming a tenant or a device are deliberately absent: phase 1
  /// issues every document number server-side (ADR-0007) and the device comes
  /// from the token (ADR-0004), so sending them is at best ignored.
  Map<String, dynamic> _saleBody(
    String saleId,
    SaleInput input, {
    String? receiptNo,
    DateTime? date,
  }) => {
    'id': saleId,
    'receiptNo': ?receiptNo,
    if (date != null) 'date': date.toUtc().toIso8601String(),
    // Money crosses as a two-decimal string — see api_wire.dart.
    'subtotal': wireMoney(input.subtotal),
    'discount': wireMoney(input.discount),
    'total': wireMoney(input.total),
    'paymentMethod': input.paymentMethod,
    'customerId': input.customerId,
    'customerName': input.customerName,
    'mechanicId': input.mechanicId,
    'mechanicName': input.mechanicName,
    'mechanicDelta': input.mechanicDelta == null
        ? null
        : wireMoney(input.mechanicDelta!),
    // The counter's own answer to 'ยืนยันขายเครดิต?', carried — never
    // re-derived from the cached mechanic row. See `SaleInput.overrideCreditLimit`.
    'overrideCreditLimit': input.overrideCreditLimit,
    // #27 (owner, 2026-10-03, option (ข)): the quote this cart was loaded from;
    // `POST /sales` converts it in the bill's own transaction. The outbox
    // `sale.create` payload carries it too, but `/sync/push` does not act on it
    // yet — what a quote conflict should do to a bill already paid offline is an
    // open owner question — so a quote cart sold offline leaves its quote open
    // (and "→ ขาย" still on offer) until that is decided.
    'quoteId': ?input.quoteId,
    // QR accounts (owner 2026-10-10): the account a โอน/QR bill was paid into.
    // Absent otherwise, so every other request is byte-for-byte unchanged. The
    // outbox `sale.create` payload is this same body (contract §3).
    'paymentAccountId': ?input.effectivePaymentAccountId,
    'items': [
      for (var i = 0; i < input.items.length; i++)
        {
          // 1-based and unique: `lineNo` is part of the line's primary key on the
          // server and the order the receipt prints in, and a repeat is a 400.
          'lineNo': i + 1,
          'productId': input.items[i].productId,
          'partNo': input.items[i].partNo,
          'name': input.items[i].name,
          'nameTH': input.items[i].nameTH,
          'qty': input.items[i].qty,
          'price': wireMoney(input.items[i].price),
        },
    ],
  };

  /// Copies the server's answer into the cache. One Drift transaction so a
  /// half-patched cache is impossible — note this wraps only local writes, the
  /// network call is already done.
  Future<SaleRow> _patchFromResponse(
    String saleId,
    SaleInput input,
    Map<String, dynamic> res,
  ) async {
    final sale = SaleRow(
      id: res['id'] as String? ?? saleId,
      // Server's, always (ADR-0007). `checkout_screen.dart` prints this.
      receiptNo: res['receiptNo'] as String,
      // The bill's own three totals are the client's numbers, stored verbatim by
      // the server within its one-satang tolerance (`assertTotals`); only `total`
      // is echoed, so subtotal/discount come back from the input they were sent as.
      subtotal: input.subtotal,
      discount: input.discount,
      total: money(res['total']),
      paymentMethod: input.paymentMethod,
      customerId: input.customerId,
      customerName: input.customerName,
      mechanicId: input.mechanicId,
      mechanicName: input.mechanicName,
      mechanicDelta: input.mechanicDelta,
      // Server's floor(total/10) — never recomputed here, or a rounding
      // difference silently shows the customer a points balance the shop's
      // books disagree with.
      pointsGranted: res['pointsGranted'] as int,
      date: stamp(res['date']),
      voided: false,
      voidedAt: null,
      // The drawer the SERVER filed this bill under (#82) — never the local open
      // shift, which is bound to this device's own cache and would mis-file the
      // bill in the closing report. Null when the bill was rung up with no
      // drawer open, and also null against a server that predates #82; both mean
      // "unknown here", not "work it out".
      shiftId: res['shiftId'] as String?,
      soldOffline: false,
      voidReason: null,
      // The server's when it echoes the field (contract §3), else what was sent.
      paymentAccountId: res.containsKey('paymentAccountId')
          ? res['paymentAccountId'] as String?
          : input.effectivePaymentAccountId,
    );

    // The response's per-line costs, keyed by the `lineNo` `_saleBody` sent.
    //
    // 🔴 The join key is `lineNo`, NOT `productId`. One bill can carry the same
    // product on two lines at different prices — and so at different recorded
    // costs — and a productId join would give both lines whichever cost it read
    // last, quietly falsifying the bill's profit. #22's server review had to fix
    // exactly this shape of bug on the refund path.
    final costByLineNo = <int, double?>{};
    for (final raw in (res['items'] as List? ?? const [])) {
      final line = (raw as Map).cast<String, dynamic>();
      final lineNo = line['lineNo'] as int?;
      if (lineNo != null) costByLineNo[lineNo] = moneyOrNull(line['costAtSale']);
    }

    SaleRow? there;
    await db.transaction(() async {
      await _store.settle(saleId);
      // Another tab got the same answer first, and wrote all of this.
      there = await (db.select(
        db.sales,
      )..where((t) => t.id.equals(sale.id))).getSingleOrNull();
      if (there != null) return;
      await db.into(db.sales).insert(sale);

      // Lines after the header: `SaleItems.saleId` is a real FK.
      await db.batch((b) {
        for (var i = 0; i < input.items.length; i++) {
          final item = input.items[i];
          b.insert(
            db.saleItems,
            SaleItemsCompanion.insert(
              saleId: sale.id,
              productId: item.productId,
              partNo: Value(item.partNo),
              name: item.name,
              nameTH: Value(item.nameTH),
              qty: item.qty,
              price: item.price,
              // The cost the SERVER locked at the moment of sale (#82, ADR-0008),
              // matched on the same 1-based `lineNo` this line was sent under.
              // Still null when the response carries no cost for it — the local
              // `products.cost` is a cache that moves on every weighted-average
              // PO receive, so filling it in from here would invent this bill's
              // profit. `tables.dart` defines null as "estimated, never backfill".
              costAtSale: Value(costByLineNo[i + 1]),
            ),
          );
        }
      });

      // Stock: the server's post-deduction number, not `old - qty`.
      for (final p in (res['products'] as List? ?? const [])) {
        final row = (p as Map).cast<String, dynamic>();
        await (db.update(
          db.products,
        )..where((t) => t.id.equals(row['id'] as String))).write(
          // 🔴 Deliberately NOT `.stamped`. `products.updatedAt` is the cursor
          // `?updatedSince=` (#55) will page from, and this response carries no
          // `updatedAt` of its own. Stamping it with the local clock pushes the
          // cursor PAST server-side changes made in between, which lose rows
          // permanently; leaving it behind at worst re-fetches this row and
          // corrects it. A cursor that over-reads is recoverable, one that
          // skips is not. This contradicts `product_stamp.dart`'s "every product
          // write moves updatedAt" — flagged in #56 as a reviewer decision.
          ProductsCompanion(stock: Value(row['stock'] as int)),
        );
      }

      // Customer: points and spend AS THE SERVER HAS THEM.
      final customerAfter = res['customerAfter'];
      if (customerAfter is Map) await patchCustomerAfter(db, customerAfter);

      // Mechanic: all four running totals as the server has them (#82).
      // `applyMechanic` moves `totalSales`, `totalDiscount` and `totalMarkup`
      // alongside the credit balance, so patching only the balance left the
      // mechanics screen showing three figures frozen at the last Drift-era
      // write. `mechanicCreditBalanceAfter` is kept as the fallback for a server
      // that predates #82 — and where neither field is present the row is left
      // untouched rather than recomputed from the cart.
      final mechanicAfter = res['mechanicAfter'];
      if (mechanicAfter is Map) {
        await patchMechanicAfter(db, mechanicAfter);
      } else {
        final creditAfter = moneyOrNull(res['mechanicCreditBalanceAfter']);
        if (creditAfter != null && input.mechanicId != null) {
          await (db.update(db.mechanics)
                ..where((t) => t.id.equals(input.mechanicId!)))
              .write(MechanicsCompanion(creditBalance: Value(creditAfter)));
        }
      }

      // The สต็อก log, as the SERVER wrote it (#82): its own row id, its own
      // `delta`, `stockAfter` and `type` ('sale' here — a void writes 'void' and
      // a credit note 'return'; they are never collapsed). Without these the log
      // on `products_screen.dart` showed PO receipts and manual adjustments but
      // no sales at all — a visible regression against the Drift build.
      //
      // An absent `movements` leaves the table alone: the rows exist on the
      // server and a read slice will fetch them. Synthesising
      // `{delta, stockAfter}` from the cart is the arithmetic ADR-0010 §3 bans.
      final movements = (res['movements'] as List? ?? const [])
          .map((e) => (e as Map).cast<String, dynamic>())
          .toList();
      if (movements.isNotEmpty) {
        await db.batch((b) {
          for (final mv in movements) {
            b.insert(db.movements, movementRowFromWire(mv));
          }
        });
      }

      // #489: the server's number into the local counter, in this same
      // transaction — else a later offline sale reissues it.
      await docNumberService?.commitServerIssued(sale.receiptNo);

      // #27: the quote as the server left it (`quote` is present only when the
      // body carried a `quoteId`, and null on a replay after the quote was
      // purged). Absent leaves the cached quote alone until the next pull.
      // Read defensively: a throw here would roll back the receipt-number
      // commit above, and a field the reply omits leaves the row alone.
      final quote = res['quote'];
      final quoteId = quote is Map ? quote['id'] : null;
      if (quoteId is String) {
        final status = quote['status'];
        final convertedAt = quote['convertedAt'];
        await (db.update(db.quotes)..where((t) => t.id.equals(quoteId))).write(
          QuotesCompanion(
            status: status is String ? Value(status) : const Value.absent(),
            convertedAt: convertedAt is String
                ? Value(stamp(convertedAt))
                : const Value.absent(),
          ),
        );
      }
    });

    return there ?? sale;
  }

  /// Saves a sale offline when the client is in degraded mode or offline.
  ///
  /// Invariant (ADR-0010 / #84 / Slice 14-c):
  ///  - The local sale row, sale items, product stock decrement, and the `outbox_ops`
  ///    record MUST be written in a single SQLite transaction (`db.transaction`),
  ///    never calling Drift transactional services.
  ///  - The payload in `outbox_ops` carries `overrideCreditLimit` directly from
  ///    `input.overrideCreditLimit` (the counter's answer to the dialog), NEVER
  ///    guessing or re-deriving consent from cached mechanic rows.
  Future<SaleRow> _saveOffline({
    required String saleId,
    required String idempotencyKey,
    required SaleInput input,
    String? shiftId,
  }) async {
    // 1. Pre-validate stock against local products
    final products = await db.select(db.products).get();
    final byId = {for (final p in products) p.id: p};

    final insufficient = <String>[];
    for (final item in input.items) {
      final p = byId[item.productId];
      if (p == null) {
        insufficient.add('${item.name}: ไม่พบในสต็อก');
      } else if (p.stock < item.qty) {
        insufficient.add('${p.name}: สต็อก ${p.stock} แต่ต้องการ ${item.qty}');
      }
    }
    if (insufficient.isNotEmpty) {
      throw PosException(
        'INSUFFICIENT_STOCK',
        'สต็อกไม่พอ:\n${insufficient.join('\n')}',
      );
    }

    final date = DateTime.now();

    // 2. Shift
    final activeShift = await (db.select(db.shifts)
          ..where((t) => t.isActive.equals(true) & t.closedAt.isNull())
          ..limit(1))
        .getSingleOrNull();
    final effectiveShiftId = shiftId ?? activeShift?.id;

    final opId = newUuid();
    final aggregates = [
      'sale:$saleId',
      if (effectiveShiftId != null) 'shift:$effectiveShiftId',
      if (input.customerId != null) 'customer:${input.customerId}',
      if (input.mechanicId != null) 'mechanic:${input.mechanicId}',
    ];

    late final SaleRow sale;
    late final Map<String, dynamic> payload;
    await db.transaction(() async {
      // 3. Document numbering — inside the transaction that writes the bill, so
      // a refused or failed write burns no number (#472, same rule as CN).
      final numbers = docNumberService;
      if (numbers == null) throw const OfflineSeedRequiredException();
      final receiptNo = await numbers.issueOffline(
        docType: 'receipt',
        now: date,
      );

      sale = SaleRow(
        id: saleId,
        receiptNo: receiptNo,
        subtotal: input.subtotal,
        discount: input.discount,
        total: input.total,
        paymentMethod: input.paymentMethod,
        customerId: input.customerId,
        customerName: input.customerName,
        mechanicId: input.mechanicId,
        mechanicName: input.mechanicName,
        mechanicDelta: input.mechanicDelta,
        pointsGranted: pointsFor(input.total),
        date: date,
        voided: false,
        voidedAt: null,
        shiftId: effectiveShiftId,
        soldOffline: true,
        voidReason: null,
        paymentAccountId: input.effectivePaymentAccountId,
      );

      payload = _saleBody(
        saleId,
        input,
        receiptNo: receiptNo,
        date: date,
      );

      await _store.settle(saleId);
      await db.into(db.sales).insert(sale);

      await db.batch((b) {
        for (var i = 0; i < input.items.length; i++) {
          final item = input.items[i];
          b.insert(
            db.saleItems,
            SaleItemsCompanion.insert(
              saleId: sale.id,
              productId: item.productId,
              partNo: Value(item.partNo),
              name: item.name,
              nameTH: Value(item.nameTH),
              qty: item.qty,
              price: item.price,
              costAtSale: const Value(null),
            ),
          );
        }
      });

      // #488: what this write actually applies, for an exact discard.
      final effects = AppliedEffects();

      // Strict stock decrement (never clamp)
      for (final item in input.items) {
        final p = byId[item.productId]!;
        final newStock = p.stock - item.qty;
        if (newStock < 0) {
          throw Exception('Stock underflow on ${p.partNo} — race condition?');
        }
        await (db.update(db.products)..where((t) => t.id.equals(p.id))).write(
          ProductsCompanion(stock: Value(newStock)),
        );
        effects.addStock(p.id, -item.qty);
      }

      if (input.customerId != null) {
        final c = await (db.select(db.customers)
              ..where((t) => t.id.equals(input.customerId!)))
            .getSingleOrNull();
        if (c != null) {
          final spend = c.totalSpend + input.total;
          final points = c.points + pointsFor(input.total);
          await (db.update(db.customers)
                ..where((t) => t.id.equals(input.customerId!)))
              .write(
            CustomersCompanion(
              totalSpend: Value(spend),
              points: Value(points),
            ),
          );
          effects.customer(c.id, c, spend, points);
        }
      }

      if (input.mechanicId != null) {
        final m = await (db.select(db.mechanics)
              ..where((t) => t.id.equals(input.mechanicId!)))
            .getSingleOrNull();
        if (m != null) {
          final isCredit = input.paymentMethod == 'เครดิตช่าง';
          final delta = input.mechanicDelta ?? 0;
          final sales = m.totalSales + input.total;
          final discount = m.totalDiscount + (delta < 0 ? -delta : 0);
          final markup = m.totalMarkup + (delta > 0 ? delta : 0);
          final credit = m.creditBalance + (isCredit ? input.total : 0);
          await (db.update(db.mechanics)
                ..where((t) => t.id.equals(input.mechanicId!)))
              .write(
            MechanicsCompanion(
              totalSales: Value(sales),
              totalDiscount: Value(discount),
              totalMarkup: Value(markup),
              creditBalance: Value(credit),
              updatedAt: Value(DateTime.now()),
            ),
          );
          effects.mechanic(
            m.id,
            m,
            sales: sales,
            discount: discount,
            markup: markup,
            credit: credit,
          );
        }
      }
      await effects.record(db, opId);

      await db.into(db.outboxOps).insert(
            OutboxOpsCompanion.insert(
              opId: opId,
              idempotencyKey: idempotencyKey,
              type: 'sale.create',
              payload: jsonEncode(payload),
              aggregates: jsonEncode(aggregates),
              createdAt: date.toUtc(),
              status: 'pending',
            ),
          );
    });

    final sync = syncService ??
        (syncFacade is SyncService ? syncFacade as SyncService : null);
    if (sync != null) {
      await sync.refreshOutbox();
      if (sync.currentStatus != SyncStatus.degraded) {
        unawaited(sync.push());
      }
    }

    return sale;
  }

  // ── Reads — still Drift ────────────────────────────────────────────────────
  // `GET /sales` and friends belong to the read slice (#55), not this one. They
  // delegate so the screens keep working against the cache unchanged.

  @override
  Future<List<SaleWithItems>> getSales({DateTime? from, DateTime? to}) =>
      drift.getSales(from: from, to: to);

  @override
  Future<List<SaleWithItems>> getSalesByIds(Iterable<String> ids) =>
      drift.getSalesByIds(ids);

  @override
  Future<List<SaleRow>> getMechanicCreditSales(String mechanicId) =>
      drift.getMechanicCreditSales(mechanicId);

  @override
  Stream<List<SaleWithItems>> watchSales() => drift.watchSales();

  @override
  Future<Map<String, int>> getRefundedQty(String saleId) =>
      drift.getRefundedQty(saleId);

  @override
  Future<SaleRow> voidSaleOffline(String saleId, String reason) async {
    final trimmedReason = reason.trim();
    if (trimmedReason.isEmpty) {
      throw const PosException('VOID_REASON_REQUIRED', 'กรุณาระบุเหตุผลในการยกเลิกบิล');
    }

    final sale = await (db.select(db.sales)..where((t) => t.id.equals(saleId)))
        .getSingleOrNull();
    if (sale == null) {
      throw const PosException('SALE_NOT_FOUND', 'ไม่พบบิล');
    }
    if (sale.voided) {
      throw const PosException('SALE_ALREADY_VOIDED', 'บิลนี้ถูกยกเลิกไปแล้ว');
    }

    // 08_PHASE2_SPEC.md §12 / F10: Online bills CANNOT be voided offline.
    if (!sale.soldOffline) {
      throw const PosException(
        'VOID_NEEDS_ONLINE',
        'บิลออนไลน์สามารถยกเลิกได้เมื่อเชื่อมต่ออินเทอร์เน็ตเท่านั้น',
      );
    }

    final refunded = await getRefundedQty(saleId);
    if (refunded.values.any((qty) => qty > 0)) {
      throw const PosException(
        'SALE_HAS_RETURNS',
        'บิลนี้มีการคืนสินค้าแล้ว ไม่สามารถยกเลิกได้',
      );
    }

    final items = await (db.select(db.saleItems)..where((t) => t.saleId.equals(saleId))).get();
    final now = DateTime.now();

    final opId = newUuid();
    final idempotencyKey = newIdempotencyKey('k');
    final aggregates = [
      'sale:$saleId',
      if (sale.shiftId != null) 'shift:${sale.shiftId}',
    ];
    final payload = {
      'saleId': saleId,
      'reason': trimmedReason,
    };

    await db.transaction(() async {
      // 1. Mark sale as voided with reason
      await (db.update(db.sales)..where((t) => t.id.equals(saleId))).write(
        SalesCompanion(
          voided: const Value(true),
          voidedAt: Value(now),
          voidReason: Value(trimmedReason),
        ),
      );

      // #488: what this void actually applies, for an exact discard.
      final effects = AppliedEffects()..voidedSaleId = saleId;

      // 2. Restore stock locally
      for (final item in items) {
        final p = await (db.select(db.products)..where((t) => t.id.equals(item.productId))).getSingleOrNull();
        if (p != null) {
          await (db.update(db.products)..where((t) => t.id.equals(p.id))).write(
            ProductsCompanion(stock: Value(p.stock + item.qty)),
          );
          effects.addStock(p.id, item.qty);
        }
      }

      // 3. Reverse customer spend & points
      if (sale.customerId != null) {
        final c = await (db.select(db.customers)..where((t) => t.id.equals(sale.customerId!))).getSingleOrNull();
        if (c != null) {
          final spend = (c.totalSpend - sale.total).clamp(0.0, double.infinity);
          final points = (c.points - sale.pointsGranted).clamp(0, 999999999);
          await (db.update(db.customers)..where((t) => t.id.equals(sale.customerId!))).write(
            CustomersCompanion(
              totalSpend: Value(spend),
              points: Value(points),
            ),
          );
          effects.customer(c.id, c, spend, points);
        }
      }

      // 4. Reverse mechanic stats
      if (sale.mechanicId != null) {
        final m = await (db.select(db.mechanics)..where((t) => t.id.equals(sale.mechanicId!))).getSingleOrNull();
        if (m != null) {
          final isCredit = sale.paymentMethod == 'เครดิตช่าง';
          final delta = sale.mechanicDelta ?? 0;
          final reverseDiscount = delta < 0 ? -delta : 0.0;
          final reverseMarkup = delta > 0 ? delta : 0.0;
          final discountBase = m.totalDiscount != 0 ? m.totalDiscount : m.totalCredit;
          final sales = (m.totalSales - sale.total).clamp(0.0, double.infinity);
          final discount = (discountBase - reverseDiscount).clamp(0.0, double.infinity);
          final markup = (m.totalMarkup - reverseMarkup).clamp(0.0, double.infinity);
          final credit = (m.creditBalance - (isCredit ? sale.total : 0.0)).clamp(0.0, double.infinity);
          await (db.update(db.mechanics)..where((t) => t.id.equals(sale.mechanicId!))).write(
            MechanicsCompanion(
              totalSales: Value(sales),
              totalDiscount: Value(discount),
              totalMarkup: Value(markup),
              creditBalance: Value(credit),
              updatedAt: Value(now),
            ),
          );
          effects.mechanic(
            m.id,
            m,
            sales: sales,
            discount: discount,
            markup: markup,
            credit: credit,
          );
        }
      }
      await effects.record(db, opId);

      // 5. Insert op into outbox_ops
      await db.into(db.outboxOps).insert(
        OutboxOpsCompanion.insert(
          opId: opId,
          idempotencyKey: idempotencyKey,
          type: 'sale.void_offline',
          payload: jsonEncode(payload),
          aggregates: jsonEncode(aggregates),
          createdAt: now.toUtc(),
          status: 'pending',
        ),
      );
    });

    final sync = syncService ??
        (syncFacade is SyncService ? syncFacade as SyncService : null);
    if (sync != null) {
      await sync.refreshOutbox();
      if (sync.currentStatus != SyncStatus.degraded) {
        unawaited(sync.push());
      }
    }

    return (await (db.select(db.sales)..where((t) => t.id.equals(saleId))).getSingle());
  }
}
