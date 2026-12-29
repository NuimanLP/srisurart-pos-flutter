// AppTones — text colours that reach 4.5:1 on every surface of their own theme.
//
// One fixed colour cannot do that on both the grey page and the dark navy
// one, so text takes its colour from here, not straight from AppColors:
//
//   Text('…', style: TextStyle(color: AppTones.of(context).muted))
//
// test/theme_contrast_test.dart checks every pair.

import 'package:flutter/material.dart';

import 'app_colors.dart';

class AppTones {
  const AppTones._({
    required this.muted,
    required this.success,
    required this.warning,
    required this.danger,
    required this.action,
    required this.onAction,
    required this.disabledFill,
    required this.quiet,
  });

  /// Secondary text: labels, part numbers, timestamps, hints.
  final Color muted;

  /// Money done, change, in stock.
  final Color success;

  /// Low stock, credit owed.
  final Color warning;

  /// Money short, errors, delete.
  final Color danger;

  /// Fill and label of the "next step" button; the fill is at least 3:1 on
  /// every surface, so on dark it is a light orange with a navy label.
  final Color action;
  final Color onAction;

  /// Fill of a disabled button (its label is [muted]): close to the surface,
  /// so it never stands out more than an enabled one.
  final Color disabledFill;

  /// Fill of a quiet button or block, see-through: it shows on the page and on
  /// a sheet alike.
  final Color quiet;

  static const light = AppTones._(
    muted: AppColors.gray500,
    success: AppColors.forestGreen,
    warning: AppColors.warningText,
    danger: AppColors.error,
    action: AppColors.action,
    onAction: AppColors.white,
    disabledFill: AppColors.gray200,
    quiet: Color(0x120B2444),
  );

  static const dark = AppTones._(
    muted: AppColors.gray300,
    success: Color(0xFF8FD062),
    warning: AppColors.warningTextOnDark,
    danger: AppColors.errorTextOnDark,
    action: Color(0xFFFF9A5C),
    onAction: AppColors.navyDeep,
    disabledFill: AppColors.navyLight,
    quiet: Color(0x1FFFFFFF),
  );

  static AppTones of(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark ? dark : light;
}
