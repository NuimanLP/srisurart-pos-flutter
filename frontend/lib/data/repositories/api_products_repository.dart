// ApiProductsRepository — write-through cache implementation of ProductsRepository.
//
// Complies with ADR-0010:
//  • PostgreSQL is the source of truth; Drift acts as local write-through cache.
//  • NEVER calls Drift transactional services (no local clamping in adjustStock).
//  • Incremental sync uses ?updatedSince= cursor; soft-deletions tracked via deletedAt.
//  • When offline, transparently falls back to local Drift database.

import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;

import 'package:drift/drift.dart';

import '../../core/network/api_client.dart';
import '../../core/network/api_exception.dart';
import '../../core/network/server_error_resolver.dart';
import '../../core/network/transport_failure.dart';
import '../../core/utils/product_image.dart';
import '../../domain/models/ai_product_suggestion.dart';
import '../db/database.dart';
import '../services/tenant_cache_guard.dart';
import '../sync/outbox_ledger_refs.dart' show earlierStamp;
import '../sync/outbox_product_refs.dart';
import '../sync/single_pull.dart';
import 'api/api_wire.dart';
import 'api/reply_figures.dart';
import 'movements_repository.dart';
import 'products_repository.dart';

class ApiProductsRepository extends ProductsRepository {
  final ApiClient apiClient;

  ApiProductsRepository(super.db, this.apiClient);

  /// Stock adjustments whose fate is unknown (5xx, 429, IN_FLIGHT, lost
  /// reply): the body is a DELTA, so the same adjustment pressed again must go
  /// out under the same `Idempotency-Key` — see [PendingWrites].
  final PendingWrites _pendingAdjusts = PendingWrites();

  /// New products whose create got no verdict: the same body pressed again
  /// is sent under the same `Idempotency-Key` (fingerprint = the body).
  final PendingWrites _pendingAdds = PendingWrites();

  /// Part numbers (lower-cased) whose create was sent and got no verdict
  /// (5xx, 429, lost reply). An EDITED retry is a new body = a new key, so
  /// if the first one committed the server answers 409 DUPLICATE_PART_NO —
  /// for one of these that most likely means our own earlier create landed
  /// (cf. `_receiveFateUnknown` in the PO repository). In memory only.
  final Set<String> _addFateUnknown = {};

  // agent ร่าง — new, awaiting owner approval (PR #829).
  static const String addMayHaveSavedMessage =
      'สินค้านี้อาจถูกบันทึกไปแล้วจากครั้งก่อน — ตรวจสอบและแก้ไขในรายการสินค้า';

  /// Picture uploads / removals whose fate is unknown: the same picture pressed
  /// again goes out under the same `Idempotency-Key`. Fingerprint
  /// `<productId>|put|<sha256>` or `<productId>|delete`; a different edit of
  /// the same product supersedes the older parked one (08 §5).
  final PendingWrites _pendingImages = PendingWrites();

  // agent ร่าง — the server's OWNER_ONLY sentence names payment accounts.
  static const String imageOwnerOnlyMessage =
      'เฉพาะเจ้าของร้านเท่านั้นที่เปลี่ยนรูปสินค้าได้';

  /// Converts API JSON representation to a Drift [ProductsCompanion].
  ProductsCompanion _productToCompanion(Map<String, dynamic> json) {
    final id = json['id'] as String;
    final partNo = (json['partNo'] ?? json['part_no'] ?? '') as String;
    final name = (json['name'] ?? '') as String;
    final nameTH = (json['nameTH'] ?? json['name_t_h'] ?? json['nameTh'] ?? '') as String;
    final category = (json['category'] ?? '') as String;
    final brand = (json['brand'] ?? '') as String;
    final price = money(json['price']);
    final cost = money(json['cost']);
    final stock = (json['stock'] as num?)?.toInt() ?? 0;
    final minStock = (json['minStock'] ?? json['min_stock'] as num?)?.toInt() ?? 0;
    final compat = json['compat'] as String?;
    final zone = json['zone'] as String?;

    final updatedAt = stampOrNull(json['updatedAt']);
    final deletedAt = stampOrNull(json['deletedAt']);

    return ProductsCompanion(
      id: Value(id),
      partNo: Value(partNo),
      name: Value(name),
      nameTH: Value(nameTH),
      category: Value(category),
      brand: Value(brand),
      price: Value(price),
      cost: Value(cost),
      stock: Value(stock),
      minStock: Value(minStock),
      compat: Value(compat),
      zone: Value(zone),
      updatedAt: Value(updatedAt),
      deletedAt: Value(deletedAt),
      // Absent from the reply (a server from before product images) → the
      // row keeps its key; an explicit null clears it.
      imageKey: json.containsKey('imageKey')
          ? Value(json['imageKey'] as String?)
          : const Value.absent(),
    );
  }

  /// Write-through sync: pulls updates from server and patches Drift.
  /// Uses server `meta.nextCursor` stored in `sync_cursors` with 30s rewind window
  /// and protects local stock of products with pending outbox operations (#212, 08 §15).
  /// A failure is ignored (the cache is used) unless [throwOnFailure]: that caller
  /// must know what the server has now, so it never shares a running pull either.
  Future<void> syncFromServer({
    bool forceFull = false,
    bool throwOnFailure = false,
  }) => _pull.run(
    () => _pullPages(forceFull, throwOnFailure),
    own: forceFull || throwOnFailure,
  );

  late final SinglePull _pull = SinglePull(db);

  /// See [SinglePull.cutShort].
  bool get pullCutShort => _pull.cutShort;

  @override
  bool get upToDate => _pull.whole;

  @override
  Stream<void> get caughtUp => _pull.caughtUp;

  /// After a write whose reply had a figure that was left out ([ReplyFigures]):
  /// the write is done, so a failure is ignored, as in every pull.
  Future<void> _pullNow() => _pull.run(() => _pullPages(false, false), own: true);

  Future<void> _pullPages(bool forceFull, bool throwOnFailure) async {
    // A reset (tenant switch) while this pull is in flight voids its replies.
    final gen = db.cacheGeneration;
    try {
      String? updatedSince;
      String? afterId;

      if (!forceFull) {
        final cursorRow = await (db.select(db.syncCursors)
              ..where((t) => t.entity.equals('products')))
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

      bool hasMore = true;
      String? protectedFloor;

      while (hasMore) {
        final queryParams = <String, dynamic>{
          'limit': 200,
          'updatedSince': updatedSince,
        };
        if (afterId != null) queryParams['afterId'] = afterId;

        final res = await _pull.page(
          gen,
          () => apiClient.getPaginated('/api/v1/products', queryParameters: queryParams),
        );
        final items = res.data;
        final next = res.nextCursor;
        final pageCursor = next?['updatedSince'] as String?;

        if (items.isNotEmpty) {
          if (!await db.writeCacheIfCurrent(gen, () async {
            // 08 §15: the stock of a product with an unsent op is this till's. The
            // server's is not lost: the row stays as old as it was and the cursor
            // before it, so the pull after that op reads it again. Asked with the
            // page in hand, for ops come and go while it is on its way.
            final guarded = await productIdsInOutbox(db);
            final companions = <ProductsCompanion>[];
            for (final item in items) {
              if (item is! Map) continue;
              var comp = _productToCompanion(Map<String, dynamic>.from(item));
              if (guarded.contains(comp.id.value)) {
                final local = await (db.select(db.products)
                      ..where((t) => t.id.equals(comp.id.value)))
                    .getSingleOrNull();
                // Drift keeps whole seconds.
                if (local != null &&
                    comp.updatedAt.value?.copyWith(
                          millisecond: 0,
                          microsecond: 0,
                        ) !=
                        local.updatedAt) {
                  protectedFloor = earlierStamp(
                    protectedFloor,
                    item['updatedAt'],
                  );
                }
                comp = _ownStock(comp, local);
              }
              companions.add(comp);
            }
            await db.batch((batch) {
              for (final comp in companions) {
                batch.insert(
                  db.products,
                  comp,
                  onConflict: DoUpdate((old) => comp),
                );
              }
            });
            if (pageCursor != null) {
              await savePullCursor(
                db,
                'products',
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
      if (throwOnFailure) rethrow;
    }
  }

  @override
  Future<List<ProductRow>> getAll() async {
    await syncFromServer();
    return _localAll();
  }

  @override
  Future<List<ProductRow>?> getCached() => _localAll();

  /// [getAll], but a failed pull is an error, never a silent stale cache —
  /// stocktake deltas are taken against this (stocktake_view.dart).
  @override
  Future<List<ProductRow>> getAllFresh() async {
    try {
      await syncFromServer(throwOnFailure: true);
    } on ApiException catch (e) {
      throw posExceptionFromApi(e);
    } catch (e) {
      if (isTransportFailure(e)) {
        throw PosException('NETWORK_ERROR', ServerErrorResolver.resolve(null));
      }
      rethrow;
    }
    return _localAll();
  }

  Future<List<ProductRow>> _localAll() async {
    final rows = await (db.select(db.products)
          ..where((t) =>
              t.deletedAt.isNull() &
              (t.brand.isNull() | t.brand.equals('import-tombstone').not())))
        .get();
    return rows.map((r) => r.category.isNotEmpty ? r : r.copyWith(category: r.zone ?? 'เครื่องยนต์')).toList();
  }

  @override
  Stream<List<ProductRow>> watchAll() {
    return (db.select(db.products)
          ..where((t) =>
              t.deletedAt.isNull() &
              (t.brand.isNull() | t.brand.equals('import-tombstone').not())))
        .watch()
        .map((rows) => rows
            .map((r) => r.category.isNotEmpty
                ? r
                : r.copyWith(category: r.zone ?? 'เครื่องยนต์'))
            .toList());
  }

  @override
  Future<ProductRow?> getById(String id) async {
    final local = await (db.select(db.products)
          ..where((t) =>
              t.id.equals(id) &
              t.deletedAt.isNull() &
              (t.brand.isNull() | t.brand.equals('import-tombstone').not())))
        .getSingleOrNull();
    if (local != null) return local;

    final gen = db.cacheGeneration;
    try {
      final res = await apiClient.get('/api/v1/products/$id');
      if (res is Map) {
        final comp = _productToCompanion(Map<String, dynamic>.from(res));
        // A reply from before a tenant switch is the old shop's row.
        if (!await db.writeCacheIfCurrent(
            gen, () => db.into(db.products).insertOnConflictUpdate(comp))) {
          return null;
        }
        return await (db.select(db.products)
              ..where((t) =>
                  t.id.equals(id) &
                  t.deletedAt.isNull() &
                  (t.brand.isNull() | t.brand.equals('import-tombstone').not())))
            .getSingleOrNull();
      }
    } catch (_) {}

    return null;
  }

  @override
  Future<ProductRow?> add(ProductsCompanion data) async {
    final partNo = (data.partNo.present ? data.partNo.value : '').trim();
    if (partNo.isEmpty) return null;

    final body = {
      'partNo': partNo,
      'name': data.name.present ? data.name.value : '',
      'nameTH': data.nameTH.present ? data.nameTH.value : '',
      'category': data.category.present ? data.category.value : '',
      'brand': data.brand.present ? data.brand.value : '',
      'price': data.price.present ? wireMoney(data.price.value) : '0.00',
      'cost': data.cost.present ? wireMoney(data.cost.value) : '0.00',
      'stock': data.stock.present ? data.stock.value : 0,
      'minStock': data.minStock.present ? data.minStock.value : 0,
      if (data.compat.present && data.compat.value != null) 'compat': data.compat.value,
    };

    // Same form pressed again after a lost reply (5xx / 429 / timeout) goes
    // out under the same key: the server replays the first create instead of
    // a 409 DUPLICATE_PART_NO for a product the owner never saw saved.
    final attempt = _pendingAdds.of(jsonEncode(body));
    final partKey = partNo.toLowerCase();
    final Object? res;
    try {
      res = await apiClient.post('/api/v1/products', body: body, headers: attempt.headers);
    } on ApiException catch (e) {
      _pendingAdds.closeIfVerdict(attempt, e);
      if (!isVerdict(e)) {
        _addFateUnknown.add(partKey);
      } else if (e.code == 'DUPLICATE_PART_NO' && _addFateUnknown.remove(partKey)) {
        // Most likely our own earlier create: bring it into the list (a
        // best-effort pull, failures swallowed) and say so, instead of
        // "already exists" while the server keeps the first values.
        await syncFromServer();
        throw const PosException('ADD_MAY_HAVE_SAVED', addMayHaveSavedMessage);
      }
      throw posExceptionFromApi(e);
    } catch (e) {
      if (isTransportFailure(e)) _addFateUnknown.add(partKey);
      rethrow;
    }
    if (res is Map) {
      final comp = _productToCompanion(Map<String, dynamic>.from(res));
      // One that is here came with a pull, after this answer was made.
      await db.into(db.products).insert(
            comp,
            onConflict: DoNothing(target: [db.products.id]),
          );
      final row = await (db.select(db.products)..where((t) => t.id.equals(comp.id.value))).getSingle();
      _pendingAdds.close(attempt);
      _addFateUnknown.remove(partKey);
      return row;
    }
    throw unreadableResponse();
  }

  /// The server's row [comp] with the stock of [local], which counts an op that
  /// is not sent yet. It stays as old as it was, so that the pull after that op
  /// reads the server's.
  ProductsCompanion _ownStock(ProductsCompanion comp, ProductRow? local) =>
      local == null
          ? comp
          : comp.copyWith(
              stock: Value(local.stock),
              updatedAt: Value(local.updatedAt),
            );

  @override
  Future<bool> update(String id, ProductsCompanion patch) async {
    final body = <String, dynamic>{};
    if (patch.partNo.present) body['partNo'] = patch.partNo.value.trim();
    if (patch.name.present) body['name'] = patch.name.value;
    if (patch.nameTH.present) body['nameTH'] = patch.nameTH.value;
    if (patch.category.present) body['category'] = patch.category.value;
    if (patch.brand.present) body['brand'] = patch.brand.value;
    if (patch.price.present) body['price'] = wireMoney(patch.price.value);
    if (patch.cost.present) body['cost'] = wireMoney(patch.cost.value);
    if (patch.minStock.present) body['minStock'] = patch.minStock.value;
    if (patch.compat.present) body['compat'] = patch.compat.value;

    final figures = await ReplyFigures.before(db, products: [id]);
    final res = await rethrowCounterError(() => apiClient.patch('/api/v1/products/$id', body: body, headers: idempotencyKey()));
    if (res is Map) {
      final comp = _productToCompanion(Map<String, dynamic>.from(res));
      await db.transaction(() async {
        if (!await figures.isNewest(id)) return;
        final local = (await productIdsInOutbox(db)).contains(id)
            ? await (db.select(db.products)..where((t) => t.id.equals(id)))
                .getSingleOrNull()
            : null;
        await db.into(db.products).insertOnConflictUpdate(_ownStock(comp, local));
      });
      if (figures.withheld) await _pullNow();
      return true;
    }
    return true;
  }

  @override
  Future<void> delete(String id) async {
    // rethrowThai: a refusal reaches the screen as its Thai sentence, never as
    // an ApiException (CLAUDE.md client write path).
    await rethrowThai(
      () => apiClient.delete('/api/v1/products/$id', headers: idempotencyKey()),
    );
    // ADR-0010: soft-delete locally by setting deletedAt WITHOUT stamping client clock on updatedAt
    await (db.update(db.products)..where((t) => t.id.equals(id))).write(
      ProductsCompanion(
        deletedAt: Value(DateTime.now()),
      ),
    );
  }

  @override
  Future<void> adjustStock(
    String productId,
    int delta,
    String type,
    String? note, {
    Object? action,
  }) async {
    final p = await (db.select(db.products)..where((t) => t.id.equals(productId))).getSingleOrNull();
    if (p == null) return;

    final body = <String, dynamic>{
      'delta': delta,
      'type': type,
    };
    if (note != null) body['note'] = note;

    final attempt = _pendingAdjusts.of(
      jsonEncode([productId, delta, type, note]),
      action: action,
    );
    final figures = attempt.figures ??=
        await ReplyFigures.before(db, products: [productId]);
    final Object? res;
    try {
      res = await apiClient.post(
        '/api/v1/products/$productId/adjust-stock',
        body: body,
        headers: attempt.headers,
      );
    } on ApiException catch (e) {
      // Only a 4xx closes it; a 5xx / 429 / IN_FLIGHT — like a transport
      // failure — leaves it parked, since the delta may already be applied.
      _pendingAdjusts.closeIfVerdict(attempt, e);
      throw posExceptionFromApi(e);
    } catch (e) {
      // No offline queue for a stock adjustment: a transport failure stays
      // parked and reaches the screen as the Thai network sentence.
      if (isTransportFailure(e)) {
        throw PosException('NETWORK_ERROR', ServerErrorResolver.resolve(null));
      }
      rethrow;
    }
    // A 2xx that is not an adjustment: the server answered and may have
    // applied the delta — parked, never a silent success.
    if (res is! Map) throw unreadableResponse();
    final resMap = Map<String, dynamic>.from(res);
    final stockAfter = (resMap['stockAfter'] as num?)?.toInt() ?? (p.stock + delta);
    // Patch row directly without client clock stamping on updatedAt (ADR-0010 §5)
    await db.transaction(() async {
      if (!await figures.isNewest(productId)) return;
      await (db.update(db.products)..where((t) => t.id.equals(productId))).write(
        ProductsCompanion(
          stock: Value(stockAfter),
        ),
      );
    });

    final mv = resMap['movement'];
    if (mv is Map<String, dynamic>) {
      await db.into(db.movements).insertOnConflictUpdate(movementRowFromWire(mv));
    } else {
      await MovementsRepository(db).addMovement(
        productId: productId,
        partNo: p.partNo,
        name: p.name,
        delta: delta,
        type: type,
        note: note,
        stockAfter: stockAfter,
      );
    }
    // Closed only after the local apply: if it throws, the next press replays.
    _pendingAdjusts.close(attempt);
    if (figures.withheld) await _pullNow();
  }

  /// URLs for this shop's pictures: the tenant the local cache belongs to
  /// (app_meta `tenant_id`, written at login by [TenantCacheGuard] — API build
  /// only) and the API origin. Null when no tenant is known: no pictures.
  @override
  Future<ProductImageUrls?> getImageUrls() async {
    final row = await (db.select(db.appMeta)
          ..where((t) => t.key.equals(TenantCacheGuard.tenantKey)))
        .getSingleOrNull();
    final tenantId = row?.value;
    if (tenantId == null || tenantId.isEmpty) return null;
    return ProductImageUrls(baseUrl: apiClient.baseUrl, tenantId: tenantId);
  }

  /// `PUT /products/:id/image` with the raw JPEG (contract §3).
  @override
  Future<void> setImage(String productId, Uint8List jpeg) => _imageWrite(
        productId,
        '$productId|put|${sha256.convert(jpeg)}',
        (headers) => apiClient.sendBytes(
          'PUT',
          '/api/v1/products/$productId/image',
          jpeg,
          contentType: 'image/jpeg',
          headers: headers,
        ),
      );

  /// `DELETE /products/:id/image` (contract §3).
  @override
  Future<void> removeImage(String productId) => _imageWrite(
        productId,
        '$productId|delete',
        (headers) => apiClient.delete(
          '/api/v1/products/$productId/image',
          headers: headers,
        ),
      );

  /// `GET /ai/status` (02 §3.2.1). An older server (404), an unreachable one
  /// or any other failure reads as off.
  @override
  Future<bool> isAiSuggestionEnabled() async {
    try {
      final res = await apiClient.get('/api/v1/ai/status');
      return res is Map && res['productSuggestions'] == true;
    } catch (_) {
      return false;
    }
  }

  /// `POST /ai/product-suggestions` (02 §3.2.1): one photo as its raw bytes,
  /// several as JSON. Writes nothing, so no `Idempotency-Key`, no
  /// [PendingWrites], no outbox. Every failure is a Thai [PosException]; a 5xx
  /// that is not the api's own (a proxy's HTML) and an unreadable answer read
  /// as `AI_UNAVAILABLE`.
  @override
  Future<AiProductSuggestion> suggestFromPhotos(
    List<Uint8List> jpegs, {
    Future<void>? abort,
  }) async {
    PosException refused(String code) =>
        PosException(code, ServerErrorResolver.resolve(code));
    Future<dynamic> send(List<int> body, String contentType) =>
        apiClient.sendBytes(
          'POST',
          '/api/v1/ai/product-suggestions',
          body,
          contentType: contentType,
          timeout: aiSuggestionTimeout,
          abort: abort,
        );
    Future<dynamic> sendFirst() => send(jpegs.first, 'image/jpeg');
    Future<dynamic> sendAll() async {
      final body = utf8.encode(
        jsonEncode({
          'photos': [for (final jpeg in jpegs) base64Encode(jpeg)],
        }),
      );
      try {
        return await send(body, 'application/json');
      } on ApiException catch (e) {
        // A server that takes one raw photo only (or a body over its limit).
        if (const {400, 413, 415}.contains(e.statusCode)) return sendFirst();
        rethrow;
      }
    }

    final Object? res;
    try {
      res = await (jpegs.length == 1 ? sendFirst() : sendAll());
    } on ApiException catch (e) {
      if (e.statusCode >= 500 &&
          e.code != 'IMAGE_BUSY' &&
          !e.code.startsWith('AI_')) {
        throw refused('AI_UNAVAILABLE');
      }
      throw posExceptionFromApi(e, keepServerTextOn5xx: true);
    } on ApiTimeoutException {
      throw refused('AI_TIMEOUT');
    } catch (e) {
      if (isTransportFailure(e)) {
        throw PosException('NETWORK_ERROR', ServerErrorResolver.resolve(null));
      }
      rethrow;
    }
    try {
      return AiProductSuggestion.fromJson(res as Map<String, dynamic>);
    } catch (_) {
      throw refused('AI_UNAVAILABLE');
    }
  }

  /// The contract's client timeout: above the server's own 25 s, which counts
  /// its queues too.
  static const aiSuggestionTimeout = Duration(seconds: 30);

  /// Online only, like a settings write: a 4xx closes the attempt and reaches
  /// the screen in Thai; a 5xx / 429 / lost reply leaves it parked (same key on
  /// the next press) and shows the connection sentence. Only the reply's
  /// `imageKey` is written to Drift — the rest of the row (stock above all,
  /// which may carry unsent local sales) is the pull's business.
  Future<void> _imageWrite(
    String productId,
    String fingerprint,
    Future<dynamic> Function(Map<String, String> headers) send,
  ) async {
    _pendingImages.closeWhere(
      (f) => f.startsWith('$productId|') && f != fingerprint,
    );
    final attempt = _pendingImages.of(fingerprint);
    final Object? res;
    try {
      res = await send(attempt.headers);
    } on ApiException catch (e) {
      _pendingImages.closeIfVerdict(attempt, e);
      if (e.code == 'OWNER_ONLY') {
        throw PosException(e.code, imageOwnerOnlyMessage, e.details);
      }
      throw posExceptionFromApi(e);
    } catch (e) {
      if (isTransportFailure(e)) {
        throw PosException('NETWORK_ERROR', ServerErrorResolver.resolve(null));
      }
      rethrow;
    }
    if (res is! Map || !res.containsKey('imageKey')) throw unreadableResponse();
    final key = res['imageKey'];
    if (key != null && key is! String) throw unreadableResponse();
    await (db.update(db.products)..where((t) => t.id.equals(productId)))
        .write(ProductsCompanion(imageKey: Value(key as String?)));
    // Closed only after the local apply: if it throws, the next press replays.
    _pendingImages.close(attempt);
  }

  /// Goes up with each category this till added or deleted on the server.
  int _categoryWrites = 0;

  @override
  Future<List<String>> getCategories() async {
    final gen = db.cacheGeneration;
    final writes = _categoryWrites;
    try {
      // The whole list, in its order; one unreadable name: none of it is used.
      final res = await apiClient.get('/api/v1/categories') as List;
      final names = [
        for (final item in res) (item is Map ? item['name'] : item) as String,
      ];
      // A reply from before a tenant switch is the old shop's list, and one asked
      // for before a write of this till may not know of it.
      var current = false;
      if (names.isNotEmpty) {
        await db.writeCacheIfCurrent(gen, () async {
          if (writes != _categoryWrites) return;
          for (final (i, name) in names.indexed) {
            await db.into(db.categories).insert(
                  CategoriesCompanion.insert(name: name, position: i),
                  onConflict: DoUpdate(
                      (old) => CategoriesCompanion(position: Value(i))),
                );
          }
          // Deleted on another till.
          await (db.delete(db.categories)..where((t) => t.name.isNotIn(names))).go();
          current = true;
        });
      }
      if (current) return names;
    } catch (_) {}

    return super.getCategories();
  }

  @override
  Future<void> addCategory(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;

    await rethrowCounterError(() => apiClient.post('/api/v1/categories', body: {'name': trimmed}, headers: idempotencyKey()));
    _categoryWrites++;
    final count = await (db.select(db.categories)).get().then((l) => l.length);
    await db.into(db.categories).insert(
          CategoriesCompanion.insert(name: trimmed, position: count),
          onConflict: DoUpdate((old) => CategoriesCompanion(position: Value(count))),
        );
  }

  @override
  Future<void> deleteCategory(String name) async {
    await rethrowCounterError(() => apiClient.delete('/api/v1/categories/$name', headers: idempotencyKey()));
    _categoryWrites++;
    await (db.delete(db.categories)..where((t) => t.name.equals(name))).go();
  }
}
