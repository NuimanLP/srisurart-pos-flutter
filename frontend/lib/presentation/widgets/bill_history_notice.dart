// BillHistoryNotice — one line over figures that are counted from this device's
// bills, for as long as it does not have all of the shop's (`BillHistorySync`).
// Nothing on the Drift build, whose bills are all made here.
//
// Opening the screen fetches what is new; [onUpdated] then reloads it.

import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../data/sync/bill_history_sync.dart';
import '../repositories/repository_providers.dart';

const billHistoryIncomplete =
    // agent ร่าง — owner approval
    'บิลและยอดอาจยังไม่ครบ เครื่องนี้ยังรับบิลของร้านจากระบบไม่หมด';

class BillHistoryNotice extends StatefulWidget {
  const BillHistoryNotice({super.key, required this.onUpdated});

  /// Bills have come in since the screen read them.
  final VoidCallback onUpdated;

  @override
  State<BillHistoryNotice> createState() => _BillHistoryNoticeState();
}

class _BillHistoryNoticeState extends State<BillHistoryNotice> {
  late final BillHistorySync? _history = billHistoryOf(context);
  int _seen = 0;

  @override
  void initState() {
    super.initState();
    _seen = _history?.revision ?? 0;
    _history?.upToDate.addListener(_reload);
    _history?.run().then((_) => _reload());
  }

  @override
  void dispose() {
    _history?.upToDate.removeListener(_reload);
    super.dispose();
  }

  void _reload() {
    final now = _history!.revision;
    if (!mounted || now == _seen) return;
    _seen = now;
    widget.onUpdated();
  }

  @override
  Widget build(BuildContext context) {
    final history = _history;
    if (history == null) return const SizedBox.shrink();
    final dark = Theme.of(context).brightness == Brightness.dark;
    return ValueListenableBuilder<bool>(
      valueListenable: history.upToDate,
      builder: (_, upToDate, _) => upToDate
          ? const SizedBox.shrink()
          : Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              color: dark
                  ? AppColors.warningBannerDark
                  : AppColors.warningBanner,
              child: Text(
                billHistoryIncomplete,
                style: TextStyle(
                  color: dark
                      ? AppColors.warningTextOnDark
                      : AppColors.warningText,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
    );
  }
}
