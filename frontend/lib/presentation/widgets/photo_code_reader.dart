// Which part-number barcode belongs to a photo (add a product by photo).
//
// [LiveCodes] reads the live picture a few times a second, [codesInPhoto] each photo
// once. A photo's own codes win; a code only seen live counts for a photo
// when it was in view right at the shutter, so the box before never lends its
// code to the next one.

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'photo_code_platform.dart'
    if (dart.library.js_interop) 'photo_code_web.dart';

/// Seams for tests and for a browser run without a camera.
@visibleForTesting
Future<List<String>> Function(Uint8List photo) photoCodeReader =
    readCodesInPhoto;
@visibleForTesting
Future<List<String>?> Function() frameCodeReader = readCodesInFrame;

/// What can be a part number: not a web address, not a QR text of several
/// lines or a paragraph.
Set<String> partCodes(Iterable<String> texts) => {
  for (final t in texts.map((t) => t.trim()))
    if (t.isNotEmpty &&
        t.length <= 60 &&
        !t.contains('://') &&
        !t.contains(RegExp(r'[\x00-\x1f]')))
      t,
};

/// The codes in [photo]; none when it cannot be read.
Future<Set<String>> codesInPhoto(Uint8List photo) async {
  try {
    return partCodes(await photoCodeReader(photo));
  } catch (_) {
    return const {};
  }
}

/// The codes in the camera's live picture.
class LiveCodes extends ChangeNotifier {
  /// Pause between two reads: at least [_pause], and four times what the last
  /// read took, so a slow device rests 80 % of the time.
  static const _pause = Duration(milliseconds: 300);

  /// A code counts for a photo when it was seen this shortly before.
  static const _fresh = Duration(milliseconds: 1000);

  Timer? _timer;
  bool _on = false;

  /// Code → reads in a row that did not find it any more.
  final _codes = <String, int>{};
  Set<String> _last = const {};

  /// Since the last read that found something.
  final _age = Stopwatch();

  /// The codes in view: each was read twice in a row. One blurred read does
  /// not take a code away, two do, and so does another box's code.
  Set<String> get codes => _codes.keys.toSet();

  /// The codes that were in view right now, for the photo taken now: stricter
  /// than [codes], so a box just put away does not count.
  Set<String> get atShutter => _age.elapsed > _fresh
      ? const {}
      : {
          for (final MapEntry(:key, :value) in _codes.entries)
            if (value == 0) key,
        };

  /// Reads while on; off forgets everything seen.
  set on(bool on) {
    if (on == _on) return;
    _on = on;
    _timer?.cancel();
    if (on) {
      _timer = Timer(_pause, _read);
      return;
    }
    _last = const {};
    if (_codes.isEmpty) return;
    _codes.clear();
    notifyListeners();
  }

  Future<void> _read() async {
    final took = Stopwatch()..start();
    var found = const <String>{};
    try {
      found = partCodes(await frameCodeReader() ?? const []);
    } catch (_) {
      // A frame that cannot be read is one without a code.
    }
    if (!_on) return;
    _take(found);
    final rest = took.elapsed * 4;
    _timer = Timer(rest > _pause ? rest : _pause, _read);
  }

  void _take(Set<String> found) {
    final before = codes;
    final otherBox = found.isNotEmpty && found.intersection(before).isEmpty;
    for (final code in before) {
      final missed = found.contains(code) ? 0 : _codes[code]! + 1;
      if (missed >= 2 || otherBox) {
        _codes.remove(code);
      } else {
        _codes[code] = missed;
      }
    }
    for (final code in found.intersection(_last)) {
      _codes[code] = 0;
    }
    _last = found;
    if (found.isNotEmpty) {
      _age
        ..reset()
        ..start();
    }
    if (!setEquals(before, codes)) notifyListeners();
  }

  @override
  void dispose() {
    _on = false;
    _timer?.cancel();
    super.dispose();
  }
}
