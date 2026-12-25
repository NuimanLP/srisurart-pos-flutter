// AppTones — text colours that reach 4.5:1 on every surface of their own theme.
//
// One fixed colour cannot do that on both the cream page and the dark navy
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
    required this.accent,
    required this.success,
    required this.warning,
    required this.danger,
  });

  /// Secondary text: labels, part numbers, timestamps, hints.
  final Color muted;

  /// A link or text button that leads to the next step.
  final Color accent;

  /// Money done, change, in stock.
  final Color success;

  /// Low stock, credit owed.
  final Color warning;

  /// Money short, errors, delete.
  final Color danger;

  static const light = AppTones._(
    muted: AppColors.gray500,
    accent: AppColors.actionText,
    success: AppColors.forestGreen,
    warning: AppColors.warningText,
    danger: AppColors.error,
  );

  static const dark = AppTones._(
    muted: AppColors.gray300,
    accent: Color(0xFFFF9A5C),
    success: Color(0xFF8FD062),
    warning: AppColors.warningTextOnDark,
    danger: AppColors.errorTextOnDark,
  );

  static AppTones of(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark ? dark : light;
}
