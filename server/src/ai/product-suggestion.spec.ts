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
    part_no: null,
    barcode: null,
    unsure: [],
    ...over,
  });
const parse = (over: Record<string, unknown> = {}) => parseSuggestion(answer(over), CATS)!;

describe('parseSuggestion', () => {
  it('returns the four fields under their POST /products names, and nothing else', () => {
    expect(parse({ price: '1.00', extra: 'x' })).toEqual({
      name: 'Brake Fluid DOT 3 500 ml',
      nameTH: 'น้ำมันเบรก 500 มล.',
      brand: 'Bardahl',
      category: 'เบรก',
      unsure: [],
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
    expect(r.unsure).toEqual(['name', 'nameTH']);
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
      unsure: [],
    });
    expect(parse({ name_en: 'Spark Plug BR8ES' })).toMatchObject({
      name: 'Spark Plug BR8ES',
      unsure: ['name'],
    });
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
