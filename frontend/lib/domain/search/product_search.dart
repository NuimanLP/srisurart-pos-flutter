// ProductSearchIndex — one query over a product's Thai name, English name,
// part number, brand and vehicle models (`compat`, free text such as
// "Toyota Hilux 2015+, Isuzu D-Max").
//
// Before this, checkout matched name/nameTH/partNo and the vehicle screen
// matched `compat`, each as one lower-cased substring. Whatever they find is
// still found here, except the wrong cars listed under "Vehicles". On top:
//   • words may be spread over fields, in any order ("ผ้าเบรก hilux");
//   • "-", "." and "/", and a space between a letter and a digit, do not
//     matter ("hn15412" = "HN-15412");
//   • a Thai word glued to a Latin one is two words ("ผ้าเบรกdmax");
//   • น้ำ typed in the wrong order ("นำ้") is still น้ำ.
//
// Vehicles:
//   • a make or model may be typed in Thai or English, also glued to another
//     Thai word ("ผ้าเบรกไฮลักซ์") or half typed ("ไฮลั");
//   • an English one must be a word of its own, so "city" does not find
//     "capacity" and "revo" does not find "Lancer Evo";
//   • a make whose models are bare numbers keeps the number: "mazda 2" finds
//     "Mazda 2/3" but not "Mazda 2012". Any other number is just a word.

import '../../data/db/database.dart';

/// Spellings that mean the same make or model: English first, then Thai. A
/// "-" stands for "-", a space, "." or "/", or nothing ("d-max": "D Max",
/// "dmax").
const _vehicles = <List<String>>[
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
  ['cr-v', 'ซีอาร์วี', 'ซีอาวี'],
  [
    'd-max',
    'ดีแม็กซ์',
    'ดีแม็ก',
    'ดีแม็ค',
    'ดีแมกซ์',
    'ดีแมก',
    'ดีแมค',
    'ดีแม๊ก',
  ],
  ['mu-x', 'มิวเอ็กซ์', 'มิวเอ๊กซ์', 'มิวเอกซ์', 'เอ็มยูเอ็กซ์'],
  ['ranger', 'เรนเจอร์', 'แรนเจอร์'],
  ['everest', 'เอเวอเรสต์', 'เอเวอร์เรสต์', 'เอเวอเรส'],
  ['triton', 'ไทรทัน', 'ไตรตัน', 'ไทรตัน', 'ไตรทัน'],
  ['pajero', 'ปาเจโร่', 'ปาเจโร'],
  ['navara', 'นาวาร่า', 'นาวารา'],
  ['almera', 'อัลเมร่า', 'อัลเมรา'],
  ['march', 'มาร์ช', 'มาร์ซ'],
  ['swift', 'สวิฟท์', 'สวิฟต์', 'สวิฟ'],
  ['bt-50', 'บีที-50', 'บีทีห้าสิบ'],
];

/// Makes whose models are bare numbers (Mazda 2, Mazda 3).
const _numberedMakes = {'mazda'};

/// Shortest text that may stand for a half-typed vehicle name.
const _minPrefix = 3;

/// A normalised product list. Normalising is the slow part, so build this once
/// when the list changes and keep it; [search] is then cheap to call from
/// `build` (the last query's result is remembered).
class ProductSearchIndex {
  ProductSearchIndex(Iterable<ProductRow> products)
    : _entries = [for (final p in products) _Entry(p)];

  final List<_Entry> _entries;
  String? _lastQuery;
  List<ProductRow> _lastResult = const [];

  /// The matching products in list order; all of them for a blank query.
  List<ProductRow> search(String query) {
    if (query != _lastQuery) {
      final terms = _parse(query);
      _lastResult = List.unmodifiable([
        for (final e in _entries)
          if (terms.every((t) => t.matches(e))) e.product,
      ]);
      _lastQuery = query;
    }
    return _lastResult;
  }
}

/// One product's searchable text, one field per line so that nothing matches
/// across two fields.
class _Entry {
  _Entry(this.product) : partNo = product.partNo.toLowerCase() {
    final fields = [
      for (final f in [
        product.name,
        product.nameTH,
        product.partNo,
        product.brand,
        product.compat ?? '',
      ])
        f.toLowerCase().replaceAll(_spaces, ' '),
    ];
    final raw = fields.join('\n');
    final ordered = _orderThai(raw);
    text = ordered == raw ? raw : '$raw\n$ordered';
    compact = _compact(text);
  }

  final ProductRow product;
  final String partNo;
  late final String text;
  late final String compact;
}

/// One part of a query. A product must match all of them.
class _Term {
  _Term(this.word, {this.vehicle, this.anywhere = true})
    : _compactWord = _compact(word);

  /// As typed.
  final String word;
  final String _compactWord;

  /// Every spelling of the vehicle(s) [word] names or begins.
  final RegExp? vehicle;

  /// False when [word] is itself a complete vehicle name: then only a word of
  /// its own counts (or any piece of a part number).
  final bool anywhere;

  bool matches(_Entry e) =>
      (anywhere
          ? e.text.contains(word) ||
                (_compactWord.isNotEmpty && e.compact.contains(_compactWord))
          : e.partNo.contains(word)) ||
      (vehicle != null && _namesIn(vehicle!, e.text).isNotEmpty);
}

final _spaces = RegExp(r'\s+');

/// "D-Max" → "dmax", "PTT 4 ลิตร" → "ptt4ลิตร"; "for D" keeps its space.
String _compact(String s) => s
    .replaceAll(_separators, '')
    .replaceAllMapped(_letterDigitSpace, (m) => m[1] ?? m[2]!);
final _separators = RegExp(r'[\-./]');
final _letterDigitSpace = RegExp(
  r'([a-z\u0E00-\u0E7F]) (?=\d)|(\d) (?=[a-z\u0E00-\u0E7F])',
);

/// Puts sara am after the tone mark ("นำ้" → "น้ำ") and joins a split one.
String _orderThai(String s) => s
    .replaceAll('\u0E4D\u0E32', '\u0E33')
    .replaceAllMapped(_splitSaraAm, (m) => '${m[1]}\u0E33')
    .replaceAllMapped(_earlySaraAm, (m) => '${m[1]}\u0E33');
final _splitSaraAm = RegExp('\u0E4D([\u0E48-\u0E4B])\u0E32');
final _earlySaraAm = RegExp('\u0E33([\u0E48-\u0E4B])');

final _thai = RegExp(r'[\u0E00-\u0E7F]');

/// [spelling] as a pattern. English must be a word of its own (its start is
/// checked by [_namesIn]); Thai has no spaces between words, so it may sit
/// anywhere.
String _pattern(String spelling) {
  final body = spelling.split('-').map(RegExp.escape).join(r'[ \-./]?');
  final end = spelling.endsWith('0') ? r'(?!\d)' : '(?![a-z])';
  return _thai.hasMatch(spelling)
      ? (spelling.endsWith('0') ? '$body$end' : body)
      : '$body$end';
}

/// Where [names] match in [text], but never from the middle of an English
/// word. Not a lookbehind: Safari has that only from 16.4, and throws on it.
Iterable<RegExpMatch> _namesIn(RegExp names, String text) sync* {
  var from = 0;
  while (true) {
    final m = names.allMatches(text, from).firstOrNull;
    if (m == null) return;
    final inside =
        m.start > 0 &&
        _twoLetters.hasMatch(text.substring(m.start - 1, m.start + 1));
    if (!inside) yield m;
    from = inside ? m.start + 1 : m.end;
  }
}

final _twoLetters = RegExp(r'^[a-z]{2}$');

String _anyOf(Iterable<String> spellings) =>
    '(?:${spellings.map(_pattern).join('|')})';

/// Every full vehicle name, longest first, with the number of a numbered make
/// as part of it: group 1 the name, group 2 the number.
final _inQuery = () {
  final all = [for (final g in _vehicles) ...g]
    ..sort((a, b) => b.length.compareTo(a.length));
  final numbered = [
    for (final g in _vehicles)
      if (_numberedMakes.contains(g.first)) ...g,
  ];
  // A numbered make may have its number glued on ("mazda2").
  return RegExp(
    '(${_anyOf(numbered)})[ \\-]?(\\d{1,2})(?![.]?\\d)|(${_anyOf(all)})',
  );
}();

/// A Thai letter before a Latin letter or digit, or the other way round.
final _scriptEdge = RegExp(
  r'[\u0E00-\u0E7F](?=[a-z0-9])|[a-z0-9](?=[\u0E00-\u0E7F])',
);
final _loneThai = RegExp(r'^[\u0E00-\u0E7F]$');

List<_Term> _parse(String query) {
  final q = _orderThai(query.toLowerCase().replaceAll(_spaces, ' ').trim());
  final terms = <_Term>[];
  var from = 0;
  for (final m in _namesIn(_inQuery, q)) {
    _addWords(terms, q.substring(from, m.start), afterVehicle: from > 0);
    terms.add(_vehicleTerm(m));
    from = m.end;
  }
  _addWords(terms, q.substring(from), afterVehicle: from > 0);
  return terms;
}

/// The words between two vehicle names. A lone Thai letter right after a name
/// is the next spelling half typed ("ดีแม็ก", "ดีแม็กซ", "ดีแม็กซ์"): dropped,
/// so results do not blink away.
void _addWords(List<_Term> terms, String part, {required bool afterVehicle}) {
  final words = part
      .replaceAllMapped(_scriptEdge, (m) => '${m[0]} ')
      .split(' ');
  for (final (i, w) in words.indexed) {
    if (w.isEmpty || (i == 0 && afterVehicle && _loneThai.hasMatch(w))) {
      continue;
    }
    terms.add(_Term(w, vehicle: _begunBy(w)));
  }
}

/// The vehicles whose name starts with [word], or null.
RegExp? _begunBy(String word) {
  final c = _compact(word);
  if (c.length < _minPrefix) return null;
  final spellings = [
    for (final g in _vehicles)
      if (g.any((s) => _compact(s).startsWith(c))) ...g,
  ];
  return spellings.isEmpty ? null : RegExp(_anyOf(spellings));
}

_Term _vehicleTerm(RegExpMatch m) {
  final number = m[2];
  final name = m[1] ?? m[3]!;
  final group = _vehicles.firstWhere(
    (g) => RegExp('^${_anyOf(g)}\$').hasMatch(name),
  );
  final any = _anyOf(group);
  return _Term(
    m[0]!,
    anywhere: false,
    // "mazda 3" also reads "Mazda 2/3" and "Mazda 2, 3", but not "Mazda 323"
    // or the engine size in "Mazda 3.0".
    vehicle: RegExp(
      number == null
          ? any
          : '$any[ \\-(]*(?:\\d{1,4} ?(?:[,/&+]|และ|หรือ) ?)*'
                '$number(?![.]?\\d)',
    ),
  );
}
