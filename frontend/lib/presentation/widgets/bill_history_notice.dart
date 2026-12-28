// BillHistoryNotice — one line over figures that are counted from this device's
// bills, for as long as they are not the shop's (`BillHistorySync`). Nothing on
// the Drift build, whose bills are all made here.
//
// It also keeps the screen it is on fresh: it fetches what is new when the screen
// opens, when it shows another [period] and when the app comes back to the front,
// and after a failure again every [BillHistoryNotice.retryAfter]. [onUpdated] then
// reloads the screen. All of it ends with the screen.

import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../data/sync/bill_history_sync.dart';
import '../repositories/repository_providers.dart';

const billHistoryIncomplete =
    // agent ร่าง — owner approval
    'บิลในเครื่องนี้ยังไม่ตรงกับในระบบ ยอดที่เห็นอาจไม่ครบหรือไม่ถูกต้อง';

// Over figures of which only some are counted here: the balance, the points and
// the totals of a customer or a mechanic come from the server.
const customerBillsIncomplete =
    // agent ร่าง — owner approval
    'บิลในเครื่องนี้ยังไม่ครบ จำนวนบิลของลูกค้าอาจไม่ครบ';
const mechanicBillsIncomplete =
    // agent ร่าง — owner approval
    'บิลในเครื่องนี้ยังไม่ครบ ประวัติบิลของช่างอาจไม่ครบ';

class BillHistoryNotice extends StatefulWidget {
  const BillHistoryNotice({
    super.key,
    this.period,
    this.text = billHistoryIncomplete,
    this.current = false,
    required this.onUpdated,
  });

  static const retryAfter = Duration(seconds: 30);

  /// What the screen shows the bills of; asking for another one asks for new bills.
  final Object? period;

  final String text;

  /// The figures go on paper or to the tax office: every run goes out, however
  /// short ago the last one was ([BillHistorySync.goodFor]).
  final bool current;

  /// Bills have come in since the screen read them.
  final VoidCallback onUpdated;

  @override
  State<BillHistoryNotice> createState() => _BillHistoryNoticeState();
}

class _BillHistoryNoticeState extends State<BillHistoryNotice> {
  late final BillHistorySync? _history = billHistoryOf(context);
  late final AppLifecycleListener _app = AppLifecycleListener(onResume: _run);
  int _seen = 0;
  Timer? _retry;

  @override
  void initState() {
    super.initState();
    _app;
    _seen = _history?.revision ?? 0;
    _history?.changes.addListener(_onChange);
    _run();
  }

  void _run() => _history?.run(current: widget.current);

  @override
  void didUpdateWidget(BillHistoryNotice old) {
    super.didUpdateWidget(old);
    if (old.period != widget.period) _run();
  }

  @override
  void dispose() {
    _retry?.cancel();
    _app.dispose();
    _history?.changes.removeListener(_onChange);
    super.dispose();
  }

  void _onChange() {
    final history = _history!;
    _retry?.cancel();
    if (history.failed) {
      _retry = Timer(BillHistoryNotice.retryAfter, _run);
    }
    if (history.revision == _seen) return;
    _seen = history.revision;
    widget.onUpdated();
  }

  @override
  Widget build(BuildContext context) {
    final history = _history;
    if (history == null) return const SizedBox.shrink();
    final dark = Theme.of(context).brightness == Brightness.dark;
    return ListenableBuilder(
      listenable: history.changes,
      builder: (_, _) => history.upToDate
          ? const SizedBox.shrink()
          : Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              color: dark
                  ? AppColors.warningBannerDark
                  : AppColors.warningBanner,
              child: Text(
                widget.text,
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
