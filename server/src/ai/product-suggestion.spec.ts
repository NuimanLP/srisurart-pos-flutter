import { describe, expect, it } from 'vitest';
import {
  parseSuggestion,
  promptCategories,
  suggestionPrompt,
  suggestionSchema,
} from './product-suggestion.js';

const CATS = ['เบรก', 'ไฟฟ้า', 'น้ำมัน'];
const answer = (over: Record<string, unknown> = {}) =>
  JSON.stringify({
    name_en: 'Brake Fluid DOT 3 500 ml',
    name_th: 'น้ำมันเบรก 500 มล.',
    name_th_printed: true,
    brand: 'Bardahl',
    category: 'เบรก',
    compat: 'Toyota Hilux Revo 2015-2020',
    compat_printed: true,
    part_no: null,
    barcode: null,
    unsure: [],
    ...over,
  });
/** Without `compat` in `unsure`: it is always there, and has tests of its own. */
const parse = (over: Record<string, unknown> = {}) => {
  const r = parseSuggestion(answer(over), CATS)!;
  return { ...r, unsure: r.unsure.filter((f) => f !== 'compat') };
};

describe('parseSuggestion', () => {
  it('returns the five fields under their POST /products names, and nothing else', () => {
    expect(parseSuggestion(answer({ price: '1.00', extra: 'x' }), CATS)).toEqual({
      name: 'Brake Fluid DOT 3 500 ml',
      nameTH: 'น้ำมันเบรก 500 มล.',
      brand: 'Bardahl',
      category: 'เบรก',
      compat: 'Toyota Hilux Revo 2015-2020',
      unsure: ['compat'],
    });
  });

  it('never returns a part number or barcode, wherever the model put it', () => {
    // The real misreading: 00279-000T4 on the box, 00279-00074 in the answer.
    const r = parse({
      name_en: 'Toyota ATF TYPE IV 00279-00074 946 ml',
      name_th: 'น้ำมันเกียร์ 08886025005',
      brand: 'TOYOTA 0027900074',
      part_no: '00279-00074',
      barcode: '0 08886 02500 5',
    });
    expect(r).toMatchObject({
      name: 'Toyota ATF TYPE IV 946 ml',
      nameTH: 'น้ำมันเกียร์',
      brand: 'TOYOTA',
    });
    expect(r.unsure).toEqual(['name', 'nameTH', 'brand']);
    expect(JSON.stringify(r)).not.toMatch(/\d{5}/);
  });

  it('removes a short code the model read as the part number', () => {
    const r = parse({ name_en: 'NGK R11GV', brand: 'NGK', part_no: 'R11GV' });
    expect(r.name).toBe('NGK');
    expect(r.unsure).toContain('name');
  });

  it('keeps sizes, oil grades and the brand, and flags a word that may be a model number', () => {
    expect(parse({ name_en: 'PERFORMA 0W-30 4L 1000 ml', part_no: '0W-30' })).toMatchObject({
      name: 'PERFORMA 0W-30 4L 1000 ml',
      unsure: [],
    });
    expect(parse({ name_en: 'WD-40 Spray 300 ml', brand: 'WD-40', part_no: 'WD-40' })).toMatchObject({
      name: 'WD-40 Spray 300 ml',
      brand: 'WD-40',
      // Kept, but nothing here can tell a brand with digits from a part number.
      unsure: ['name', 'brand'],
    });
    expect(parse({ name_en: 'Spark Plug BR8ES' })).toMatchObject({
      name: 'Spark Plug BR8ES',
      unsure: ['name'],
    });
  });

  it('takes the part number out of the brand too, and out of the name it would have shielded', () => {
    const r = parse({ name_en: 'NGK BR8ES Spark Plug', name_th: 'หัวเทียน BR8ES', brand: 'NGK BR8ES', part_no: 'BR8ES' });
    expect(r).toMatchObject({ name: 'NGK Spark Plug', nameTH: 'หัวเทียน', brand: 'NGK' });
    expect(r.unsure).toEqual(['name', 'nameTH', 'brand']);
  });

  it('flags a brand that looks like a code, everywhere it is kept', () => {
    for (const part_no of ['K20PR-U11', null]) {
      const r = parse({ name_en: 'K20PR-U11 Spark Plug', name_th: 'หัวเทียน K20PR-U11', brand: 'K20PR-U11', part_no });
      expect(r.unsure).toEqual(['name', 'nameTH', 'brand']);
    }
    expect(parse({ brand: '90915-10001' })).toMatchObject({ brand: null, unsure: ['brand'] });
    expect(parse({ name_en: '3M Tape', brand: '3M' })).toMatchObject({ brand: '3M', unsure: [] });
  });

  it('reads a run of digit groups as one code, but not a size', () => {
    const name = (name_en: string, part_no: string | null = null) => {
      const r = parse({ name_en, part_no });
      return [r.name, r.unsure.includes('name')];
    };
    expect(name('Filter 1234 5678 9012')).toEqual(['Filter', true]);
    expect(name('Filter 1234 - 5678 / 9012 X')).toEqual(['Filter X', true]);
    expect(name('Oil 0 08886 02500 5 1000 ml')).toEqual(['Oil 1000 ml', true]);
    expect(name('Filter 1234')).toEqual(['Filter 1234', true]);
    expect(name('Filter 1234', '1234')).toEqual(['Filter', true]);
    expect(name('Spark Plug BR 8 ES', 'BR8ES')).toEqual(['Spark Plug', true]);
    expect(name('Pad 04465 0K 240', '04465-0K240')).toEqual(['Pad', true]);
    expect(name('Gear Oil SAE 90 1000 ml')).toEqual(['Gear Oil SAE 90 1000 ml', false]);
    expect(name('Brake Fluid DOT 4 500 ml')).toEqual(['Brake Fluid DOT 4 500 ml', false]);
  });

  it.each([
    '10W-40', '0w30', '1/2in', '1.5L', '1,000ml', '500มล.', '500มล', '4ลิตร', '1.5 L', '1/2 in', '500 มล.', '12V', '946 ML',
  ])('knows %s as a size, not a code', (size) => {
    expect(parse({ name_en: `Part ${size}`, name_th: `น้ำมัน ${size}` })).toMatchObject({
      name: `Part ${size}`,
      nameTH: `น้ำมัน ${size}`,
      unsure: [],
    });
  });

  it.each(['1..5L', '1.5X', 'L500', '10W-40X', '1/2/in', 'W-40'])('does not take %s for a size', (word) => {
    expect(parse({ name_en: `Part ${word}` }).unsure).toEqual(['name']);
  });

  it('reads Thai and full-width digits and letters as the ASCII they stand for', () => {
    const r = parse({
      name_en: 'Oil ０８８８６０２５００５ ＢＲ８ＥＳ １ L',
      name_th: 'น้ำมัน ๐๘๘๘๖๐๒๕๐๐๕ ขนาด ๕๐๐ มล.',
      part_no: 'ＢＲ８ＥＳ',
    });
    expect(r).toMatchObject({ name: 'Oil 1 L', nameTH: 'น้ำมัน ขนาด 500 มล.' });
    expect(r.unsure).toEqual(['name', 'nameTH']);
    expect(parse({ name_en: 'Oil ٠٨٨٨٦٠٢٥٠٠٥' }).name).toBe('Oil');
  });

  it('accepts only a category the shop has', () => {
    for (const category of ['unknown', 'Oils', 'เบรก ', null, 3, ['เบรก']]) {
      const r = parse({ category });
      expect(r.category).toBeNull();
      expect(r.unsure).toEqual(['category']);
    }
  });

  it('drops wrong types, placeholders and over-long text', () => {
    const r = parse({ name_en: 'x'.repeat(101), name_th: { a: 1 }, brand: ' N/A ' });
    expect(r).toMatchObject({ name: null, nameTH: null, brand: null });
    expect(r.unsure).toEqual(['name', 'nameTH', 'brand']);
  });

  it('strips control, bidi and zero-width characters to one line', () => {
    expect(parse({ name_en: 'Oil\n\u202eFilter\u200b\u0000  X' }).name).toBe('Oil Filter X');
  });

  it('needs Thai letters in the Thai name, and flags one the model made up', () => {
    expect(parse({ name_th: 'WD-40' })).toMatchObject({ nameTH: null, unsure: ['nameTH'] });
    expect(parse({ name_th_printed: false })).toMatchObject({
      nameTH: 'น้ำมันเบรก 500 มล.',
      unsure: ['nameTH'],
    });
  });

  it("passes on the model's own doubt and ignores junk in it", () => {
    expect(parse({ unsure: ['brand', 'name_en', 'price', 7] }).unsure).toEqual(['name', 'brand']);
    expect(parse({ unsure: 'brand' }).unsure).toEqual([]);
  });

  it('answers null for anything but a JSON object', () => {
    for (const bad of ['', 'hello', '[]', 'null', '"x"', '{"name_en":'])
      expect(parseSuggestion(bad, CATS)).toBeNull();
  });
});

describe('parseSuggestion: the car (compat)', () => {
  const car = (compat: unknown, over: Record<string, unknown> = {}) => {
    const r = parseSuggestion(answer({ compat, ...over }), CATS)!;
    // A wrong car sells a wrong part, so a person checks it every time.
    expect(r.unsure).toContain('compat');
    return r.compat;
  };

  it.each([
    'Toyota Hilux Revo 2015-2020',
    'Toyota Hilux 2015+, Toyota Fortuner',
    'Isuzu D-Max, MU-X (2012-19)',
    'Ford Ranger, Mazda BT-50, Mazda 2/3',
    'Honda City 1.5 L 2014 - 2019',
    'Mitsubishi L200, Nissan Sunny B13/B14',
    'ไฮลักซ์ รีโว่ ปี 2558-2563',
    'วีออส ปี2013–2018',
  ])('keeps %s as printed', (text) => {
    expect(car(text)).toBe(text);
  });

  it('is null unless the model says it is printed', () => {
    for (const compat_printed of [false, undefined, null, 'true']) {
      expect(car('Toyota Hilux', { compat_printed })).toBeNull();
    }
    expect(car(null)).toBeNull();
    expect(car('-')).toBeNull();
    expect(car('Toyota Hilux, '.repeat(20))).toBeNull();
  });

  it('is not the brand on the box again', () => {
    expect(car('TOYOTA', { brand: 'Toyota' })).toBeNull();
    expect(car('Toyota Genuine', { brand: 'Toyota Genuine' })).toBeNull();
    expect(car('Toyota Vios', { brand: 'Toyota' })).toBe('Toyota Vios');
  });

  it('is no way out for a part number or barcode', () => {
    // Read as the part number or barcode, or not reported as one at all.
    for (const part_no of ['00279-00074', null]) {
      expect(car('Toyota Vios 00279-00074', { part_no })).toBe('Toyota Vios');
      expect(car('00279-00074', { part_no })).toBeNull();
    }
    for (const code of ['BR8ES', 'K20PR-U11', 'R11GV', '0 08886 02500 5', '8852 1234', '1234', '๘๘๕๒๑๒๓๔', '04465-0K240']) {
      expect(car(code)).toBeNull();
      expect(car(`Honda Jazz ${code}`)).toBe('Honda Jazz');
    }
    expect(car('NGK BR8ES', { brand: 'NGK' })).toBeNull();
    expect(car('Honda BR 8 ES Jazz', { part_no: 'BR8ES' })).toBe('Honda Jazz');
    expect(car('Honda Jazz L200', { part_no: 'L200' })).toBe('Honda Jazz');
    // A year is a year only when it is no piece of a code that was read.
    expect(car('Honda Jazz 2015', { barcode: '8852015000017' })).toBe('Honda Jazz');
  });
});

describe('prompt and schema', () => {
  it('bounds what a category list may add, and offers exactly the usable names', () => {
    const many = Array.from({ length: 100 }, (_, i) => `หมวด ${i}`);
    expect(promptCategories(many)).toHaveLength(60);
    expect(promptCategories(['ดี', 'unknown', 'x'.repeat(61), 'a\nb'])).toEqual(['ดี']);
  });

  it('puts the shop categories in both, plus "unknown"', () => {
    expect(suggestionPrompt(['เบรก', 'ยาง'])).toContain('เบรก=brake pads, brake fluid; ยาง; unknown=none fits');
    expect(JSON.stringify(suggestionSchema(['ยาง']))).toContain('"enum":["ยาง","unknown"]');
  });
});
