// BillHistorySync — copies the shop's bills and credit notes from the server
// into this device's cache (API build).
//
// Every report, the VAT report and the returns search read Drift, and Drift held
// only what THIS browser had sold: a new or cleared device showed 4 bills of the
// day's 485, without a word.
//
// 🔴 It writes bill history and nothing else — `sales`, `sale_items`, `returns`,
// `return_items`. Stock, customer and mechanic totals, drawer entries and
// document counters are never derived from it; each has its own pull.
//
// 🔴 It only ADDS. A bill or note that is on this device keeps every value it has,
// so unsent work cannot be lost and no bill counts twice (one id, one row). The
// one thing a recorded bill can still do on the server is become voided, so that
// is the one change taken over, and never undone: a page read just before a void
// here must not revive the bill. Left out:
//  • a bill that `outbox_ops` still names keeps its local state ([idsInOutbox]);
//  • a bill whose answer was lost (`UnclearSaleStore`) is not written until that
//    is settled: "it is in the cache" is how the sell screen settles one.
//
// The endpoints filter by a bill's `date`, not by when it changed:
//  • backfill — the whole history once per device, newest first. The oldest date
//    reached is saved with each page, so a closed tab resumes there.
//  • refresh — every later run re-reads from [overlap] before the newest date
//    known. An older bill can only change by a credit note (the server voids by
//    hand only within the open shift), and a note is found by its OWN, new date:
//    its bill is then read again by id.
//  • check — a row that came late lies outside that window, so each run ends by
//    comparing the server's number of rows with the number here ([_gap]). Fewer
//    here: the backfill is done over, once. Still not equal, or more here (the
//    shop's data was replaced by an import from another device): not [upToDate].
// Limits: a late offline void of an older bill, or an import that leaves exactly
// as many rows as before, does not change a count and is not seen.

import 'dart:async';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';

import '../../core/network/api_client.dart';
import '../../core/network/api_exception.dart';
import '../../domain/models/aggregates.dart';
import '../db/database.dart';
import '../repositories/api/unclear_sale_store.dart';
import '../repositories/bills_repository.dart' show billFromWire, noteFromWire;
import 'outbox_ledger_refs.dart';

class BillHistorySync {
  BillHistorySync(
    this.db,
    this.api, {
    this.pace = const Duration(milliseconds: 250),
    this.goodFor = const Duration(minutes: 1),
  });

  final AppDatabase db;
  final ApiClient api;

  /// Between two pages: at most 240 a minute. The API allows 300 a minute for
  /// each route PER SHOP, all its devices together, so two devices on their first
  /// run can meet a 429: the run then stops and is tried again.
  final Duration pace;

  /// How long a run that ended well is good enough for the next caller: one
  /// costs up to 20 requests at a busy shop, of the same 300 a minute.
  final Duration goodFor;
  DateTime? _endedWell;

  /// The server's largest page.
  static const pageSize = 200;

  static const overlap = Duration(days: 7);

  // `sync_cursors` entities, so every cache reset clears them with the bills.
  /// The newest date read; everything before it is here or in the backfill.
  static const newestKey = 'bills';

  /// How far back the backfill of a feed is, or [_done].
  static String backfillKey(String feed) => 'bills:$feed';
  static const _done = 'done';

  /// Credit notes first: a bill read after its note is as the note left it, and
  /// there are few of them, so today's net figures are right early.
  static const _feeds = ['returns', 'sales'];

  /// Whether the last run ended with the server's bills all here, and no others.
  /// Until then what the screens show may be wrong (`BillHistoryNotice`).
  bool get upToDate => _upToDate;
  bool _upToDate = false;

  /// Whether the last run was cut short: worth trying again soon, unlike a
  /// difference that a run has looked into and could not mend.
  bool get failed => _failed;
  bool _failed = false;

  /// Goes up when a run ends, or when one finds that bills are missing.
  final ValueNotifier<int> changes = ValueNotifier(0);

  /// Goes up with every page that changed something.
  int get revision => _revision;
  int _revision = 0;

  Future<bool>? _running;
  int? _generation;

  /// Per feed, the [_gap] that a second backfill left: it is not done a third
  /// time for the same one.
  final _left = <String, int>{};

  /// Brings what is missing; true when all of it is here. Never throws. One run at
  /// a time: a second caller waits for the same one — unless the cache was reset
  /// since, which has already stopped it ([AppDatabase.writeCacheIfCurrent]).
  ///
  /// Within [goodFor] of one that did not fail nothing is asked, unless the caller
  /// needs the shop's bills as they are now ([current]) or the cache was reset.
  Future<bool> run({bool current = false}) {
    final gen = db.cacheGeneration;
    if (_generation == gen && _running != null) return _running!;
    if (_generation == gen && !current && _endedWell != null) {
      final age = DateTime.now().difference(_endedWell!);
      // Below zero: the clock was set back.
      if (!age.isNegative && age < goodFor) return Future.value(_upToDate);
    }
    if (_generation != gen) {
      _left.clear();
      _upToDate = false; // told at the end: this may be called while building
    }
    _generation = gen;
    return _running = _run(gen);
  }

  void _set({required bool upToDate, bool failed = false}) {
    _upToDate = upToDate;
    _failed = failed;
    changes.value++;
  }

  Future<bool> _run(int gen) async {
    var ok = false, failed = false;
    try {
      ok = await _pull(gen);
    } catch (e) {
      failed = true;
      debugPrint('bill history: stopped ($e), the next run goes on from there');
    }
    if (_generation == gen) {
      _running = null;
      _endedWell = failed ? null : DateTime.now();
      _set(upToDate: ok, failed: failed);
    }
    return ok;
  }

  Future<bool> _pull(int gen) async {
    final newest = await _cursor(newestKey);
    final from = newest == null
        ? null
        : DateTime.parse(newest).subtract(overlap);
    var seen = newest;
    if (from != null) {
      for (final feed in _feeds) {
        await _pages(feed, {'from': from.toIso8601String()}, (rows, _) async {
          seen = _later(seen, rows);
          await _take(gen, feed, rows, from);
        });
      }
      await _write(gen, () => _save(newestKey, seen!));
    }
    for (final feed in _feeds) {
      // No newest date = nothing was ever read here (or the shop has no bill).
      final reached = newest == null ? null : await _cursor(backfillKey(feed));
      if (reached != _done) await _backfill(gen, feed, reached, from);
    }
    var ok = true;
    for (final feed in _feeds) {
      var gap = await _gap(gen, feed, from);
      if (gap > 0 && gap != _left[feed]) {
        if (_upToDate) _set(upToDate: false);
        await _backfill(gen, feed, null, from);
        gap = _left[feed] = await _gap(gen, feed, from);
      }
      if (gap != 0) {
        ok = false;
        debugPrint('bill history: $feed on the server less those here: $gap');
      }
    }
    return ok;
  }

  /// Reads the whole feed down from [reached], or from the top.
  Future<void> _backfill(
    int gen,
    String feed,
    String? reached,
    DateTime? from,
  ) async {
    var newest = await _cursor(newestKey);
    await _pages(
      feed,
      // Inclusive, and the server's dates have microseconds.
      {if (reached != null) 'to': reached.replaceFirst('Z', '999Z')},
      (rows, last) => _take(gen, feed, rows, from, () async {
        await _save(
          backfillKey(feed),
          last ? _done : rows.last['date'] as String,
        );
        // Until the first run has set it; after that the refresh does.
        if (from == null) {
          newest = _later(newest, rows);
          if (newest != null) await _save(newestKey, newest!);
        }
      }),
    );
  }

  /// How many more rows the server has than this device, less than zero when it
  /// has fewer. Rows the server may not have yet (unsent, unclear) can go either
  /// way. The newest page is read with the number, and counts as here: a sale made
  /// meanwhile, by any device, is on it if it is in the number.
  Future<int> _gap(int gen, String feed, DateTime? from) async {
    final ids = feed == 'sales'
        ? await (db.selectOnly(
            db.sales,
          )..addColumns([db.sales.id])).map((r) => r.read(db.sales.id)!).get()
        : await (db.selectOnly(db.returns)..addColumns([db.returns.id]))
              .map((r) => r.read(db.returns.id)!)
              .get();
    final unsure = feed == 'sales'
        ? {
            ...await idsInOutbox(db, 'sale'),
            ...await UnclearSaleStore(db).ids(),
          }
        : await idsInOutbox(db, 'return');
    final res = await _page(feed, const {}, 1);
    await _take(gen, feed, res.rows, from);
    final sure = {
      ...ids,
      for (final r in res.rows) r['id'] as String,
    }.difference(unsure).length;
    final gap = res.total - sure;
    return gap >= 0 && gap <= unsure.length ? 0 : gap;
  }

  /// Writes a page, and [also] with it.
  Future<void> _take(
    int gen,
    String feed,
    List<Map<String, dynamic>> rows,
    DateTime? from, [
    Future<void> Function()? also,
  ]) async {
    // Before the bills themselves have been read, the backfill will read them.
    final bills =
        feed == 'returns' && await _cursor(backfillKey('sales')) != null
        ? await _billsOfNewNotes(rows, from)
        : const <Map<String, dynamic>>[];
    await _write(gen, () async {
      if (feed == 'returns') await _addNotes(rows);
      await _addBills(feed == 'sales' ? rows : bills);
      await also?.call();
    });
  }

  /// Hands every page of a list to [take], newest first. A bill sold meanwhile
  /// pushes the rest down, so a row can come twice, but none is skipped.
  Future<void> _pages(
    String feed,
    Map<String, String> query,
    Future<void> Function(List<Map<String, dynamic>> rows, bool last) take,
  ) async {
    for (var page = 1; ; page++) {
      final res = await _page(feed, query, page);
      final last = page * pageSize >= res.total;
      await take(res.rows, last);
      if (last) return;
      await Future<void>.delayed(pace);
    }
  }

  Future<({List<Map<String, dynamic>> rows, int total})> _page(
    String feed,
    Map<String, String> query,
    int page,
  ) async {
    final res = await api.getPaginated(
      '/api/v1/$feed',
      queryParameters: {...query, 'page': page, 'limit': pageSize},
    );
    return (
      rows: res.data.cast<Map<String, dynamic>>(),
      // An answer without a total is not a list; it must not end the backfill.
      total: (res.meta['total'] as num).toInt(),
    );
  }

  /// The bills that [notes] new to this device were made on, read again when
  /// they are older than the refresh reads anyway: a full return voids its bill.
  Future<List<Map<String, dynamic>>> _billsOfNewNotes(
    List<Map<String, dynamic>> notes,
    DateTime? from,
  ) async {
    final known = {for (final r in await _notesHere(notes)) r.id};
    final saleIds = {
      for (final n in notes)
        if (!known.contains(n['id'])) n['saleId'] as String,
    };
    if (saleIds.isEmpty) return const [];
    final recent = {
      for (final s in await (db.select(
        db.sales,
      )..where((t) => t.id.isIn(saleIds))).get())
        if (from != null && !s.date.isBefore(from)) s.id,
    };
    final bills = <Map<String, dynamic>>[];
    for (final id in saleIds.difference(recent)) {
      try {
        bills.add(
          (await api.get('/api/v1/sales/$id') as Map).cast<String, dynamic>(),
        );
      } on ApiException catch (e) {
        if (e.statusCode != 404) rethrow; // an imported note without its bill
      }
      await Future<void>.delayed(pace);
    }
    return bills;
  }

  Future<List<ReturnRow>> _notesHere(List<Map<String, dynamic>> notes) =>
      (db.select(db.returns)..where(
            (t) => t.id.isIn([for (final n in notes) n['id'] as String]),
          ))
          .get();

  Future<void> _addBills(List<Map<String, dynamic>> rows) async {
    if (rows.isEmpty) return;
    final bills = [for (final r in rows) billFromWire(r)];
    final here = {
      for (final s in await (db.select(
        db.sales,
      )..where((t) => t.id.isIn([for (final b in bills) b.sale.id]))).get())
        s.id: s,
    };
    final unsent = await idsInOutbox(db, 'sale');
    final unclear = await UnclearSaleStore(db).ids();
    await db.batch((b) {
      for (final SaleWithItems(:sale, :items) in bills) {
        final local = here[sale.id];
        if (local == null) {
          if (unclear.contains(sale.id)) continue;
          b.insert(db.sales, sale);
          for (final i in items..sort((x, y) => x.rowId - y.rowId)) {
            b.insert(
              db.saleItems,
              i.toCompanion(true).copyWith(rowId: const Value.absent()),
            );
          }
        } else if (sale.voided && !local.voided && !unsent.contains(sale.id)) {
          b.update(
            db.sales,
            SalesCompanion(
              voided: const Value(true),
              voidedAt: Value(sale.voidedAt),
              voidReason: Value(sale.voidReason),
            ),
            where: (t) => t.id.equals(sale.id),
          );
        } else {
          continue;
        }
        _changed = true;
      }
    });
  }

  Future<void> _addNotes(List<Map<String, dynamic>> rows) async {
    final here = {for (final r in await _notesHere(rows)) r.id};
    await db.batch((b) {
      for (final r in rows) {
        if (here.contains(r['id'])) continue;
        final ReturnWithItems(:ret, :items) = noteFromWire(r);
        b.insert(db.returns, ret);
        for (final i in items..sort((x, y) => x.rowId - y.rowId)) {
          b.insert(
            db.returnItems,
            i.toCompanion(true).copyWith(rowId: const Value.absent()),
          );
        }
        _changed = true;
      }
    });
  }

  bool _changed = false;

  /// One page is one transaction; it ends the run when the cache was reset.
  Future<void> _write(int gen, Future<void> Function() write) async {
    _changed = false;
    if (!await db.writeCacheIfCurrent(gen, write)) {
      throw StateError('the cache was reset');
    }
    if (_changed) _revision++;
  }

  Future<String?> _cursor(String entity) async => (await (db.select(
    db.syncCursors,
  )..where((t) => t.entity.equals(entity))).getSingleOrNull())?.cursor;

  Future<void> _save(String entity, String cursor) => db
      .into(db.syncCursors)
      .insertOnConflictUpdate(
        SyncCursorsCompanion.insert(
          entity: entity,
          cursor: Value(cursor),
          updatedAt: Value(DateTime.now().toUtc()),
        ),
      );

  /// The latest of [newest] and the rows' dates. A date still to come (an import,
  /// a till with a fast clock) does not count: the refresh would start after it.
  static String? _later(String? newest, List<Map<String, dynamic>> rows) {
    final now = DateTime.now().toUtc().toIso8601String();
    for (final r in rows) {
      final date = r['date'] as String;
      if (date.compareTo(now) > 0) continue;
      if (newest == null || date.compareTo(newest) > 0) newest = date;
    }
    return newest;
  }
}
