// Safari has regex lookbehind only from 16.4. On an older iPad such a RegExp
// throws, which left the whole sell screen on "โหลดสินค้าไม่สำเร็จ".

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('no lookbehind in lib/', () {
    final found = [
      for (final f in Directory('lib').listSync(recursive: true))
        if (f is File && f.path.endsWith('.dart'))
          for (final (i, line) in f.readAsLinesSync().indexed)
            if (line.contains('(?<=') || line.contains('(?<!'))
              '${f.path}:${i + 1}',
    ];
    expect(found, isEmpty);
  });
}
