// One search box over name, Thai name, part number, brand and vehicle model.

import 'package:flutter_test/flutter_test.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/domain/search/product_search.dart';

ProductRow _p(
  String partNo,
  String name,
  String nameTH,
  String brand,
  String? compat,
) => ProductRow(
  id: partNo,
  partNo: partNo,
  name: name,
  nameTH: nameTH,
  category: 'x',
  brand: brand,
  price: 1,
  cost: 1,
  stock: 1,
  minStock: 0,
  compat: compat,
);

final _products = [
  _p(
    'HN-15412-KVB',
    'Oil Filter',
    'กรองน้ำมันเครื่อง',
    'Honda OEM',
    'Honda City, Honda Jazz',
  ),
  _p(
    'BP-HLX',
    'Brake Pad Set',
    'ผ้าเบรกชุด',
    'Bendix',
    'Toyota Hilux 2015+, Toyota Fortuner',
  ),
  _p(
    'CL-4JJ1',
    'Clutch Disc',
    'แผ่นคลัตช์',
    'Exedy',
    'Isuzu D-Max, Isuzu MU-X',
  ),
  _p('MZ-200', 'Air Filter', 'กรองอากาศ', 'Denso', 'Mazda 3'),
  _p('MZ-300', 'Wiper', 'ใบปัดน้ำฝน', 'Bosch', 'Mazda 2'),
  _p('TH-1', 'Mirror', 'กระจกมองข้างไฮลักซ์', 'AAA', null),
];

final _index = ProductSearchIndex(_products);

List<String> _find(String q) => [for (final p in _index.search(q)) p.partNo];

/// Whether [query] finds a product called [name] (Thai name when Thai).
bool _hits(String query, String name, {String? compat}) => ProductSearchIndex([
  _p('ZZ', name, '', 'AAA', compat),
]).search(query).isNotEmpty;

void main() {
  test('an empty or blank query matches everything', () {
    expect(_find(''), hasLength(_products.length));
    expect(_find('   '), hasLength(_products.length));
  });

  test('matches each field on its own', () {
    expect(_find('clutch'), ['CL-4JJ1']); // English name
    expect(_find('คลัตช์'), ['CL-4JJ1']); // Thai name
    expect(_find('4jj1'), ['CL-4JJ1']); // part number
    expect(_find('BENDIX'), ['BP-HLX']); // brand
    expect(_find('Honda City'), ['HN-15412-KVB']); // vehicle
  });

  test('Thai spellings of a car model', () {
    for (final q in ['ไฮลักซ์', 'ไฮลัก', 'ไฮลักส์', 'hilux', 'Toyota Hilux']) {
      expect(_find(q), contains('BP-HLX'), reason: q);
    }
    for (final q in ['ดีแม็ก', 'ดีแม็กซ์', 'ดีแมค', 'อีซูซุ', 'อีซูซุดีแม็ก']) {
      expect(_find(q), ['CL-4JJ1'], reason: q);
    }
    expect(_find('ฮอนด้า ซิตี้'), ['HN-15412-KVB']);
    expect(_find('แจ๊ส'), ['HN-15412-KVB']);
    // The other way round: English query, Thai model in the product name.
    expect(_find('hilux'), contains('TH-1'));
  });

  test('a half-typed Thai or English model already finds it', () {
    expect(_find('ไฮลั'), contains('BP-HLX'));
    expect(_find('ฟอร์จู'), ['BP-HLX']);
    // Every step while typing ไฮลักซ์ and อีซูซุดีแม็กซ์ keeps the match.
    for (final q in ['ไฮลัก', 'ไฮลักซ', 'ไฮลักซ์']) {
      expect(_find(q), contains('BP-HLX'), reason: q);
    }
    for (final q in ['อีซูซุดีแม็ก', 'อีซูซุดีแม็กซ', 'อีซูซุดีแม็กซ์']) {
      expect(_find(q), ['CL-4JJ1'], reason: q);
    }
    expect(_find('hil'), containsAll(['BP-HLX', 'TH-1']));
  });

  test('part and car together, spaced or not, in any order', () {
    for (final q in [
      'ผ้าเบรก hilux',
      'hilux ผ้าเบรก',
      'ผ้าเบรกไฮลักซ์',
      'brake ไฮลักซ์',
    ]) {
      expect(_find(q), ['BP-HLX'], reason: q);
    }
    expect(_find('ผ้าเบรก city'), isEmpty);
  });

  test('separators do not matter', () {
    for (final q in ['dmax', 'D-Max', 'd max', 'mux', 'MU-X']) {
      expect(_find(q), ['CL-4JJ1'], reason: q);
    }
    expect(_hits('d max', 'ลูกปืน D Max'), isTrue);
    expect(_hits('ดีแม็ก', 'ลูกปืน D Max'), isTrue);
    expect(_hits('มิวเอ็กซ์', 'ลูกปืน MU X'), isTrue);
    expect(_find('hn15412'), ['HN-15412-KVB']);
    expect(_find('HN-15412-KVB'), ['HN-15412-KVB']);
  });

  test('a short number stays with the word before it', () {
    // MZ-200 fits a Mazda 3; its "2" must not make it a Mazda 2 part.
    expect(_find('Mazda 2'), ['MZ-300']);
    expect(_find('มาสด้า 2'), ['MZ-300']);
    expect(_find('มาสด้า2'), ['MZ-300']);
    expect(_find('mazda'), ['MZ-200', 'MZ-300']);
  });

  test('a wrong car is not found across a space or inside a word', () {
    expect(_hits('ford', 'Oil Filter for D-Max'), isFalse);
    expect(_hits('ฟอร์ด', 'Oil Filter for D-Max'), isFalse);
    expect(_hits('revo', 'Lancer Evo'), isFalse);
    expect(_hits('รีโว่', 'Lancer Evo'), isFalse);
    expect(_hits('ซิตี้', 'Battery capacity 60'), isFalse);
    expect(_hits('city', 'Battery capacity 60'), isFalse);
    expect(_hits('ford', 'Ford Ranger'), isTrue);
    expect(_hits('ฟอร์ด', 'กรอง(Ford)'), isTrue);
    // A typed piece of a part number still counts.
    expect(
      ProductSearchIndex([_p('XCITY9', 'Mirror', '', '', null)]).search('city'),
      isNotEmpty,
    );
  });

  test('Mazda models are numbers of their own', () {
    for (final q in ['mazda 2', 'mazda2', 'มาสด้า 2']) {
      expect(_hits(q, 'x', compat: 'Mazda 2012 BT-50'), isFalse, reason: q);
      expect(_hits(q, 'x', compat: 'Mazda 323'), isFalse, reason: q);
      expect(_hits(q, 'x', compat: 'Mazda 2.5 V6'), isFalse, reason: q);
      expect(_hits(q, 'x', compat: 'MAZDA2'), isTrue, reason: q);
      expect(_hits(q, 'x', compat: 'Mazda 2 2015'), isTrue, reason: q);
    }
    for (final c in [
      'Mazda 2/3',
      'Mazda 2, 3',
      'Mazda 2, Mazda 3',
      'มาสด้า 2 และ 3',
    ]) {
      expect(_hits('mazda 3', 'x', compat: c), isTrue, reason: c);
      expect(_hits('mazda 2', 'x', compat: c), isTrue, reason: c);
    }
    expect(_hits('mazda 3', 'x', compat: 'Mazda 2, Isuzu 3 ตัน'), isFalse);
  });

  test('after any other word a number is just a word', () {
    expect(_hits('แบตเตอรี่ 60', 'แบตเตอรี่ 12V 60Ah'), isTrue);
    expect(_hits('น้ำมันเครื่อง 4', 'น้ำมันเครื่อง PTT 4 ลิตร'), isTrue);
    for (final q in ['honda 1', 'honda 15', 'honda 154']) {
      expect(_find(q), ['HN-15412-KVB'], reason: q);
    }
  });

  test('Thai glued to Latin, and น้ำ typed in the wrong order', () {
    expect(_hits('ผ้าเบรกdmax', 'ผ้าเบรก', compat: 'Isuzu D-Max'), isTrue);
    expect(_hits('ลูกปืน6203', 'ลูกปืน NSK 6203'), isTrue);
    expect(_find('นำ\u0E49มัน'), ['HN-15412-KVB']); // sara am before the tone
    expect(_find('น\u0E49\u0E4D\u0E32มัน'), ['HN-15412-KVB']); // split in two
    // ...and when the product was entered that way.
    expect(_hits('น้ำมัน', 'กรองนำ\u0E49มัน'), isTrue);
  });

  test('CR-V, March and BT-50 in Thai', () {
    expect(_hits('ซีอาร์วี', 'x', compat: 'Honda CR-V'), isTrue);
    expect(_hits('crv', 'x', compat: 'Honda CR-V'), isTrue);
    expect(_hits('มาร์ช', 'x', compat: 'Nissan March'), isTrue);
    for (final q in ['บีที50', 'บีที 50', 'bt50', 'BT 50']) {
      expect(_hits(q, 'x', compat: 'Mazda BT-50'), isTrue, reason: q);
      expect(_hits(q, 'x', compat: 'Mazda BT-500'), isFalse, reason: q);
    }
  });

  test('the same query again returns the remembered list', () {
    expect(identical(_index.search('hilux'), _index.search('hilux')), isTrue);
    expect(_find('hilux'), isNot(_find('clutch')));
  });

  // The rule for replacing the two old searches: nothing they find is lost,
  // apart from the wrong cars left out on purpose.
  test('everything the old searches found is still found', () {
    final products = [
      ..._products,
      _p(
        'GS-60',
        'Battery capacity 60',
        'แบตเตอรี่ 12V 60Ah',
        'GS Yuasa',
        'Universal',
      ),
      _p(
        'PTT-4L',
        'Oil Filter for D-Max',
        'น้ำมันเครื่อง PTT 4 ลิตร',
        'PTT',
        'Isuzu D Max',
      ),
      _p(
        'TY/13101.0L',
        'LED Max 12v-24v',
        'กรองนำ\u0E49มัน 1.5 ลิตร',
        '3M',
        'Lancer Evo',
      ),
      _p(
        'MZ-BT',
        'Wheel  Bearing',
        'ลูกปืนล้อหน้า(คู่)',
        'NSK',
        'Mazda 2012 BT-50, Mazda 2/3, Mazda 2, 3',
      ),
      _p(
        'XCITY9',
        'Mirror + Bracket',
        'กระจก 5%',
        '-',
        'Honda CR-V / HR-V; Nissan March',
      ),
      _p(
        '4J',
        '4-stroke 10W-40',
        'มาสด้า 2 ของแท้',
        'Ford',
        'ฟอร์ด เรนเจอร์ T6',
      ),
    ];
    final index = ProductSearchIndex(products);

    bool old(ProductRow p, String q) =>
        p.name.toLowerCase().contains(q) ||
        p.nameTH.contains(q) ||
        p.partNo.toLowerCase().contains(q) ||
        (p.compat ?? '').toLowerCase().contains(q);

    // On purpose: a whole English vehicle name that the product only has
    // inside a longer word, and a Mazda model that is the start of a year.
    final names = RegExp(
      r'(?<![a-z])(city|revo|ford|d[ -]?max|cr[ -]?v|mu[ -]?x)(?![a-z])',
    );
    bool onPurpose(ProductRow p, String q) {
      final text = '${p.name}\n${p.nameTH}\n${p.compat}'.toLowerCase();
      return names
              .allMatches(q)
              .any((m) => RegExp('[a-z]${m[1]}|${m[1]}[a-z]').hasMatch(text)) ||
          (RegExp(r'mazda \d{1,2}$').hasMatch(q) &&
              RegExp(r'mazda \d{3}').hasMatch(text));
    }

    final queries = {
      for (final p in products)
        for (final f in [p.name, p.nameTH, p.partNo, p.compat ?? ''])
          for (var i = 0; i < f.length; i++)
            for (var j = i + 1; j <= f.length; j++)
              f.substring(i, j).toLowerCase().trim(),
    }..remove('');
    expect(queries.length, greaterThan(3000));

    final lost = <String>[], left = <String>{};
    for (final q in queries) {
      final found = index.search(q).toSet();
      for (final p in products) {
        if (!old(p, q) || found.contains(p)) continue;
        onPurpose(p, q) ? left.add(q) : lost.add('"$q" -> ${p.partNo}');
      }
    }
    expect(lost, isEmpty);
    expect(left, containsAll(['city', 'd max', 'mazda 20']));
  });

  test('a big list stays fast', () {
    final index = ProductSearchIndex([
      for (var i = 0; i < 2000; i++) _products[i % _products.length],
    ]);
    final watch = Stopwatch()..start();
    for (final q in ['ผ', 'ผ้', 'ผ้าเบรก', 'ผ้าเบรก h', 'ผ้าเบรก hilux']) {
      index.search(q);
    }
    // Generous: about 5 ms on a PC. Guards against per-product parsing.
    expect(watch.elapsedMilliseconds, lessThan(500));
  });

  test('no match', () {
    expect(_find('ไม่มีของนี้'), isEmpty);
  });
}
