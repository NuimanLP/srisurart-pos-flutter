// The "#SRI-PRODUCT v1" answer a Gemini Gem / ChatGPT Project gives for a
// product photo (docs/ai-form-fill/instructions.md), as phone apps paste it.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:srisurart_pos/core/utils/ai_product_paste.dart';

const _cats = [
  'เครื่องยนต์',
  'ไฟฟ้า',
  'น้ำมัน',
  'เบรก',
  'ตัวถัง',
  'น้ำยาหล่อเย็น',
  'น้ำยาอเนกประสงค์',
];

AiProductPaste _parse(String text) =>
    parseAiProductPaste(text, categories: _cats);

void main() {
  test("the doc's WD-40 example", () {
    final r = _parse('''
#SRI-PRODUCT v1
PART_NO: 0079567620532
NAME_EN: WD-40 Multi-Use Product 300 ml
NAME_TH: น้ำมันอเนกประสงค์ WD-40 300 มล.
BRAND: WD-40
CATEGORY: น้ำยาอเนกประสงค์
COMPAT: -
CHECK: -
''');
    expect(r.status, AiPasteStatus.ok);
    expect(r.partNo, '0079567620532');
    expect(r.nameEn, 'WD-40 Multi-Use Product 300 ml');
    expect(r.nameTh, 'น้ำมันอเนกประสงค์ WD-40 300 มล.');
    expect(r.brand, 'WD-40');
    expect(r.category, 'น้ำยาอเนกประสงค์');
    expect(r.compat, '');
    expect(r.check, '');
    expect(r.unknownCategory, isNull);
  });

  test('a fenced, bolded, bulleted paste with CRLF and odd keys', () {
    final r = _parse(
      '```text\r\n'
      '#SRI-PRODUCT v1\r\n'
      '**PART_NO:** 8851 234 567 890\r\n'
      '- **NAME_EN**: "Castrol GTX 15W-40 4 L"\r\n'
      '* name_th： น้ำมันเครื่อง คาสตรอล 4 ลิตร  \r\n'
      '  Brand: Castrol\r\n'
      'CATEGORY: น้ำมัน\r\n'
      'COLOR: green\r\n'
      'COMPAT: N/A\r\n'
      'CHECK: ตรวจขนาดบรรจุอีกครั้ง\r\n'
      '```\r\n',
    );
    expect(r.status, AiPasteStatus.ok);
    expect(r.partNo, '8851234567890', reason: 'a digits-only barcode');
    expect(r.nameEn, 'Castrol GTX 15W-40 4 L');
    expect(r.nameTh, 'น้ำมันเครื่อง คาสตรอล 4 ลิตร');
    expect(r.brand, 'Castrol');
    expect(r.category, 'น้ำมัน');
    expect(r.compat, '');
    expect(r.check, 'ตรวจขนาดบรรจุอีกครั้ง');
  });

  test('a ChatGPT-style answer with chatter before and after the block', () {
    final r = _parse('''
Sure! Here is the product information:

```
#SRI-PRODUCT v1
PART_NO: BKR6E-11
NAME_EN: NGK Spark Plug BKR6E-11
NAME_TH: หัวเทียน NGK
BRAND: NGK
CATEGORY: ไฟฟ้า
COMPAT: Toyota Vios 2008-2012
CHECK: -
```

Note: Brand: please double-check the gap.
Let me know if you need anything else!
''');
    expect(r.status, AiPasteStatus.ok);
    expect(r.partNo, 'BKR6E-11', reason: 'a part number keeps its form');
    expect(r.brand, 'NGK', reason: 'text after the block is not read');
    expect(r.category, 'ไฟฟ้า');
    expect(r.compat, 'Toyota Vios 2008-2012');
  });

  test('no header is fine when a known key parsed; first key wins', () {
    final r = _parse('PART_NO: AB 12\nBRAND: Denso\nBRAND: Bosch');
    expect(r.status, AiPasteStatus.ok);
    expect(r.partNo, 'AB 12', reason: 'not digits-only: kept as written');
    expect(r.brand, 'Denso');
  });

  test('a category the shop does not have stays empty, with a warning', () {
    final r = _parse('#SRI-PRODUCT v1\nNAME_EN: Wiper\nCATEGORY: ที่ปัดน้ำฝน');
    expect(r.status, AiPasteStatus.ok);
    expect(r.category, '');
    expect(r.unknownCategory, 'ที่ปัดน้ำฝน');
  });

  test('the category is matched after trim and quotes', () {
    expect(_parse('CATEGORY:  " เบรก " ').category, 'เบรก');
  });

  test('all-dash values are empty', () {
    final r = _parse('''
#SRI-PRODUCT v1
PART_NO: -
NAME_EN: —
NAME_TH: –
BRAND: N/A
CATEGORY: null
COMPAT: None
CHECK: ไม่ทราบ
''');
    expect(r.status, AiPasteStatus.ok);
    for (final v in [
      r.partNo,
      r.nameEn,
      r.nameTh,
      r.brand,
      r.category,
      r.compat,
      r.check,
    ]) {
      expect(v, '');
    }
    expect(r.unknownCategory, isNull);
    expect(r.isEmpty, isTrue);
  });

  test('garbage text is an error', () {
    expect(_parse('hello\nthis is not a product').status, AiPasteStatus.empty);
    expect(_parse('').status, AiPasteStatus.empty);
    expect(_parse('#SRI-PRODUCT v1\n').status, AiPasteStatus.empty);
  });

  test('v2 is unsupported', () {
    final r = _parse('#SRI-PRODUCT v2\nPART_NO: 123\nNAME_EN: X');
    expect(r.status, AiPasteStatus.unsupportedVersion);
    expect(r.partNo, '');
  });

  test('a header written above the code block still reads the block', () {
    final r = _parse(
      '#SRI-PRODUCT v1\n```\nPART_NO: X-1\nBRAND: Denso\n```\nBRAND: Later',
    );
    expect(r.status, AiPasteStatus.ok);
    expect(r.partNo, 'X-1');
    expect(r.brand, 'Denso');
  });

  test('a huge version number is unsupported, not a crash', () {
    expect(
      _parse('#SRI-PRODUCT v99999999999999999999\nNAME_EN: X').status,
      AiPasteStatus.unsupportedVersion,
    );
  });

  test("the copied prompt is the doc's ## คำสั่ง block (no drift)", () {
    final doc = File(
      '../docs/ai-form-fill/instructions.md',
    ).readAsStringSync().replaceAll('\r\n', '\n');
    final start = doc.indexOf('```text\n', doc.indexOf('## คำสั่ง')) + 8;
    final block = doc.substring(start, doc.indexOf('\n```', start));
    expect(aiProductPrompt(_cats), block);
  });

  test('the prompt names the live categories', () {
    expect(
      aiProductPrompt(['เบรก', ' ไฟฟ้า ']),
      contains('CATEGORY: <exactly one of: เบรก | ไฟฟ้า ; if none fits ->'),
    );
  });

  test('values are capped', () {
    final r = _parse('NAME_EN: ${'x' * 500}');
    expect(r.nameEn.length, aiPasteMaxLength);
  });
}
