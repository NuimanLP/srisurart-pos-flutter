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

  /// One second; tests make it shorter.
  @visibleForTesting
  static Duration second = const Duration(seconds: 1);
  static const _tries = 5;
  static const _longestWait = 3;

  final _sinceFailure = Stopwatch();
  Duration _notBefore = Duration.zero;

  /// Whether another pull is worth starting now: the last one of this cache ended
  /// before the last page for a reason that passes (429, 5xx, no connection), and
  /// the time its Retry-After named is over.
  bool get cutShort =>
      _cutShort == _db.cacheGeneration && _sinceFailure.elapsed >= _notBefore;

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
    _generation = _db.cacheGeneration;
    _cutShort = null;
    try {
      await pull();
    } finally {
      if (identical(_running, done.future)) _running = null;
      done.complete();
    }
  }

  /// Reads one page. A 429 (nginx allows 30 requests a second per address, the
  /// API 300 a minute per shop) is waited out and the same page asked for again:
  /// as long as Retry-After says, else 1-2 s. Gives up after [_tries], or when the
  /// cache was reset since [generation].
  ///
  /// 🔴 A Retry-After above [_longestWait] (the API's is up to 60) ends the pull:
  /// the pay button waits for this one. [cutShort] brings the rest.
  Future<T> page<T>(int generation, Future<T> Function() read) async {
    for (var tries = 1; ; tries++) {
      try {
        return await read();
      } on ApiException catch (e) {
        if (e.statusCode != 429 ||
            tries == _tries ||
            (e.retryAfterSeconds ?? 0) > _longestWait) {
          rethrow;
        }
        // The jitter keeps devices that were refused together apart.
        await Future<void>.delayed(
          second * ((e.retryAfterSeconds ?? 1) + Random().nextDouble()),
        );
        if (_db.cacheGeneration != generation) rethrow;
      }
    }
  }

  /// The pull that began at [generation] ended with [error].
  void failed(int generation, Object error) {
    final passes = error is ApiException
        ? !isVerdict(error)
        : isTransportFailure(error) || error is TimeoutException;
    if (!passes || generation != _db.cacheGeneration) return;
    _cutShort = generation;
    _notBefore =
        second * (error is ApiException ? error.retryAfterSeconds ?? 0 : 0);
    _sinceFailure
      ..reset()
      ..start();
  }
}

/// Saves how far the pull of [entity] has come. Call it in the transaction that
/// writes the page: the rows come in `updatedAt` order, so a pull that is cut short
/// goes on from there. A cursor therefore does NOT say that everything is here.
Future<void> savePullCursor(AppDatabase db, String entity, String? cursor) => db
    .into(db.syncCursors)
    .insertOnConflictUpdate(
      SyncCursorsCompanion(
        entity: Value(entity),
        cursor: Value(cursor),
        updatedAt: Value(DateTime.now().toUtc()),
      ),
    );
