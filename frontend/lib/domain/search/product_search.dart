// ProductSearch — one query over a product's Thai name, English name, part
// number, brand and vehicle models (`compat`, free text such as
// "Toyota Hilux 2015+, Isuzu D-Max").
//
// Before this, checkout matched name/nameTH/partNo and the vehicle screen
// matched `compat`, each as one lower-cased substring. Everything those two
// find is still found here. On top of that:
//   • words may be spread over fields, in any order ("ผ้าเบรก hilux");
//   • "-", "." and "/" do not matter ("dmax" = "D-Max", "hn15412" = "HN-15412");
//   • car makes and models may be typed in Thai or English, also glued to
//     another Thai word ("ผ้าเบรกไฮลักซ์") or half typed ("ไฮลั");
//   • a short number stays tied to the word before it, so "Mazda 2" does not
//     find a Mazda 3 part whose part number happens to contain a 2.

import '../../data/db/database.dart';

/// Spellings that mean the same make or model. First entry: the usual English.
const _vehicleSpellings = <List<String>>[
  // Makes
  ['toyota', 'โตโยต้า', 'โตโยตา'],
  ['honda', 'ฮอนด้า', 'ฮอนดา'],
  ['isuzu', 'อีซูซุ', 'อีซุซุ', 'อิซูซุ', 'อีซูสุ'],
  ['nissan', 'นิสสัน', 'นิสัน'],
  ['mazda', 'มาสด้า', 'มาสดา', 'มาซด้า'],
  ['mitsubishi', 'มิตซูบิชิ', 'มิตซูบิซิ', 'มิตซู', 'มิตซุ'],
  ['ford', 'ฟอร์ด'],
  ['suzuki', 'ซูซูกิ', 'ซุซุกิ'],
  ['chevrolet', 'เชฟโรเลต', 'เชฟโรเล็ต', 'เชฟโรเลท'],
  // Models
  ['hilux', 'ไฮลักซ์', 'ไฮลักส์', 'ไฮลัก', 'ไฮลั๊กซ์', 'ไฮลุกซ์'],
  ['revo', 'รีโว่', 'รีโว้', 'รีโว'],
  ['vigo', 'วีโก้', 'วีโก่', 'วีโก', 'วิโก้'],
  ['vios', 'วีออส', 'วิออส'],
  ['fortuner', 'ฟอร์จูนเนอร์', 'ฟอร์จูนเนอ', 'ฟอจูนเนอร์'],
  ['yaris', 'ยาริส'],
  ['altis', 'อัลติส', 'อัลทิส'],
  ['camry', 'คัมรี่', 'แคมรี่', 'คัมรี'],
  ['city', 'ซิตี้', 'ซิตี'],
  ['civic', 'ซีวิค', 'ซีวิก', 'ซิวิค'],
  ['jazz', 'แจ๊ส', 'แจ๊ซ', 'แจ๊สซ์', 'แจส'],
  ['accord', 'แอคคอร์ด', 'แอ็คคอร์ด', 'แอคคอด'],
  ['d-max', 'ดีแม็กซ์', 'ดีแม็ก', 'ดีแม็ค', 'ดีแมกซ์', 'ดีแมก', 'ดีแมค', 'ดีแม๊ก'],
  ['mu-x', 'มิวเอ็กซ์', 'มิวเอ๊กซ์', 'มิวเอกซ์', 'เอ็มยูเอ็กซ์'],
  ['ranger', 'เรนเจอร์', 'แรนเจอร์'],
  ['everest', 'เอเวอเรสต์', 'เอเวอร์เรสต์', 'เอเวอเรส'],
  ['triton', 'ไทรทัน', 'ไตรตัน', 'ไทรตัน', 'ไตรทัน'],
  ['pajero', 'ปาเจโร่', 'ปาเจโร'],
  ['navara', 'นาวาร่า', 'นาวารา'],
  ['almera', 'อัลเมร่า', 'อัลเมรา'],
  ['swift', 'สวิฟท์', 'สวิฟต์', 'สวิฟ'],
];

/// Shortest text that may stand for a half-typed vehicle name.
const _minPrefix = 3;

/// Any full Thai spelling, longest first, to cut it out of a Thai phrase.
final _thaiSpelling = () {
  final all = [for (final g in _vehicleSpellings) ...g.skip(1)]
    ..sort((a, b) => b.length.compareTo(a.length));
  return RegExp(all.map(RegExp.escape).join('|'));
}();

final _spaces = RegExp(r'\s+');
final _loneThai = RegExp(r'^[\u0E00-\u0E7F]$');
final _shortNumber = RegExp(r'^\d{1,2}$');

/// Drops the separators people leave out: "D-Max" → "dmax".
String _compact(String s) => s.replaceAll(RegExp(r'[\s\-./]'), '');

/// A parsed query. Build it once per query, then call [matches] per product.
class ProductSearch {
  ProductSearch(String query) : _terms = _parse(query);

  /// Each term is the list of spellings that satisfy it.
  final List<List<String>> _terms;

  /// True for an empty query: every product matches.
  bool get isEmpty => _terms.isEmpty;

  bool matches(ProductRow p) {
    if (isEmpty) return true;
    final fields = [
      for (final f in [p.name, p.nameTH, p.partNo, p.brand, p.compat ?? ''])
        f.toLowerCase(),
    ];
    final compact = [for (final f in fields) _compact(f)];
    bool found(String term) {
      final c = _compact(term);
      return fields.any((f) => f.contains(term)) ||
          (c.isNotEmpty && compact.any((f) => f.contains(c)));
    }

    return _terms.every((spellings) => spellings.any(found));
  }

  static List<List<String>> _parse(String query) {
    final words = [
      for (final w in query.toLowerCase().trim().split(_spaces))
        if (w.isNotEmpty) ..._cutVehicles(w),
    ];
    final terms = <List<String>>[];
    for (final w in words) {
      if (terms.isNotEmpty && _shortNumber.hasMatch(w)) {
        terms.last = [for (final s in terms.last) '$s $w'];
      } else {
        terms.add(_spellingsOf(w));
      }
    }
    return terms;
  }

  /// "ผ้าเบรกไฮลักซ์" → "ผ้าเบรก", "ไฮลักซ์". A word that only names or begins
  /// a vehicle stays whole, and a lone trailing Thai letter (the next spelling
  /// half typed: "อีซูซุดีแม็กซ") is dropped, so results do not blink away.
  static Iterable<String> _cutVehicles(String word) {
    if (_spellingsOf(word).length > 1) return [word];
    return word
        .replaceAllMapped(_thaiSpelling, (m) => ' ${m[0]} ')
        .trim()
        .split(_spaces)
        .where((w) => w == word || !_loneThai.hasMatch(w));
  }

  /// [word] itself, plus every spelling of the vehicles it names or begins.
  static List<String> _spellingsOf(String word) {
    final c = _compact(word);
    return {
      word,
      if (c.length >= _minPrefix)
        for (final group in _vehicleSpellings)
          if (group.any((s) => _compact(s).startsWith(c))) ...group,
    }.toList();
  }
}
