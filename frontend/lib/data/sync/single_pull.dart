// What the products, customers and mechanics pulls share: one runs at a time per
// repository, and each page is written together with its cursor.

import 'dart:async';

import 'package:drift/drift.dart';

import '../db/database.dart';

class SinglePull {
  SinglePull(this._db);

  final AppDatabase _db;
  Future<void>? _running;
  int? _generation;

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
    try {
      await pull();
    } finally {
      if (identical(_running, done.future)) _running = null;
      done.complete();
    }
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
