// holdScannerCamera in a real browser: mobile_scanner 7.4.2 never stops its
// camera tracks, so this must. Skipped by a plain `flutter test`, CI included.
// `flutter test --platform chrome` does not load any suite on the dev PC
// (2026-12-26), so build it as a page, serve build/web-t and read the console:
//   flutter build web -t test/barcode_scan_web_test.dart -o build/web-t
@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter_test/flutter_test.dart';
import 'package:web/web.dart' as web;

import 'package:srisurart_pos/presentation/widgets/barcode_scan_platform.dart'
    if (dart.library.js_interop) 'package:srisurart_pos/presentation/widgets/barcode_scan_web.dart';

void main() {
  final media = web.window.navigator.mediaDevices;
  final opened = <web.MediaStream>[];
  Completer<void>? gate; // the browser still asks for permission
  late JSAny? real;

  int live() => opened
      .expand((s) => s.getTracks().toDart)
      .where((t) => t.readyState == 'live')
      .length;

  // A canvas stands in for the camera: its tracks end the same way.
  web.MediaStream camera() {
    final canvas = web.HTMLCanvasElement()..getContext('2d');
    final stream = canvas.captureStream();
    opened.add(stream);
    return stream;
  }

  Future<web.MediaStream> open() =>
      media.getUserMedia(web.MediaStreamConstraints(video: true.toJS)).toDart;

  setUp(() {
    opened.clear();
    gate = null;
    real = (media as JSObject)['getUserMedia'];
    (media as JSObject)['getUserMedia'] = ((JSAny? _) {
      final g = gate;
      return (g == null
              ? Future.value(camera())
              : g.future.then((_) => camera()))
          .toJS;
    }).toJS;
  });
  tearDown(() => (media as JSObject)['getUserMedia'] = real);

  test('released: every track the scanner opened is stopped', () async {
    final release = holdScannerCamera();
    await open();
    await open();
    expect(live(), 2);
    release();
    expect(live(), 0);
    release();
  });

  test('released before the camera answered: stopped as it arrives', () async {
    gate = Completer<void>();
    final release = holdScannerCamera();
    final late = open();
    release();
    gate!.complete();
    await late;
    await Future<void>.delayed(Duration.zero);
    expect(opened, hasLength(1));
    expect(live(), 0);
  });

  test('another camera after the release is left alone', () async {
    holdScannerCamera()();
    await open();
    expect(live(), 1);
  });

  test('a second scanner held before the first is released', () async {
    final first = holdScannerCamera();
    await open();
    final second = holdScannerCamera();
    first();
    expect(live(), 0);
    await open();
    expect(live(), 1, reason: 'the first no longer watches');
    second();
    expect(live(), 0);
  });
}
