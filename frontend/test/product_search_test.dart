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
  _p('HN-15412-KVB', 'Oil Filter', 'กรองน้ำมันเครื่อง', 'Honda OEM', 'Honda City, Honda Jazz'),
  _p('BP-HLX', 'Brake Pad Set', 'ผ้าเบรกชุด', 'Bendix', 'Toyota Hilux 2015+, Toyota Fortuner'),
  _p('CL-4JJ1', 'Clutch Disc', 'แผ่นคลัตช์', 'Exedy', 'Isuzu D-Max, Isuzu MU-X'),
  _p('MZ-200', 'Air Filter', 'กรองอากาศ', 'Denso', 'Mazda 3'),
  _p('MZ-300', 'Wiper', 'ใบปัดน้ำฝน', 'Bosch', 'Mazda 2'),
  _p('TH-1', 'Mirror', 'กระจกมองข้างไฮลักซ์', 'AAA', null),
];

List<String> _find(String q) {
  final s = ProductSearch(q);
  return [
    for (final p in _products)
      if (s.matches(p)) p.partNo,
  ];
}

void main() {
  test('an empty or blank query matches everything', () {
    expect(_find(''), hasLength(_products.length));
    expect(_find('   '), hasLength(_products.length));
    expect(ProductSearch(' ').isEmpty, isTrue);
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
    for (final q in ['ผ้าเบรก hilux', 'hilux ผ้าเบรก', 'ผ้าเบรกไฮลักซ์', 'brake ไฮลักซ์']) {
      expect(_find(q), ['BP-HLX'], reason: q);
    }
    expect(_find('ผ้าเบรก city'), isEmpty);
  });

  test('separators do not matter', () {
    for (final q in ['dmax', 'D-Max', 'd max', 'mux', 'MU-X']) {
      expect(_find(q), ['CL-4JJ1'], reason: q);
    }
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

  test('no match', () {
    expect(_find('ไม่มีของนี้'), isEmpty);
  });
}
