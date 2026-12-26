// ReviewCountCubit — how many items wait in รอเจ้าของ → รอตรวจ, for the menu's
// owner count (OwnerCountBadge). The server is asked by AppShell at sign-in and
// on entering ร้านวันนี้, and by the รอตรวจ tab when it loads; nothing polls.

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../data/repositories/review_items_repository.dart';

class ReviewCountCubit extends Cubit<int> {
  ReviewCountCubit(this._reviews) : super(0);

  final ReviewItemsRepository _reviews;

  /// Only the answer to the latest request counts: an older one can arrive
  /// last, even from the session before this one.
  int _request = 0;

  /// [newSession] drops the count of whoever was signed in before.
  Future<void> refresh({bool newSession = false}) async {
    final request = ++_request;
    if (newSession) emit(0);
    try {
      final count = await _reviews.countPending();
      if (request == _request && !isClosed) emit(count);
    } catch (_) {
      // Offline or refused: the last known count stays.
    }
  }

  /// One item was marked reviewed; an answer still on its way may predate it.
  void reviewedOne() {
    _request++;
    if (state > 0) emit(state - 1);
  }
}
