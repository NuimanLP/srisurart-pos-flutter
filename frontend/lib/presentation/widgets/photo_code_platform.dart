// Non-web: reads barcodes in a photo with mobile_scanner's own reader. The
// web version is photo_code_web.dart.

import 'dart:io';
import 'dart:typed_data';

import 'package:mobile_scanner/mobile_scanner.dart';

/// Every barcode text in [photo] (an image file's bytes).
Future<List<String>> readCodesInPhoto(Uint8List photo) async {
  final dir = await Directory.systemTemp.createTemp('code');
  final scanner = MobileScannerController(autoStart: false);
  try {
    final file = File('${dir.path}/photo.jpg');
    await file.writeAsBytes(photo);
    final found = await scanner.analyzeImage(file.path);
    return [for (final b in found?.barcodes ?? const <Barcode>[]) ?b.rawValue];
  } finally {
    await scanner.dispose();
    await dir.delete(recursive: true);
  }
}

/// Null: no reading from the live picture here, only from a photo.
Future<List<String>?> readCodesInFrame() async => null;
