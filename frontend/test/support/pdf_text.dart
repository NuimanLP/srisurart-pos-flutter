// The text that is drawn in a PDF.
import 'dart:io';

/// The text actually drawn on the page : glyph codes
/// (Identity-H) decoded
/// through each font's ToUnicode `bfchar` map.
/// Runs are joined by a space.
String pdfText(List<int> bytes) {
  // The app's receipt is compressed: inflate every FlateDecode stream in place.
  final raw = String.fromCharCodes(bytes).replaceAllMapped(
    RegExp(r'/Filter/FlateDecode([^]*?)stream\n([^]*?)\nendstream'),
    (m) {
      final data = ZLibCodec().decode(m.group(2)!.codeUnits);
      return '${m.group(1)}stream\n${String.fromCharCodes(data)}\nendstream';
    },
  );
  final cmaps = <String, Map<int, int>>{};
  for (final m in RegExp(
    r'(\d+) 0 obj(?:(?!endobj)[^])*?beginbfchar([^]*?)endbfchar',
  ).allMatches(raw)) {
    cmaps[m.group(1)!] = {
      for (final p in RegExp(
        r'<([0-9A-F]{4})> <([0-9A-F]{4})>',
      ).allMatches(m.group(2)!))
        int.parse(p.group(1)!, radix: 16): int.parse(p.group(2)!, radix: 16),
    };
  }
  final fonts = <String, Map<int, int>>{};
  for (final m in RegExp(
    r'/Type/Font/Subtype/Type0/Name/(F\d+)(?:(?!endobj)[^])*?/ToUnicode (\d+) 0 R',
  ).allMatches(raw)) {
    fonts[m.group(1)!] = cmaps[m.group(2)!]!;
  }
  final out = StringBuffer();
  Map<int, int>? font;
  for (final m in RegExp(r'/(F\d+) [\d.]+ Tf|\[([^\]]*)\]TJ').allMatches(raw)) {
    if (m.group(1) != null) {
      font = fonts[m.group(1)!];
      continue;
    }
    for (final h in RegExp(r'<([0-9A-Fa-f]+)>').allMatches(m.group(2)!)) {
      final hex = h.group(1)!;
      for (var i = 0; i + 4 <= hex.length; i += 4) {
        out.writeCharCode(
          font![int.parse(hex.substring(i, i + 4), radix: 16)]!,
        );
      }
    }
    out.write(' ');
  }
  return out.toString();
}

