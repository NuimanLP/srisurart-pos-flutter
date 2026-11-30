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
