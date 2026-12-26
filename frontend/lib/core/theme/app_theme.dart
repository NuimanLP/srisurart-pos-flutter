// Light + dark ThemeData seeded on the brand colors.
// Thai body text uses Sarabun (matches tutorial/receipt typography), bundled
// as a local asset font (#271) rather than fetched at runtime via
// google_fonts — the offline PWA shell can't reach fonts.gstatic.com.

import 'package:flutter/material.dart';

import 'app_colors.dart';
import 'app_tones.dart';

class AppTheme {
  AppTheme._();

  // `primary` colours text buttons, tabs, switches and focus rings, so it is
  // navy (pale steel on dark): orange is only the filled "next step" button.
  // The container roles replace the lavender ones fromSeed derives from navy.
  static ThemeData get light {
    final scheme = ColorScheme.fromSeed(
      seedColor: AppColors.navy,
      brightness: Brightness.light,
      primary: AppColors.navy,
      onPrimary: AppColors.white,
      secondary: AppColors.navy,
      onSecondary: AppColors.white,
      // Selected chips and segments.
      secondaryContainer: AppColors.navy,
      onSecondaryContainer: AppColors.white,
      surface: AppColors.surfaceLight,
      onSurface: AppColors.navy,
      onSurfaceVariant: AppTones.light.muted,
      surfaceContainerLowest: AppColors.white,
      // Filled fields and side panels sit on the page: not the same cream.
      surfaceContainerLow: AppColors.surfaceLightAlt,
      surfaceContainer: AppColors.white,
      surfaceContainerHigh: AppColors.surfaceLightAlt,
      surfaceContainerHighest: AppColors.surfaceLightStrong,
      error: AppTones.light.danger,
      onError: AppColors.white,
    );
    return _base(
      scheme,
      AppTones.light,
    ).copyWith(scaffoldBackgroundColor: AppColors.offWhite);
  }

  static ThemeData get dark {
    final scheme = ColorScheme.fromSeed(
      seedColor: AppColors.navy,
      brightness: Brightness.dark,
      primary: AppColors.gray300,
      onPrimary: AppColors.navy,
      secondary: AppTones.dark.muted,
      onSecondary: AppColors.navy,
      secondaryContainer: AppColors.gray300,
      onSecondaryContainer: AppColors.navy,
      surface: AppColors.surfaceDark,
      onSurfaceVariant: AppTones.dark.muted,
      error: AppTones.dark.danger,
      onError: AppColors.navyDeep,
    );
    return _base(
      scheme,
      AppTones.dark,
    ).copyWith(scaffoldBackgroundColor: AppColors.bgDark);
  }

  static ThemeData _base(ColorScheme scheme, AppTones tones) {
    // Same shape google_fonts' `sarabunTextTheme()` produced: every Material
    // TextTheme role keeps its own size/weight/spacing, only the font family
    // changes. `Sarabun` is declared in pubspec.yaml with the 400/500 faces
    // Material 3's default TextTheme actually references (see typography.dart
    // englishLike2021 — only w400/w500 appear).
    //
    // 🔴 Bold text now renders differently than before #271. google_fonts gave
    // each role a per-variant family with exactly one registered face, so any
    // widget doing `.copyWith(fontWeight: FontWeight.bold)` got a *synthesized*
    // (faux) bold. `Sarabun` now has real 600/700 faces bundled (see below),
    // so the same call selects the genuine Sarabun Bold instead — an
    // improvement, but it changes how every bold Thai label in the app
    // renders. Worth a look at one dense screen (checkout / products list).
    final base = ThemeData(
      brightness: scheme.brightness,
    ).textTheme.apply(
      fontFamily: 'Sarabun',
      bodyColor: scheme.onSurface,
      displayColor: scheme.onSurface,
    );
    // Material's three smallest roles are 11-12 px; 13 is the least on screen.
    // Printed pages (receipt, A4, labels) set their own sizes.
    final textTheme = base.copyWith(
      bodySmall: base.bodySmall!.copyWith(fontSize: 13),
      labelMedium: base.labelMedium!.copyWith(fontSize: 13),
      labelSmall: base.labelSmall!.copyWith(fontSize: 13),
    );
    // 48 px tall as painted. Standard density because desktop/web defaults to
    // compact, which takes 8 px off a button's minimum size.
    const button = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size(64, 48)),
      visualDensity: VisualDensity.standard,
      tapTargetSize: MaterialTapTargetSize.padded,
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      textTheme: textTheme,
      appBarTheme: AppBarTheme(
        backgroundColor: AppColors.navy,
        foregroundColor: AppColors.white,
        elevation: 0,
      ),
      // A long Thai error (a server refusal, a PIN lock) must be readable in
      // full — Flutter's default clips error/helper text to one line.
      inputDecorationTheme: const InputDecorationTheme(
        errorMaxLines: 3,
        helperMaxLines: 3,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: tones.action,
          foregroundColor: tones.onAction,
          disabledBackgroundColor: tones.disabledFill,
          disabledForegroundColor: tones.muted,
        ).merge(button),
      ),
      outlinedButtonTheme: const OutlinedButtonThemeData(style: button),
      textButtonTheme: const TextButtonThemeData(style: button),
      elevatedButtonTheme: const ElevatedButtonThemeData(style: button),
      iconButtonTheme: const IconButtonThemeData(
        style: ButtonStyle(
          minimumSize: WidgetStatePropertyAll(Size(48, 48)),
          visualDensity: VisualDensity.standard,
          tapTargetSize: MaterialTapTargetSize.padded,
        ),
      ),
    );
  }
}
