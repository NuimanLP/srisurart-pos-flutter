// What the products, customers and mechanics pulls share: one runs at a time per
// repository, and each page is written together with its cursor.

import 'dart:async';
import 'dart:math';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../core/network/api_exception.dart';
import '../../core/network/transport_failure.dart';
import '../db/database.dart';
import '../repositories/api/api_wire.dart' show isVerdict;

class SinglePull {
  SinglePull(this._db);

  final AppDatabase _db;
  Future<void>? _running;
  int? _generation;
  int? _cutShort;
  bool _failed = false;
  bool? _whole;
  final _caughtUp = StreamController<void>.broadcast();

  /// One second; tests make it shorter.
  @visibleForTesting
  static Duration second = const Duration(seconds: 1);

  /// 🔴 How long one pull may wait for 429s, all its pages together: the pay
  /// button waits for the products pull. [cutShort] brings the rest.
  static const _patience = 10;
  double _waited = 0;

  final _sinceFailure = Stopwatch();
  Duration _notBefore = Duration.zero;

  /// Whether another pull is worth starting now: the last one of this cache ended
  /// before the last page for a reason that passes (429, 5xx, no connection), and
  /// the time its Retry-After named is over.
  bool get cutShort =>
      _cutShort == _db.cacheGeneration && _sinceFailure.elapsed >= _notBefore;

  /// Whether the last pull brought everything, to its last page.
  bool get whole => _whole ?? false;

  /// A pull brought everything after one that had not.
  Stream<void> get caughtUp => _caughtUp.stream;

  /// Runs [pull], or waits for the one that is running instead. That one is good
  /// enough for a caller who wants what is on this device brought up to date; its
  /// error goes only to whoever started it.
  ///
  /// [own]: the caller needs a pull that begins after this call (a full one, or
  /// one that must see what the server has now), so it waits, then runs its own.
  ///
  /// A pull from before a cache reset is not waited for: it can write nothing more
  /// ([AppDatabase.writeCacheIfCurrent]).
  Future<void> run(Future<void> Function() pull, {bool own = false}) async {
    while (_running != null && _generation == _db.cacheGeneration) {
      await _running;
      if (!own) return;
    }
    final done = Completer<void>();
    _running = done.future;
    final generation = _generation = _db.cacheGeneration;
    _cutShort = null;
    _failed = false;
    _waited = 0;
    try {
      await pull();
    } finally {
      if (generation == _db.cacheGeneration) {
        final before = _whole;
        _whole = !_failed;
        if (whole && before == false) _caughtUp.add(null);
      }
      if (identical(_running, done.future)) _running = null;
      done.complete();
    }
  }

  /// Reads one page. A 429 (nginx allows 30 requests a second per address, the
  /// API 300 a minute per shop) is waited out and the same page asked for again:
  /// as long as Retry-After says, else 1-2 s. Gives up when that would be more than
  /// [_patience] (the API's Retry-After is up to 60), or when the cache was reset
  /// since [generation].
  Future<T> page<T>(int generation, Future<T> Function() read) async {
    while (true) {
      try {
        return await read();
      } on ApiException catch (e) {
        // The jitter keeps devices that were refused together apart.
        final wait = (e.retryAfterSeconds ?? 1) + Random().nextDouble();
        if (e.statusCode != 429 || _waited + wait > _patience) rethrow;
        _waited += wait;
        await Future<void>.delayed(second * wait);
        if (_db.cacheGeneration != generation) rethrow;
      }
    }
  }

  /// The pull that began at [generation] ended with [error].
  void failed(int generation, Object error) {
    if (generation != _db.cacheGeneration) return;
    _failed = true;
    final passes = error is ApiException
        ? !isVerdict(error)
        : isTransportFailure(error) || error is TimeoutException;
    if (!passes) return;
    _cutShort = generation;
    _notBefore =
        second * (error is ApiException ? error.retryAfterSeconds ?? 0 : 0);
    _sinceFailure
      ..reset()
      ..start();
  }
}

/// Saves how far the pull of [entity] has come with the page asked for from
/// [asked]. Call it in the transaction that writes the page: the rows come in
/// `updatedAt` order, so a pull that is cut short goes on from there. A cursor
/// therefore does NOT say that everything is here.
///
/// 🔴 A page asked for from later than the cursor leaves it: somebody has put it
/// back since (`ReplyFigures.readAgain`), and what is in between is still to read.
Future<void> savePullCursor(
  AppDatabase db,
  String entity,
  String? cursor, {
  required String asked,
}) async {
  final row = await (db.select(
    db.syncCursors,
  )..where((t) => t.entity.equals(entity))).getSingleOrNull();
  final from =
      DateTime.tryParse(row?.cursor ?? '') ?? DateTime.parse(pullStart);
  if (DateTime.parse(asked).isAfter(from)) return;
  await db
      .into(db.syncCursors)
      .insertOnConflictUpdate(
        SyncCursorsCompanion(
          entity: Value(entity),
          cursor: Value(cursor),
          updatedAt: Value(DateTime.now().toUtc()),
        ),
      );
}

/// Where a pull with no cursor begins.
const pullStart = '1970-01-01T00:00:00.000Z';
