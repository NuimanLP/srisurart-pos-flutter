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
      surface: AppColors.sheet,
      onSurface: AppColors.navy,
      onSurfaceVariant: AppTones.light.muted,
      outline: AppColors.steelBlue,
      outlineVariant: AppColors.gray200,
      surfaceContainerLowest: AppColors.sheet,
      // A filled block inside a sheet.
      surfaceContainerLow: AppColors.gray100,
      surfaceContainer: AppColors.sheet,
      surfaceContainerHigh: AppColors.sheet, // dialogs
      surfaceContainerHighest: AppColors.gray100,
      error: AppTones.light.danger,
      onError: AppColors.white,
    );
    return _base(
      scheme,
      AppTones.light,
    ).copyWith(scaffoldBackgroundColor: AppColors.page);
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
      surface: AppColors.sheetDark,
      outlineVariant: const Color(0xFF2C4E7A),
      surfaceContainerLowest: AppColors.sheetDark,
      surfaceContainerLow: AppColors.pageDark,
      surfaceContainer: AppColors.sheetDark,
      surfaceContainerHigh: AppColors.sheetDark, // dialogs
      surfaceContainerHighest: const Color(0xFF1B4070),
      onSurfaceVariant: AppTones.dark.muted,
      error: AppTones.dark.danger,
      onError: AppColors.navyDeep,
    );
    return _base(
      scheme,
      AppTones.dark,
    ).copyWith(scaffoldBackgroundColor: AppColors.pageDark);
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
    final base = ThemeData(brightness: scheme.brightness).textTheme.apply(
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
    final button = ButtonStyle(
      shape: _rounded(8),
      minimumSize: WidgetStatePropertyAll(Size(64, 48)),
      visualDensity: VisualDensity.standard,
      tapTargetSize: MaterialTapTargetSize.padded,
    );
    final line = BorderSide(color: scheme.outlineVariant);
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
        ).copyWith(shape: _rounded(10)).merge(button),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: button.copyWith(
          side: const WidgetStatePropertyAll(BorderSide.none),
          backgroundColor: WidgetStatePropertyAll(tones.quiet),
        ),
      ),
      textButtonTheme: TextButtonThemeData(style: button),
      elevatedButtonTheme: ElevatedButtonThemeData(style: button),
      iconButtonTheme: IconButtonThemeData(
        style: ButtonStyle(
          shape: _rounded(8),
          minimumSize: const WidgetStatePropertyAll(Size(48, 48)),
          visualDensity: VisualDensity.standard,
          tapTargetSize: MaterialTapTargetSize.padded,
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(shape: _rounded(8)),
      ),
      cardTheme: CardThemeData(
        color: scheme.surface,
        elevation: 0,
        shape: _box(10),
      ),
      dialogTheme: DialogThemeData(shape: _box(10)),
      chipTheme: ChipThemeData(
        backgroundColor: scheme.surface,
        shape: _box(8),
        side: line,
      ),
      dividerColor: scheme.outlineVariant,
      dividerTheme: DividerThemeData(color: scheme.outlineVariant, space: 1),
      // Every table looks like the products table.
      dataTableTheme: DataTableThemeData(
        headingTextStyle: TextStyle(
          fontFamily: 'Sarabun',
          fontSize: 15,
          color: tones.muted,
        ),
        headingRowHeight: 40,
        dataRowMinHeight: 60,
        dividerThickness: 1,
      ),
    );
  }

  static RoundedRectangleBorder _box(double radius) =>
      RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius));

  static WidgetStatePropertyAll<OutlinedBorder> _rounded(double radius) =>
      WidgetStatePropertyAll(_box(radius));
}
