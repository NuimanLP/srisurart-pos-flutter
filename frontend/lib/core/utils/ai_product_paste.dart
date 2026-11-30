/// Reads the `#SRI-PRODUCT v1` answer a Gemini Gem / ChatGPT Project gives
/// for a product photo (the format is `docs/ai-form-fill/instructions.md`),
/// as phone apps actually paste it: code fences, markdown bold, bullets,
/// CRLF, a full-width colon, any key case, chatter around the block.
library;

enum AiPasteStatus {
  /// At least one known key was read.
  ok,

  /// A `#SRI-PRODUCT v2` (or later) header: this build reads v1 only.
  unsupportedVersion,

  /// No known key at all.
  empty,
}

/// The longest value kept from one line (the fields have no limit of their
/// own; this only stops a runaway paste).
const aiPasteMaxLength = 200;

class AiProductPaste {
  final AiPasteStatus status;
  final String partNo;
  final String nameEn;
  final String nameTh;
  final String brand;

  /// One of the categories passed in, or '' (see [unknownCategory]).
  final String category;
  final String compat;

  /// A warning for the owner; never saved.
  final String check;

  /// The AI named a category the shop does not have (left out of
  /// [category]); null when it named none or a known one.
  final String? unknownCategory;

  const AiProductPaste({
    required this.status,
    this.partNo = '',
    this.nameEn = '',
    this.nameTh = '',
    this.brand = '',
    this.category = '',
    this.compat = '',
    this.check = '',
    this.unknownCategory,
  });

  /// Nothing to fill in (every value was a dash or missing).
  bool get isEmpty =>
      [partNo, nameEn, nameTh, brand, category, compat].every((v) => v.isEmpty);
}

const _keys = {
  'PART_NO',
  'NAME_EN',
  'NAME_TH',
  'BRAND',
  'CATEGORY',
  'COMPAT',
  'CHECK',
};

final _header = RegExp(r'^#\s*SRI-PRODUCT\s+v(\d+)', caseSensitive: false);
final _keyLine = RegExp(r'^([A-Za-z][A-Za-z _-]*?)\s*[:：]\s*(.*)$');
final _bullet = RegExp(r'^[-*•]\s+');
const _blank = {'-', '—', '–', 'n/a', 'null', 'none', 'ไม่ทราบ'};
const _quotes = {'"': '"', "'": "'", '“': '”', '‘': '’', '`': '`'};

AiProductPaste parseAiProductPaste(
  String text, {
  required List<String> categories,
}) {
  final lines = text
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .split('\n');
  // With a header, read from it to the end of its code block only: chatter
  // after the block ("Note: Brand: …") is not the answer.
  var start = 0;
  var hasHeader = false;
  for (var i = 0; i < lines.length; i++) {
    final m = _header.firstMatch(_clean(lines[i]));
    if (m == null) continue;
    if (int.tryParse(m.group(1)!) != 1) {
      return const AiProductPaste(status: AiPasteStatus.unsupportedVersion);
    }
    start = i + 1;
    hasHeader = true;
    break;
  }
  final values = <String, String>{};
  for (var i = start; i < lines.length; i++) {
    final line = _clean(lines[i]);
    if (line.startsWith('```')) {
      // The block's closing fence (a header above an opening fence reads on).
      if (hasHeader && values.isNotEmpty) break;
      continue;
    }
    final m = _keyLine.firstMatch(line);
    if (m == null) continue;
    final key = m
        .group(1)!
        .trim()
        .toUpperCase()
        .replaceAll(RegExp(r'[ -]'), '_');
    if (!_keys.contains(key)) continue;
    values.putIfAbsent(key, () => _value(m.group(2)!));
  }
  if (values.isEmpty) return const AiProductPaste(status: AiPasteStatus.empty);

  final cat = values['CATEGORY'] ?? '';
  final known = categories.any((c) => c.trim() == cat);
  return AiProductPaste(
    status: AiPasteStatus.ok,
    partNo: _partNo(values['PART_NO'] ?? ''),
    nameEn: values['NAME_EN'] ?? '',
    nameTh: values['NAME_TH'] ?? '',
    brand: values['BRAND'] ?? '',
    category: known ? categories.firstWhere((c) => c.trim() == cat) : '',
    compat: values['COMPAT'] ?? '',
    check: values['CHECK'] ?? '',
    unknownCategory: cat.isEmpty || known ? null : cat,
  );
}

/// A line without its indent, list bullet and markdown bold.
String _clean(String line) =>
    line.trim().replaceFirst(_bullet, '').replaceAll('**', '').trim();

String _value(String raw) {
  var v = raw.trim();
  if (v.length >= 2) {
    final close = _quotes[v[0]];
    if (close != null && v.endsWith(close)) {
      v = v.substring(1, v.length - 1).trim();
    }
  }
  if (_blank.contains(v.toLowerCase())) return '';
  final runes = v.runes;
  return runes.length > aiPasteMaxLength
      ? String.fromCharCodes(runes.take(aiPasteMaxLength))
      : v;
}

/// A barcode read with spaces ("8851 234 567 890") is one number; any other
/// part number is kept as written.
String _partNo(String v) {
  final joined = v.replaceAll(' ', '');
  return RegExp(r'^\d+$').hasMatch(joined) ? joined : v;
}

/// The instruction prompt for the Gemini Gem / ChatGPT Project, exactly the
/// "## คำสั่ง" block of `docs/ai-form-fill/instructions.md` (a test keeps the
/// two equal); `{categories}` is the shop's category list.
const aiProductPromptTemplate =
    r'''You help a Thai auto-parts shop (ศรีสุรัตน์ ออโต้พาร์ท) add products to its POS.
The user sends one or more photos of ONE product. Read what is printed on it and reply
with exactly ONE code block in the format below — nothing before or after it.

Format (keep the keys, order and the first line exactly; one value per line):

#SRI-PRODUCT v1
PART_NO: <barcode digits (EAN/UPC) if every digit is clearly readable; otherwise the manufacturer part number printed on it; otherwise ->
NAME_EN: <short English name as printed + size, e.g. "WD-40 Multi-Use Product 300 ml" or "Prestone Coolant 50/50 1 gal">
NAME_TH: <Thai name: copy Thai text printed on the product if any; otherwise a short common Thai shop name + size, e.g. "น้ำยาหล่อเย็น สีชมพู 1 ลิตร"; if unsure ->
BRAND: <brand as printed on the logo, e.g. WD-40, Castrol, PTT, Toyota, NGK; if unsure ->
CATEGORY: <exactly one of: {categories} ; if none fits ->
COMPAT: <vehicle makes/models ONLY if printed on the product or box, e.g. "Toyota Hilux Revo 2015-2020"; otherwise ->
CHECK: <one short Thai sentence about anything uncertain the owner should verify; otherwise ->

Rules:
- Describe only the main product in the centre of the photo. Ignore products behind or beside it, shelves and signs.
- Ignore handwritten marks, shop codes and price stickers. Never output prices, cost or stock.
- Never invent text that is not visible. If you cannot read something or are unsure, write - (a dash).
  A blank field costs the owner a few seconds; a wrong field costs much more.
- Barcode: copy digits exactly; if any digit is unclear write - and mention it in CHECK.
- Category hints: engine oil, gear oil, ATF/CVT fluid, grease → น้ำมัน; brake fluid, pads, shoes → เบรก;
  coolant/radiator fluid → น้ำยาหล่อเย็น; spray lubricants, cleaners, rust removers (WD-40 type) → น้ำยาอเนกประสงค์;
  bulbs, batteries, fuses, spark plugs, wiring → ไฟฟ้า; filters, belts, gaskets, engine parts → เครื่องยนต์;
  mirrors, body panels, bumpers, wipers → ตัวถัง.
- Use one line per key, no extra keys, no markdown inside the block, no explanation outside it.
- If the photo shows several different products, describe the centre one and say so in CHECK.
- If the photo is not a product, still reply with the block: all values - and CHECK explaining why.''';

/// [aiProductPromptTemplate] with the shop's live [categories], so the
/// prompt the owner copies names the categories the paste will accept.
String aiProductPrompt(List<String> categories) => aiProductPromptTemplate
    .replaceFirst('{categories}', categories.map((c) => c.trim()).join(' | '));
