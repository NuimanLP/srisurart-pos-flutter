// Client repository for review items requiring owner attention.
// Defined in docs/Backend_design/09_PHASE2_LANES.md §3, §6 and 08_PHASE2_SPEC.md §14.

import 'package:flutter/foundation.dart';

import '../../core/network/api_client.dart';
import '../../core/utils/ids.dart';
import '../../domain/models/review_item.dart';
import 'api/api_wire.dart';

class ReviewItemsRepository {
  final ApiClient _apiClient;

  ReviewItemsRepository(this._apiClient);

  /// How many items wait in รอตรวจ, as of the last [listPending]; the menu
  /// shows it. Nothing polls it.
  final pendingCount = ValueNotifier<int>(0);

  Future<List<ReviewItem>> listPending({int page = 1, int limit = 50}) async {
    final res = await rethrowCounterError(() => _apiClient.getPaginated(
      '/api/v1/review-items',
      queryParameters: {
        'status': 'pending',
        'page': page.toString(),
        'limit': limit.toString(),
      },
    ));
    pendingCount.value = res.total;

    return res.data
        .map((e) => ReviewItem.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<void> markReviewed(String id) async {
    await rethrowCounterError(() => _apiClient.post(
      '/api/v1/review-items/$id/reviewed',
      headers: {
        'Idempotency-Key': newIdempotencyKey('idem_rev_'),
      },
    ));
    if (pendingCount.value > 0) pendingCount.value--;
  }
}
