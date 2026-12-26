// ReviewCountCubit: the รอตรวจ part of the menu's owner count (#857 review).

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:srisurart_pos/data/repositories/review_items_repository.dart';
import 'package:srisurart_pos/domain/models/review_item.dart';
import 'package:srisurart_pos/presentation/blocs/review_count_cubit.dart';

/// Answers in the order the test completes them.
class _SlowReviews implements ReviewItemsRepository {
  final answers = <Completer<int>>[];

  @override
  Future<int> countPending() {
    answers.add(Completer());
    return answers.last.future;
  }

  @override
  Future<List<ReviewItem>> listPending({int page = 1, int limit = 50}) =>
      throw UnimplementedError();
  @override
  Future<void> markReviewed(String id) => throw UnimplementedError();
}

void main() {
  late _SlowReviews reviews;
  late ReviewCountCubit cubit;

  setUp(() {
    reviews = _SlowReviews();
    cubit = ReviewCountCubit(reviews);
  });
  tearDown(() => cubit.close());

  test('a new session starts from zero, before the server answers', () async {
    final first = cubit.refresh(newSession: true);
    reviews.answers[0].complete(4);
    await first;
    expect(cubit.state, 4);

    final second = cubit.refresh(newSession: true);
    expect(cubit.state, 0);
    reviews.answers[1].completeError(Exception('offline'));
    await second;
    expect(cubit.state, 0);
  });

  test('an older answer that arrives last is ignored', () async {
    final old = cubit.refresh(newSession: true); // before a sign-out
    final latest = cubit.refresh(newSession: true);
    reviews.answers[1].complete(2);
    await latest;
    reviews.answers[0].complete(9);
    await old;
    expect(cubit.state, 2);
  });

  test('within a session a failed refresh keeps the last count', () async {
    final first = cubit.refresh();
    reviews.answers[0].complete(3);
    await first;
    final second = cubit.refresh();
    reviews.answers[1].completeError(Exception('offline'));
    await second;
    expect(cubit.state, 3);
  });

  test('marking one reviewed lowers it, and beats an answer on its way', () async {
    final first = cubit.refresh();
    reviews.answers[0].complete(3);
    await first;
    final onItsWay = cubit.refresh();
    cubit.reviewedOne();
    reviews.answers[1].complete(3);
    await onItsWay;
    expect(cubit.state, 2);
  });
}
