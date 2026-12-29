// StatusChip — a small square-cornered word for document/record statuses (open, converted,
// received, voided, expired …). The screen passes the Thai label + a tone; the
// chip applies the matching brand color. There is a convenience [StatusChip.of]
// that maps common status keys to a tone + Thai label.
//
//   const StatusChip('ยังใช้ได้', tone: StatusTone.success)
//   StatusChip.of('converted')   // → ✓ แปลงแล้ว (info tone)

import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tones.dart';

enum StatusTone { success, info, warning, danger, neutral }

class StatusChip extends StatelessWidget {
  final String label;
  final StatusTone tone;

  const StatusChip(this.label, {super.key, this.tone = StatusTone.neutral});

  /// Maps a common status key (open/converted/received/cancelled/voided/expired)
  /// to a Thai label + tone. Falls back to the raw key with a neutral tone.
  factory StatusChip.of(String status) {
    switch (status) {
      case 'open':
        return const StatusChip('เปิดอยู่', tone: StatusTone.info);
      case 'converted':
        return const StatusChip('แปลงแล้ว', tone: StatusTone.success);
      case 'received':
        return const StatusChip('รับแล้ว', tone: StatusTone.success);
      case 'expired':
        return const StatusChip('หมดอายุ', tone: StatusTone.warning);
      case 'cancelled':
        return const StatusChip('ยกเลิก', tone: StatusTone.danger);
      case 'voided':
        return const StatusChip('ยกเลิกบิล', tone: StatusTone.danger);
      default:
        return StatusChip(status);
    }
  }

  Color get _fill => switch (tone) {
    StatusTone.success => AppColors.successLight.withValues(alpha: 0.14),
    StatusTone.info => AppColors.steelBlue.withValues(alpha: 0.14),
    StatusTone.warning => AppColors.low,
    StatusTone.danger => AppColors.error.withValues(alpha: 0.14),
    StatusTone.neutral => AppColors.gray500.withValues(alpha: 0.14),
  };

  /// Label colour: the tone colour itself is ~3:1 as small text on its own
  /// tint, so the text takes the readable shade of the same tone.
  Color _textColor(BuildContext context) {
    final tones = AppTones.of(context);
    switch (tone) {
      case StatusTone.success:
        return tones.success;
      case StatusTone.info:
        return Theme.of(context).brightness == Brightness.dark
            ? AppColors.gray300
            : AppColors.navyLight;
      case StatusTone.warning:
        return AppColors.onLow;
      case StatusTone.danger:
        // The base red is only 4.3:1 on its own light tint.
        return Theme.of(context).brightness == Brightness.dark
            ? tones.danger
            : AppColors.errorText;
      case StatusTone.neutral:
        return tones.muted;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: _fill,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: _textColor(context),
          fontWeight: FontWeight.w700,
          fontSize: 13,
        ),
      ),
    );
  }
}
