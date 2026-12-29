// AppType — the sizes the new look fixes (docs/report/new-look-2026-12-29).
// Colours come from the theme and AppTones; these say only size and face.

import 'package:flutter/material.dart';

class AppType {
  AppType._();

  static const _barlow = 'BarlowCondensed';

  /// The name of a product, a person, a document in a list.
  static const name = TextStyle(
    fontSize: 17,
    height: 1.35,
    fontWeight: FontWeight.w700,
  );

  /// The line under it, in AppTones' muted.
  static const second = TextStyle(fontSize: 14.5, height: 1.35);

  /// An amount at the right end of a row.
  static const amount = TextStyle(
    fontSize: 20,
    height: 1.35,
    fontWeight: FontWeight.w700,
  );

  /// Part numbers. Barlow Condensed has Latin and digits only; a Thai letter
  /// falls back to Sarabun.
  static const partNo = TextStyle(
    fontFamily: _barlow,
    fontFamilyFallback: ['Sarabun'],
    fontSize: 18,
    height: 1.2,
    letterSpacing: 0.3,
    fontWeight: FontWeight.w700,
  );

  /// The number in a StockBlock.
  static const stock = TextStyle(
    fontFamily: _barlow,
    fontSize: 28,
    height: 1,
    fontWeight: FontWeight.w700,
  );
}
