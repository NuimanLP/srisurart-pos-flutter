// PhotoCameraSession — the live camera behind the in-app photo views (sale
// photos, add a product by photo): which camera, opening, the reasons it does
// not open, one shot, and letting it go.
//
// The camera is released on dispose, on error, on a switch and while the app
// is hidden/paused (re-opened on resume). Tests fake it through
// `CameraPlatform.instance`.

import 'dart:async';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart';

import '../../core/utils/unmirrored_jpeg.dart';
import 'camera_access.dart'
    if (dart.library.js_interop) 'camera_access_web.dart';

/// Why the camera is not showing a picture. Thai strings: agent ร่าง.
enum PhotoCameraError {
  blocked, // the page cannot reach a camera at all (web, not HTTPS)
  noCamera,
  denied,
  inUse,
  failed;

  static PhotoCameraError of(Object e) {
    final code = e is CameraException ? e.code : '';
    return switch (code) {
      'CameraAccessDenied' ||
      'CameraAccessDeniedWithoutPrompt' ||
      'CameraAccessRestricted' ||
      'NotAllowedError' => denied,
      'cameraNotFound' || 'NotFoundError' || 'cameraNotSupported' => noCamera,
      'cameraNotReadable' || 'NotReadableError' => inUse,
      _ => failed,
    };
  }
}

class PhotoCameraSession extends ChangeNotifier with WidgetsBindingObserver {
  PhotoCameraSession({this.isWeb = kIsWeb}) {
    WidgetsBinding.instance.addObserver(this);
    unawaited(start());
  }

  /// The web camera mirrors front photos. A parameter for tests only.
  final bool isWeb;

  List<CameraDescription> _cameras = const [];
  int _index = 0;
  CameraController? _controller;

  /// Bumped whenever a camera is released, so a late initialize that finishes
  /// after a close/switch/pause disposes itself instead of coming back.
  int _gen = 0;
  bool _ready = false;
  bool _pausedByLifecycle = false;
  bool _stopped = false;
  bool _shooting = false;
  bool _disposed = false;
  PhotoCameraError? _error;

  /// The Thai reason from [cameraBlockedReason], for [PhotoCameraError.blocked].
  String? _blockedText;

  /// The live controller, or null while the camera is not showing a picture.
  CameraController? get live => _ready ? _controller : null;
  bool get shooting => _shooting;
  bool get canSwitch => _cameras.length > 1 && _error == null;
  PhotoCameraError? get error => _error;
  String get errorText => switch (_error) {
    PhotoCameraError.blocked => _blockedText ?? 'เปิดกล้องไม่ได้',
    PhotoCameraError.noCamera => 'ไม่พบกล้อง',
    PhotoCameraError.denied => 'ไม่ได้รับอนุญาตให้ใช้กล้อง',
    PhotoCameraError.inUse => 'กล้องถูกใช้อยู่ในโปรแกรมอื่น',
    _ => 'เปิดกล้องไม่ได้',
  };

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _gen++;
    unawaited(_release());
    super.dispose();
  }

  void _set(VoidCallback change) {
    if (_disposed) return;
    change();
    notifyListeners();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // `inactive` is ignored on purpose, on every platform: on the web it is any
    // window blur, and on Android/iOS the camera-permission dialog itself fires
    // it — releasing there would loop. Real backgrounding always passes through
    // hidden/paused, and CameraX / AVCaptureSession handle short interruptions
    // (a call, Control Center) themselves.
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      // Also while still opening: the late initialize then disposes itself.
      if (!_pausedByLifecycle && !_stopped && _error == null) {
        _pausedByLifecycle = true;
        _gen++;
        unawaited(_release());
        _set(() => _ready = false);
      }
    } else if (state == AppLifecycleState.resumed && _pausedByLifecycle) {
      _pausedByLifecycle = false;
      unawaited(start());
    }
  }

  /// Off until [start] is called again: another page needs the camera.
  void stop() {
    _stopped = true;
    _gen++;
    unawaited(_release());
    _set(() => _ready = false);
  }

  /// True: the picture is covered and need not move. The camera stays open.
  set quiet(bool quiet) {
    final c = live;
    if (c == null || c.value.isPreviewPaused == quiet) return;
    unawaited(
      (quiet ? c.pausePreview() : c.resumePreview()).catchError((_) {}),
    );
  }

  /// Opens the camera (the back one at first); also ลองอีกครั้ง after an error.
  Future<void> start() async {
    _stopped = false;
    final gen = ++_gen;
    final blocked = cameraBlockedReason();
    _set(() {
      _ready = false;
      _error = blocked == null ? null : PhotoCameraError.blocked;
      _blockedText = blocked;
    });
    if (blocked != null) return;
    try {
      if (_cameras.isEmpty) {
        final all = await availableCameras();
        final back = all.indexWhere(
          (c) => c.lensDirection == CameraLensDirection.back,
        );
        _cameras = all;
        _index = back < 0 ? 0 : back;
      }
      if (gen != _gen) return;
      if (_cameras.isEmpty) {
        _set(() => _error = PhotoCameraError.noCamera);
        return;
      }
      await _open(gen);
    } catch (e) {
      _fail(e, gen);
    }
  }

  /// Shows why the camera did not open — unless a newer attempt (or a close)
  /// has taken over since [gen].
  void _fail(Object e, int gen) {
    if (gen == _gen) _set(() => _error = PhotoCameraError.of(e));
  }

  /// Throws when the camera does not open; the failed controller is released.
  Future<void> _open(int gen) async {
    await _release();
    if (gen != _gen) return;
    final c = CameraController(
      _cameras[_index],
      ResolutionPreset.veryHigh, // 1080p; callers shrink to 1600 px anyway
      enableAudio: false,
    );
    _controller = c;
    try {
      await c.initialize();
    } catch (_) {
      if (_controller == c) _controller = null;
      unawaited(_disposeQuietly(c));
      rethrow;
    }
    if (gen != _gen || _controller != c) {
      unawaited(_disposeQuietly(c));
      return;
    }
    _set(() => _ready = true);
  }

  Future<void> _release() async {
    final c = _controller;
    _controller = null;
    if (c != null) await _disposeQuietly(c);
  }

  static Future<void> _disposeQuietly(CameraController c) async {
    try {
      await c.dispose();
    } catch (_) {
      // Releasing a camera that never opened (or already went away) can throw;
      // there is nothing left to release then.
    }
  }

  Future<void> switchCamera() async {
    if (_cameras.length < 2 || _shooting) return;
    _index = (_index + 1) % _cameras.length;
    final gen = ++_gen;
    _set(() => _ready = false);
    try {
      await _open(gen);
    } catch (e) {
      _fail(e, gen);
    }
  }

  /// One photo, handed to [use]; [shooting] until that is done too. Nothing
  /// while the camera is not ready or still busy with a shot. Throws what the
  /// camera (or [use]) throws.
  Future<void> shoot(Future<void> Function(Uint8List photo) use) async {
    final c = live;
    if (c == null || _shooting) return;
    _set(() => _shooting = true);
    try {
      final file = await c.takePicture();
      Uint8List bytes;
      try {
        bytes = await file.readAsBytes();
      } finally {
        releaseCameraFile(file.path);
      }
      if (isWeb && c.description.lensDirection != CameraLensDirection.back) {
        bytes = unmirroredJpeg(bytes);
      }
      if (!_disposed) await use(bytes);
    } finally {
      _set(() => _shooting = false);
    }
  }
}
