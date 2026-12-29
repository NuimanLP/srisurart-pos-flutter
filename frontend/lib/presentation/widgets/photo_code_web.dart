// Web: reads barcodes in a photo and in the camera's live picture, with the
// browser's BarcodeDetector or the decoder vendored under web/zxing/ (the
// iPad has only the second). mobile_scanner cannot read a photo on the web,
// and its live scanner would need a second camera.

import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'barcode_scan_web.dart';

/// Long side of the live frame that is read. A photo is read at full size.
const _frameSide = 1280;

@JS('ZXingWASM.readBarcodes')
external JSPromise<JSArray<JSObject>> _readBarcodes(
  JSAny input,
  JSObject options,
);

final _options =
    {
          'formats': [
            'EAN13', 'EAN8', 'UPCA', 'UPCE', 'Code128', 'Code39', //
            'Code93', 'ITF14', 'Codabar', 'QRCode', 'DataMatrix',
          ],
          'tryHarder': true,
          'tryInvert': false,
          'maxNumberOfSymbols': 4,
        }.jsify()!
        as JSObject;

web.HTMLCanvasElement? _canvas;

/// The browser's detector, or null = use zxing. Asked once.
final Future<JSObject?> _native = () async {
  if (!await nativeDetectorWorks()) return null;
  return globalContext
      .getProperty<JSFunction>('BarcodeDetector'.toJS)
      .callAsConstructor<JSObject>();
}();

Future<List<String>> _detect(JSObject detector, JSAny source) async {
  final found = await detector
      .callMethod<JSPromise<JSArray<JSObject>>>('detect'.toJS, source)
      .toDart;
  return [
    for (final b in found.toDart)
      b.getProperty<JSString>('rawValue'.toJS).toDart,
  ];
}

Future<List<String>> _zxing(JSAny source) async {
  final found = await _readBarcodes(source, _options).toDart;
  return [
    for (final b in found.toDart)
      if (b.getProperty<JSBoolean>('isValid'.toJS).toDart)
        b.getProperty<JSString>('text'.toJS).toDart,
  ];
}

/// Every barcode text in [photo] (an image file's bytes).
Future<List<String>> readCodesInPhoto(Uint8List photo) async {
  final blob = web.Blob([photo.toJS].toJS);
  if (await _native case final detector?) {
    final bitmap = await web.window.createImageBitmap(blob).toDart;
    try {
      return await _detect(detector, bitmap);
    } finally {
      bitmap.close();
    }
  }
  return await loadLocalZxing() ? await _zxing(blob) : const [];
}

/// Every barcode text in what the camera shows now; null while it shows
/// nothing (or nothing here can read it).
Future<List<String>?> readCodesInFrame() async {
  final video = web.document.querySelector('video') as web.HTMLVideoElement?;
  if (video == null || video.videoWidth == 0) return null;
  if (await _native case final detector?) return _detect(detector, video);
  if (!await loadLocalZxing()) return null;
  final scale = math.min(
    1.0,
    _frameSide / math.max(video.videoWidth, video.videoHeight),
  );
  final w = (video.videoWidth * scale).round();
  final h = (video.videoHeight * scale).round();
  final canvas = _canvas ??= web.HTMLCanvasElement();
  if (canvas.width != w || canvas.height != h) {
    canvas
      ..width = w
      ..height = h;
  }
  final ctx =
      canvas.getContext('2d', {'willReadFrequently': true}.jsify()!)!
          as web.CanvasRenderingContext2D;
  ctx.drawImage(video, 0, 0, w, h);
  return _zxing(ctx.getImageData(0, 0, w, h));
}
