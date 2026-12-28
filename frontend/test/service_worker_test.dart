// What web/sw.js answers itself and what it leaves to the server: the real file,
// run in Node by test/support/sw_harness.mjs.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

typedef _Run = ({List<String> got, List<String> cached});

Future<_Run> _worker(List<List<String>> steps) async {
  final node = await Process.start('node', [
    'test/support/sw_harness.mjs',
    'web/sw.js',
  ]);
  node.stdin.write(jsonEncode(steps));
  await node.stdin.close();
  final out = await node.stdout.transform(utf8.decoder).join();
  final err = await node.stderr.transform(utf8.decoder).join();
  expect(await node.exitCode, 0, reason: err);
  final json = jsonDecode(out) as Map<String, dynamic>;
  return (
    got: (json['got'] as List).cast<String>(),
    cached: (json['cached'] as List).cast<String>(),
  );
}

void main() {
  test('never answers for the server: only the network does', () async {
    const paths = [
      '/health/ready',
      '/health/live',
      '/api/v1/products?limit=200',
      '/img/0a000000-0000-4000-8000-00000000000a/0123_t.webp',
      '/metrics',
      '/version.json',
      '/some/new/route',
    ];
    final run = await _worker([
      ['install'],
      for (final p in paths) ['get', p],
      ['down'],
      for (final p in paths) ['get', p],
      ['navigate', '/health/ready'],
    ]);
    expect(run.got, [
      for (final _ in paths) 'network',
      for (final _ in paths) 'failed',
      'failed',
    ]);
    for (final p in paths) {
      expect(run.cached, isNot(contains('https://shop.test$p')));
    }
  });

  test('the web build opens without the server', () async {
    // Asked for once online, then from the cache; the last three are not in the
    // precache list.
    const files = [
      '/flutter_bootstrap.js',
      '/main.dart.js',
      '/sqlite3.wasm',
      '/zxing/zxing_reader.wasm',
      '/icons/Icon-192.png',
      '/assets/fonts/MaterialIcons-Regular.otf',
      '/canvaskit/canvaskit.wasm',
      'https://www.gstatic.com/flutter-canvaskit/abc/chromium/canvaskit.js',
      'https://fonts.gstatic.com/s/roboto/v32/x.woff2',
    ];
    final run = await _worker([
      ['install'],
      for (final f in files) ['get', f],
      ['down'],
      ['navigate', '/'],
      ['navigate', '/?source=pwa'],
      for (final f in files) ['get', f],
    ]);
    expect(run.got.skip(files.length), everyElement('cache'));
    expect(run.got, hasLength(files.length * 2 + 2));
  });
}
