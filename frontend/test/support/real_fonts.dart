import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// The fonts of the app, in place of the test font: that one is far wider, so
/// what fits, wraps or is cut says nothing about the real screen.
Future<void> loadRealFonts() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  // By name whatever its case: the SDK's own differs between systems.
  final sdkFonts = Directory(
    '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts',
  ).listSync().map((f) => f.path);
  String material(String name) =>
      sdkFonts.firstWhere((f) => f.toLowerCase().endsWith(name));
  for (final (family, files) in [
    (
      'Sarabun',
      [
        for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold'])
          'assets/fonts/Sarabun-$w.ttf',
      ],
    ),
    ('BarlowCondensed', ['assets/fonts/BarlowCondensed-Bold.ttf']),
    ('MaterialIcons', [material('materialicons-regular.otf')]),
    ('Roboto', [material('roboto-regular.ttf')]),
    ('monospace', [material('roboto-regular.ttf')]),
  ]) {
    final loader = FontLoader(family);
    for (final f in files) {
      loader.addFont(
        Future.value(ByteData.sublistView(File(f).readAsBytesSync())),
      );
    }
    await loader.load();
  }
}
