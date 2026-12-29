// ApiMechanicsRepository — write-through cache implementation of MechanicsRepository.
//
// Complies with ADR-0010:
//  • Server is the authority on mechanic credit balances and payment receipts (CP###).
//  • Patches rows directly in Drift without dual-bookkeeping locally.
//  • total_credit is struck (#11, ADR-0010 §6) — legacy alias of total_discount, never written.

import 'dart:convert';

import 'package:drift/drift.dart';

import '../../core/network/api_client.dart';
import '../../core/network/api_exception.dart';
import '../../core/network/server_error_resolver.dart';
import '../../core/network/transport_failure.dart';
import '../../core/utils/ids.dart';
import '../db/database.dart';
import '../storage/token_storage.dart' show TokenStoreUnavailableException;
import '../sync/outbox_ledger_refs.dart';
import '../sync/single_pull.dart';
import '../sync/sync_facade.dart';
import '../sync/sync_service.dart';
import 'api/api_wire.dart';
import 'api/reply_figures.dart';
import 'mechanics_repository.dart';

class ApiMechanicsRepository extends MechanicsRepository {
  final ApiClient apiClient;
  final SyncService? syncService;
  final SyncFacade? syncFacade;

  ApiMechanicsRepository(
    super.db,
    this.apiClient, {
    this.writesToServer = true,
    this.syncService,
    this.syncFacade,
  });

  /// Whether a credit payment is a server write — the `USE_API_WRITES` switch
  /// (`useApi`), the same one that moves sales, returns and shifts.
  final bool writesToServer;

  /// Add-mechanic attempts whose fate is unknown (5xx, lost reply): a retry of
  /// the same body is sent under the same `Idempotency-Key`.
  final PendingWrites _pendingAdds = PendingWrites();

  /// Credit payments whose fate is unknown (5xx, 429, IN_FLIGHT): the same
  /// payment pressed again is sent under the same id + key — and the same body,
  /// kept in [_parkedPaymentBodies], since a key reused with a different body
  /// (its `date`) is a `409 IDEMPOTENCY_KEY_REUSED`, not a replay.
  final PendingWrites _pendingPayments = PendingWrites();
  final Map<String, Map<String, dynamic>> _parkedPaymentBodies = {};

  bool get _isDegraded {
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

  MechanicsCompanion _mechanicToCompanion(Map<String, dynamic> json) {
    final id = json['id'] as String;
    final code = (json['code'] ?? '') as String;
    final name = (json['name'] ?? '') as String;
    final nameTH = (json['nameTH'] ?? json['name_t_h']) as String?;
    final nickname = json['nickname'] as String?;
    final shopName = (json['shopName'] ?? json['shop_name']) as String?;
    final phone = json['phone'] as String?;
    final note = json['note'] as String?;

    final creditLimit = money(json['creditLimit'] ?? json['credit_limit']);
    final creditBalance = money(json['creditBalance'] ?? json['credit_balance']);
    final totalSales = money(json['totalSales'] ?? json['total_sales']);
    final totalDiscount = money(json['totalDiscount'] ?? json['total_discount']);
    final totalMarkup = money(json['totalMarkup'] ?? json['total_markup']);
    final createdAt = (json['createdAt'] ?? json['created_at'] ?? '') as String;

    final updatedAt = stampOrNull(json['updatedAt']);
    final deletedAt = stampOrNull(json['deletedAt']);

    return MechanicsCompanion(
      id: Value(id),
      code: Value(code),
      name: Value(name),
      nameTH: Value(nameTH),
      nickname: Value(nickname),
      shopName: Value(shopName),
      phone: Value(phone),
      note: Value(note),
      creditLimit: Value(creditLimit),
      creditBalance: Value(creditBalance),
      totalSales: Value(totalSales),
      totalDiscount: Value(totalDiscount),
      totalMarkup: Value(totalMarkup),
      createdAt: Value(createdAt),
      updatedAt: Value(updatedAt),
      deletedAt: Value(deletedAt),
    );
  }

  late final SinglePull _pull = SinglePull(db);

  /// See [SinglePull.cutShort].
  bool get pullCutShort => _pull.cutShort;

  /// Brings what changed on the server; a failure is ignored (the cache is used).
  Future<void> syncFromServer({bool forceFull = false}) =>
      _pull.run(() => _pullPages(forceFull), own: forceFull);

  /// After a write whose reply had a figure that was left out ([ReplyFigures]):
  /// the write is done, so a failure is ignored, as in every pull.
  Future<void> _pullNow() => _pull.run(() => _pullPages(false), own: true);

  Future<void> _pullPages(bool forceFull) async {
    // A reset (tenant switch) while this pull is in flight voids its replies.
    final gen = db.cacheGeneration;
    try {
      String? updatedSince;
      String? afterId;

      if (!forceFull) {
        final cursorRow = await (db.select(db.syncCursors)
              ..where((t) => t.entity.equals('mechanics')))
            .getSingleOrNull();

        if (cursorRow?.cursor != null && cursorRow!.cursor!.isNotEmpty) {
          final dt = DateTime.parse(cursorRow.cursor!).toUtc();
          // 08 §15: หน้าแรกของรอบ: updatedSince = cursor − 30 วินาที และไม่ส่ง afterId
          updatedSince = dt.subtract(const Duration(seconds: 30)).toIso8601String();
          afterId = null;
        } else {
          updatedSince = pullStart;
          afterId = null;
        }
      } else {
        updatedSince = pullStart;
        afterId = null;
      }

      // Ledger guard (twin of the 08 §15 stock guard): a mechanic with unsent
      // money-moving work (outbox op or queued credit payment) keeps its local
      // credit balance and running totals — the server has not
      // seen it. The set and the local values are read per page inside the
      // write transaction, so an op queued mid-pull is still protected.
      bool hasMore = true;
      // updatedAt of the earliest protected row served: the saved cursor never
      // passes it, so the row is re-served once its work has been sent.
      String? protectedFloor;

      while (hasMore) {
        final queryParams = <String, dynamic>{
          'limit': 200,
          'updatedSince': updatedSince,
        };
        if (afterId != null) queryParams['afterId'] = afterId;

        final res = await _pull.page(
          gen,
          () => apiClient.getPaginated('/api/v1/mechanics', queryParameters: queryParams),
        );
        final items = res.data;
        final next = res.nextCursor;
        final pageCursor = next?['updatedSince'] as String?;

        if (items.isNotEmpty) {
          if (!await db.writeCacheIfCurrent(gen, () async {
            final guarded = (await ledgerIdsInOutbox(db)).mechanics;
            final companions = <MechanicsCompanion>[];
            for (final item in items) {
              if (item is! Map) continue;
              var comp = _mechanicToCompanion(Map<String, dynamic>.from(item));
              if (guarded.contains(comp.id.value)) {
                protectedFloor = earlierStamp(protectedFloor, item['updatedAt']);
                comp = await _ownFigures(comp);
              }
              companions.add(comp);
            }
            await db.batch((batch) {
              for (final comp in companions) {
                batch.insert(
                  db.mechanics,
                  comp,
                  onConflict: DoUpdate((old) => comp),
                );
              }
            });
            if (pageCursor != null) {
              await savePullCursor(
                db,
                'mechanics',
                earlierStamp(pageCursor, protectedFloor),
                asked: updatedSince!,
              );
            }
          })) {
            return;
          }
        }

        if (items.isEmpty || pageCursor == null) {
          hasMore = false;
        } else {
          updatedSince = pageCursor;
          afterId = next!['afterId'] as String?;
        }
      }
    } catch (e) {
      // Network failure or degraded mode: gracefully ignore and rely on Drift cache
      _pull.failed(gen, e);
    }
  }

  @override
  Future<List<MechanicRow>> getMechanics() async {
    // Queued payments first, so the balances this read brings back include them.
    await flushPendingCreditPayments();
    await syncFromServer();
    return getCached();
  }

  @override
  Future<List<MechanicRow>> getCached() {
    return (db.select(db.mechanics)
          ..where((t) =>
              t.deletedAt.isNull() &
              (t.code.isNull() | t.code.like('import-tombstone%').not())))
        .get();
  }

  @override
  Future<MechanicRow> addMechanic(MechanicsCompanion data) async {
    final body = {
      'name': data.name.present ? data.name.value : '',
      if (data.nameTH.present && data.nameTH.value != null) 'nameTH': data.nameTH.value,
      if (data.nickname.present && data.nickname.value != null) 'nickname': data.nickname.value,
      if (data.shopName.present && data.shopName.value != null) 'shopName': data.shopName.value,
      if (data.phone.present && data.phone.value != null) 'phone': data.phone.value,
      if (data.note.present && data.note.value != null) 'note': data.note.value,
      if (data.creditLimit.present) 'creditLimit': wireMoney(data.creditLimit.value),
    };

    // Same body pressed again while the first attempt's fate is unknown (5xx,
    // lost reply) → same Idempotency-Key, so the server replays the first
    // mechanic instead of creating a second one.
    final attempt = _pendingAdds.of(jsonEncode(body));
    final res = await _thaiErrors(
      () => apiClient.post('/api/v1/mechanics', body: body, headers: attempt.headers),
      onVerdict: () => _pendingAdds.close(attempt),
    );
    if (res is Map) {
      final comp = _mechanicToCompanion(Map<String, dynamic>.from(res));
      // One that is here came with a pull, after this answer was made.
      await db.into(db.mechanics).insert(
            comp,
            onConflict: DoNothing(target: [db.mechanics.id]),
          );
      // Closed only after the local apply: a throw above keeps it parked.
      _pendingAdds.close(attempt);
      return await (db.select(db.mechanics)..where((t) => t.id.equals(comp.id.value))).getSingle();
    }
    throw PosException('UNREADABLE_RESPONSE', ServerErrorResolver.resolve(null));
  }

  /// Runs one mechanic-record write so that no [ApiException] reaches the
  /// screen (api_wire.dart rule 4): a 4xx is the server's verdict
  /// ([onVerdict] runs); a 5xx/429 or a transport failure is not. Every
  /// failure carries a Thai sentence from [ServerErrorResolver].
  Future<T> _thaiErrors<T>(Future<T> Function() send, {void Function()? onVerdict}) async {
    try {
      return await send();
    } on ApiException catch (e) {
      if (isVerdict(e)) {
        onVerdict?.call();
        rethrowServerRefusal(e);
      }
      throw posExceptionFromApi(e);
    } catch (e) {
      if (isTransportFailure(e)) {
        throw PosException('NETWORK_ERROR', ServerErrorResolver.resolve(null));
      }
      rethrow;
    }
  }

  /// The server's row [comp] with the running totals that are here: they count an
  /// op that is not sent yet.
  Future<MechanicsCompanion> _ownFigures(MechanicsCompanion comp) async {
    final local = await (db.select(db.mechanics)
          ..where((t) => t.id.equals(comp.id.value)))
        .getSingleOrNull();
    return local == null
        ? comp
        : comp.copyWith(
            creditBalance: Value(local.creditBalance),
            totalSales: Value(local.totalSales),
            totalDiscount: Value(local.totalDiscount),
            totalMarkup: Value(local.totalMarkup),
          );
  }

  @override
  Future<void> updateMechanic(String id, MechanicsCompanion patch) async {
    final body = <String, dynamic>{};
    if (patch.name.present) body['name'] = patch.name.value;
    if (patch.nameTH.present) body['nameTH'] = patch.nameTH.value;
    if (patch.nickname.present) body['nickname'] = patch.nickname.value;
    if (patch.shopName.present) body['shopName'] = patch.shopName.value;
    if (patch.phone.present) body['phone'] = patch.phone.value;
    if (patch.note.present) body['note'] = patch.note.value;
    if (patch.creditLimit.present) body['creditLimit'] = wireMoney(patch.creditLimit.value);

    final figures = await ReplyFigures.before(db, mechanic: id);
    final res = await _thaiErrors(
      () => apiClient.patch('/api/v1/mechanics/$id', body: body, headers: idempotencyKey()),
    );
    if (res is Map) {
      final comp = _mechanicToCompanion(Map<String, dynamic>.from(res));
      await db.transaction(() async {
        if (!await figures.isNewest(id)) return;
        final guarded = (await ledgerIdsInOutbox(db)).mechanics.contains(id);
        await db.into(db.mechanics).insertOnConflictUpdate(
              guarded ? await _ownFigures(comp) : comp,
            );
      });
      if (figures.withheld) await _pullNow();
      return;
    }
  }

  @override
  Future<void> deleteMechanic(String id) async {
    await _thaiErrors(
      () => apiClient.delete('/api/v1/mechanics/$id', headers: idempotencyKey()),
    );
    await (db.update(db.mechanics)..where((t) => t.id.equals(id))).write(
      MechanicsCompanion(
        deletedAt: Value(DateTime.now()),
      ),
    );
  }

  @override
  Future<CreditPaymentRow> addCreditPayment({
    required String mechanicId,
    required double amount,
    required String paymentMethod,
    String? note,
    bool allowOverpayment = false,
    Object? action,
  }) async {
    if (!writesToServer) {
      return super.addCreditPayment(
        mechanicId: mechanicId,
        amount: amount,
        paymentMethod: paymentMethod,
        note: note,
        allowOverpayment: allowOverpayment,
      );
    }

    if (!await hasOpenShift(db)) {
      throw const PosException('NO_OPEN_SHIFT', noOpenShiftForCreditPayment);
    }

    final mechanic = await (db.select(db.mechanics)..where((t) => t.id.equals(mechanicId))).getSingleOrNull();
    if (mechanic == null) {
      throw const PosException('NOT_FOUND', 'ไม่พบข้อมูลช่าง');
    }

    await migratePendingCreditPayments(db);

    final wireAmt = wireMoney(amount);
    // 🔴 The overpay consent is NOT part of the fingerprint: a retry of a
    // parked payment the clerk now confirms as an overpay (because a pull has
    // since shown the first attempt's effect on the balance) is the SAME
    // payment, and must go out under the same id + key + body.
    final attempt = _pendingPayments.of(jsonEncode([
      mechanicId,
      wireAmt,
      paymentMethod,
      note,
    ]), action: action);
    // Bodies of attempts that were closed or expired are dropped here, so the
    // map holds at most the payments still parked.
    _parkedPaymentBodies.removeWhere((id, _) => !_pendingPayments.isParked(id));
    final parkedBody = _parkedPaymentBodies[attempt.id];

    // The local balance check is for a NEW payment only. A parked one may
    // already be committed, and the balance this device now holds may already
    // include it — checking it again would refuse the retry, and the clerk's
    // overpay consent would then send a second payment.
    if (parkedBody == null) {
      final pendingOps = await (db.select(db.outboxOps)
            ..where((t) =>
                t.type.equals('credit_payment.create') &
                t.status.isNotValue('rejected')))
          .get();
      double queuedTotal = 0.0;
      for (final op in pendingOps) {
        try {
          final payload = jsonDecode(op.payload);
          if (payload is Map<String, dynamic> &&
              payload['mechanicId'] == mechanicId) {
            queuedTotal +=
                double.tryParse(payload['amount']?.toString() ?? '') ?? 0.0;
          }
        } catch (_) {}
      }
      final projectedBalance = mechanic.creditBalance - queuedTotal;

      if (amount > projectedBalance && !allowOverpayment) {
        // Nothing was sent under this attempt: drop it.
        _pendingPayments.close(attempt);
        throw PosException(
          'OVERPAYMENT_NOT_ALLOWED',
          'จำนวนเงินเกินยอดค้างของช่าง กรุณาตรวจจำนวนเงินแล้วลองใหม่',
          {
            'creditBalance': projectedBalance,
            'amount': amount,
          },
        );
      }
    }

    final localId = attempt.id;
    final key = attempt.headers['Idempotency-Key']!;
    final now = DateTime.now();
    final opId = newUuid();
    void closeAttempt() {
      _pendingPayments.close(attempt);
      _parkedPaymentBodies.remove(attempt.id);
    }

    final activeShift = await (db.select(db.shifts)
          ..where((t) => t.isActive.equals(true) & t.closedAt.isNull())
          ..limit(1))
        .getSingleOrNull();

    // A parked attempt keeps its first body — consent flag included — since a
    // key reused with a different body is a 409, not a replay. If that first
    // body lacked the consent and the server never committed it, the server's
    // CREDIT_PAYMENT_EXCEEDS_BALANCE verdict closes the attempt, and the
    // clerk's consent then goes out as a new payment.
    final body = _parkedPaymentBodies[attempt.id] ??= {
      'id': localId,
      'mechanicId': mechanicId,
      'amount': wireAmt,
      'paymentMethod': paymentMethod,
      if (note != null && note.isNotEmpty) 'note': note,
      if (allowOverpayment) 'allowOverpayment': true,
      'date': now.toUtc().toIso8601String(),
    };

    final aggregates = [
      'cp:$localId',
      if (activeShift != null) 'shift:${activeShift.id}' else 'shift',
      'mechanic:$mechanicId',
    ];

    Future<void> queueToOutbox() async {
      await db.into(db.outboxOps).insert(
            OutboxOpsCompanion(
              opId: Value(opId),
              idempotencyKey: Value(key),
              type: const Value('credit_payment.create'),
              payload: Value(jsonEncode(body)),
              aggregates: Value(jsonEncode(aggregates)),
              createdAt: Value(now),
              status: const Value('pending'),
              attempts: const Value(0),
            ),
          );
      final sync = syncService ??
          (syncFacade is SyncService ? syncFacade as SyncService : null);
      await sync?.refreshOutbox();
    }

    if (_isDegraded) {
      await queueToOutbox();
      closeAttempt();
      throw const CreditPaymentQueued();
    }

    final figures = attempt.figures ??=
        await ReplyFigures.before(db, mechanic: mechanicId);
    try {
      final res = await apiClient.post(
        '/api/v1/mechanics/$mechanicId/credit-payments',
        body: body,
        headers: attempt.headers,
      );

      if (res is Map) {
        // Closed only once the local apply has succeeded: if it throws, the
        // attempt stays parked and the next press replays it (same id + key).
        final row =
            await _applyPaymentSuccess(localId, mechanicId, wireAmt, note, res, figures);
        closeAttempt();
        if (figures.withheld) await _pullNow();
        return row;
      }
    } on ApiException catch (e) {
      if (isVerdict(e)) {
        closeAttempt();
        if (e.code == 'NO_OPEN_SHIFT') {
          throw PosException(e.code, noOpenShiftForCreditPayment, e.details);
        }
        rethrowServerRefusal(e);
      }
      // 🔴 08 §5 (owner, 2026-09-27, #452): a 5xx / 429 / 503 IN_FLIGHT is not
      // a verdict — the payment may already be committed — and not a transport
      // failure, so it is never queued. Same as ApiSalesRepository: the link
      // is NOT marked Degraded (that would send the next press to the outbox
      // as "saved locally"), the attempt stays parked (same id + key + body),
      // and the counter reads the converted sentence; the next press re-sends
      // online and the server replays.
      throw posExceptionFromApi(e);
    } catch (e) {
      // 🔴 #409/#413: only a TRANSPORT failure (timeout, dropped socket) may
      // become an offline write. Anything else here — a 2xx whose body is not
      // a payment, say — means the server answered and may have committed;
      // queuing it would create a second credit-payment receipt.
      if (e is PosException) rethrow;
      // 🔴 #token-store-unavailable: the web token store could not be opened on
      // the 401→refresh path (`ApiClient._executeRefresh` reads the refresh
      // token before sending anything, so this throws before any refresh
      // request goes out). The triggering 401 already refused THIS write, so
      // nothing was committed — never queue offline, never mark
      // UNREADABLE_RESPONSE. Rethrow as-is so the screen shows its own Thai
      // sentence.
      if (e is TokenStoreUnavailableException) rethrow;
      if (!isTransportFailure(e)) {
        throw PosException('UNREADABLE_RESPONSE', ServerErrorResolver.resolve(null));
      }
      // A transport failure: queued under the SAME id + key (08 §5).
      final sync = syncService ??
          (syncFacade is SyncService ? syncFacade as SyncService : null);
      sync?.recordNonVerdictWrite();
      await queueToOutbox();
      closeAttempt();
      throw const CreditPaymentQueued();
    }

    // A 2xx that is not a payment: the server answered and may have
    // committed, so it is neither queued (that would be a second payment) nor
    // reported as "saved locally" — nothing was. The attempt stays parked, so
    // the next press replays it under the same id + key.
    throw unreadableResponse();
  }

  Future<CreditPaymentRow> _applyPaymentSuccess(
    String id,
    String mechanicId,
    String wireAmount,
    String? note,
    Map res, [
    ReplyFigures? figures,
  ]) async {
    final resMap = Map<String, dynamic>.from(res);
    final serverId = (resMap['id'] ?? id) as String;
    final receiptNo = (resMap['receiptNo'] ?? resMap['receipt_no'] ?? '') as String;
    final paymentDate = stampOrNull(resMap['date']) ?? DateTime.now();
    final creditBalanceAfter = moneyOrNull(resMap['mechanicCreditBalanceAfter'] ??
        resMap['mechanic_credit_balance_after'] ??
        resMap['balanceAfter']);

    final paymentRow = CreditPaymentRow(
      id: serverId,
      receiptNo: receiptNo,
      mechanicId: mechanicId,
      amount: money(wireAmount),
      date: paymentDate,
      note: note,
    );

    await db.transaction(() async {
      await db.into(db.creditPayments).insertOnConflictUpdate(paymentRow);
      if (creditBalanceAfter != null &&
          (figures == null || await figures.isNewest(mechanicId))) {
        await (db.update(db.mechanics)..where((t) => t.id.equals(mechanicId))).write(
          MechanicsCompanion(
            creditBalance: Value(creditBalanceAfter),
          ),
        );
      }
      final ops = await (db.select(db.outboxOps)
            ..where((t) => t.type.equals('credit_payment.create')))
          .get();
      for (final op in ops) {
        try {
          final p = jsonDecode(op.payload);
          if (op.opId == id || (p is Map && p['id'] == id)) {
            await (db.delete(db.outboxOps)..where((t) => t.opId.equals(op.opId))).go();
          }
        } catch (_) {}
      }
      await (db.delete(db.pendingCreditPayments)..where((t) => t.id.equals(id))).go();
    });

    final sync = syncService ??
        (syncFacade is SyncService ? syncFacade as SyncService : null);
    await sync?.refreshOutbox();

    return paymentRow;
  }

  @override
  Future<void> flushPendingCreditPayments() async {
    if (!writesToServer) return;

    await migratePendingCreditPayments(db);

    final sync = syncService ??
        (syncFacade is SyncService ? syncFacade as SyncService : null);
    if (sync != null) {
      // Not with nothing to send: a push ends by pulling everything, a week of
      // bills with it, and this runs on every opening of the sell screen.
      if (await sync.hasSendableOps()) await sync.push();
      return;
    }

    final pendingOps = await (db.select(db.outboxOps)
          ..where((t) =>
              t.type.equals('credit_payment.create') &
              t.status.equals('pending'))
          ..orderBy([(t) => OrderingTerm.asc(t.createdAt)]))
        .get();

    for (final op in pendingOps) {
      try {
        final payload = jsonDecode(op.payload) as Map<String, dynamic>;
        final mechanicId = payload['mechanicId'] as String;

        final res = await apiClient.post(
          '/api/v1/mechanics/$mechanicId/credit-payments',
          body: payload,
          headers: {'Idempotency-Key': op.idempotencyKey},
        );

        if (res is Map) {
          await _applyPaymentSuccess(
            payload['id'] as String? ?? op.opId,
            mechanicId,
            payload['amount'].toString(),
            payload['note'] as String?,
            res,
          );
        }
      } on ApiException catch (e) {
        if (e.statusCode == 401) {
          break;
        }
        if (isVerdict(e)) {
          await (db.update(db.outboxOps)..where((t) => t.opId.equals(op.opId)))
              .write(
            OutboxOpsCompanion(
              status: const Value('rejected'),
              attempts: const Value(0),
              lastCode: Value(e.code),
              lastMessage: Value(e.thaiMessage),
            ),
          );
        }
        break;
      } catch (_) {
        break;
      }
    }
  }
}
