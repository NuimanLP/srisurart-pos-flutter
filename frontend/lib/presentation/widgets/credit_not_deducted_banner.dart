// A credit note "off the tab", or a void of a credit bill, was more than the
// mechanic still owed: the tab stops at 0 and the rest is the mechanic's money
// (01_DATABASE.md §7.3). It stays on the screen until somebody says it was read;
// the owner has it in รอตรวจ too.

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_type.dart';
import '../../core/utils/money.dart';
import '../../data/sync/sync_facade.dart';
import 'bill_table.dart' show mechanicLabel;

// agent ร่าง — owner approval
String creditNotDeductedText(CreditNotDeducted c) =>
    'บิล ${c.receiptNo}: หักจากยอดค้างของ${mechanicLabel(c.mechanicName ?? '')}'
    'ไม่ได้ ${baht(c.amount)} เพราะค้างเหลือน้อยกว่ายอดคืน '
    'ร้านต้องคืนเงินส่วนนี้ให้ช่าง';

class CreditNotDeductedBanner extends StatelessWidget {
  const CreditNotDeductedBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final SyncFacade sync;
    try {
      sync = context.read<SyncFacade>();
    } on ProviderNotFoundException {
      return const SizedBox.shrink(); // screen tests
    }
    final dark = Theme.of(context).brightness == Brightness.dark;
    final ink = dark ? AppColors.warningTextOnDark : AppColors.warningText;
    return ValueListenableBuilder(
      valueListenable: sync.creditNotDeducted,
      builder: (context, list, _) => list.isEmpty
          ? const SizedBox.shrink()
          : MaterialBanner(
              backgroundColor: dark
                  ? AppColors.warningBannerDark
                  : AppColors.warningBanner,
              leading: Icon(Icons.warning_amber_rounded, color: ink),
              content: Text(
                list.map(creditNotDeductedText).join('\n'),
                style: AppType.name.copyWith(color: ink),
              ),
              actions: [
                TextButton(
                  onPressed: sync.creditNotDeductedRead,
                  child: const Text('รับทราบ'),
                ),
              ],
            ),
    );
  }
}
