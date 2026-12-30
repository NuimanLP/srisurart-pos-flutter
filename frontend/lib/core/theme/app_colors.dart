// Brand palette ported from colors_and_type.css :root vars and POS.html.
// Navy + orange auto-parts identity. Keep hex values EXACT.

import 'package:flutter/material.dart';

class AppColors {
  AppColors._();

  // ── BRAND PALETTE (confirmed) ──
  static const Color navy = Color(
    0xFF0B2444,
  ); // Primary — text, borders, fascia
  static const Color orange = Color(0xFFE8601C); // Accent — prices, CTAs
  static const Color steelBlue = Color(0xFF6B8FAF); // Support — secondary text
  static const Color forestGreen = Color(0xFF3B6D11); // Confirm — in stock

  // Navy tints
  static const Color navyMid = Color(0xFF153660);
  static const Color navyLight = Color(0xFF1E4A80);
  static const Color navyHover = Color(0xFF24568F);
  static const Color navyDeep = Color(0xFF071A33);

  // Orange tints
  static const Color orangeDark = Color(0xFFC04E10);
  static const Color orangeLight = Color(0xFFFF7A35);

  // Next step: the main button's fill (white on it 4.91:1; on [orange] it is
  // 3.43). Nothing else is orange.
  static const Color action = Color(0xFFC24A0E);

  // Neutral
  static const Color white = Color(0xFFFFFFFF);
  static const Color gray100 = Color(0xFFEDF0F4);
  static const Color gray200 = Color(0xFFD1D8E0);
  static const Color gray300 = Color(0xFFB8C6D4);
  static const Color gray400 = Color(0xFF6B8FAF); // = steel-blue
  static const Color gray500 = Color(0xFF4A6070);
  static const Color gray600 = Color(0xFF2E3D4A);
  static const Color black = Color(0xFF0A0E14);

  // Surfaces: the page colour separates the sheets (tiles, tables, the bill)
  // that lie on it, so a sheet needs no border and no shadow.
  static const Color page = Color(0xFFE6EBF1);
  static const Color sheet = white;
  static const Color pageDark = navy;
  static const Color sheetDark = navyMid;

  // Status
  static const Color success = forestGreen; // #3B6D11
  static const Color successLight = Color(0xFF5A9E2F);
  static const Color warning = Color(0xFFD4820A);
  static const Color error = Color(0xFFC0392B);
  static const Color info = steelBlue;

  // Status TEXT on a tinted status background — the base status colours above
  // are ~3:1 as small text, so text uses these readable shades instead.
  // Light theme (dark text on a pale tint):
  static const Color warningText = Color(0xFF856404);
  static const Color errorText = Color(0xFF721C24);
  // Dark theme (light text on a deep tint):
  static const Color warningTextOnDark = Color(0xFFFFD56B);
  static const Color errorTextOnDark = Color(0xFFFF8E99);

  // Low stock: fill and text, the same in both themes. Out of stock is white on
  // [error].
  static const Color low = Color(0xFFFFE9A8);
  static const Color onLow = Color(0xFF5F4700);

  // Alert-banner fills (SyncAlertBanner): light / dark.
  static const Color warningBanner = Color(0xFFFFF3CD);
  static const Color warningBannerDark = Color(0xFF423200);
  static const Color errorBanner = Color(0xFFF8D7DA);
  static const Color errorBannerDark = Color(0xFF4A1015);

  // ── Kinds of work ──
  // One colour each, on icons only: the menu's places have them, and an entry of
  // any other menu has the one of its kind. So "the blue one" is a paper wherever
  // it is. A product category is a square, never an icon.
  static const selling = Hue(Color(0xFF1A6E1A), Color(0xFF69C95A)); // green
  static const papers = Hue(Color(0xFF0F48C2), Color(0xFF62A0FF)); // blue
  static const goods = Hue(Color(0xFF7D3FDA), Color(0xFFCDA2FF)); // violet
  static const people = Hue(Color(0xFF9A1184), Color(0xFFFA6CCB)); // pink
  static const shop = Hue(Color(0xFF00707E), Color(0xFF55E3EA)); // teal: money
  static const setup = Hue(Color(0xFF4A545E), gray300); // grey

  // ── Product categories ──
  /// None is orange, yellow or red: those are the main button, low stock and
  /// out of stock.
  static const List<Hue> catPalette = [
    Hue(Color(0xFF3F2DBA), Color(0xFF8E93FF)), // indigo
    Hue(Color(0xFF734869), Color(0xFFBE9BB1)), // plum
    Hue(Color(0xFF9A1192), Color(0xFFF773D8)), // magenta
    Hue(Color(0xFF5B7300), Color(0xFF94B95A)), // olive
    Hue(Color(0xFF0B5A12), Color(0xFFA2EBA3)), // green
    Hue(Color(0xFF40464A), Color(0xFFCCDDEE)), // slate
    Hue(Color(0xFF7D5F48), Color(0xFFD0B49F)), // brown
    Hue(Color(0xFF0D7471), Color(0xFF44D0D1)), // teal
    Hue(Color(0xFF126BB9), Color(0xFF46A4DA)), // sky
    Hue(Color(0xFF8034E0), Color(0xFFCFA3FF)), // violet
  ];

  /// The colour of the category [name], on screen and on the printed label.
  ///
  /// It comes from the name, not from the place in the list: a colour the shop
  /// has learned stays when another category is added or deleted. Two names that
  /// ask for the same one: the earlier in [categories] has it, the later takes
  /// the next free one, so ten categories have ten colours. Only such a later
  /// one can change, when the earlier is deleted. (61: with it the shop's seven
  /// names ask for seven different ones, so none of them ever does.)
  static Hue catColor(String name, List<String> categories) {
    var taken = <int>{};
    var slot = 0;
    for (final c in [...categories, name]) {
      if (taken.length == catPalette.length) taken = {};
      var hash = 0;
      for (final unit in c.codeUnits) {
        hash = (hash * 61 + unit) & 0x7fffffff;
      }
      slot = hash % catPalette.length;
      while (!taken.add(slot)) {
        slot = (slot + 1) % catPalette.length;
      }
      if (c == name) break;
    }
    return catPalette[slot];
  }
}

/// A colour for a small mark or an icon beside a word, in two shades: [deep]
/// for a light surface (white on it reads too), [bright] for a dark one.
class Hue {
  const Hue(this.deep, this.bright);

  final Color deep;
  final Color bright;

  /// The shade for the surface on which text is [ink].
  Color beside(Color ink) => ink.computeLuminance() > 0.3 ? bright : deep;
}
