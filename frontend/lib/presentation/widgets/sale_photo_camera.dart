// SalePhotoCamera — the in-app camera of the sale-photo sheet
// (10_SALE_PHOTO_EVIDENCE.md §2.2). A live viewfinder on Android, iOS and the
// web (the shop PC's webcam), via the `camera` plugin; no microphone.
//
// One open = a session: every shutter press hands the raw bytes to [onShot]
// and the view stays open for the next shot. The sheet shrinks the photo and
// gives it its photoId + key; the view counts a shot only once the sheet has
// accepted it (a shot it drops shows why, here), and closes itself when the
// sheet is full. No per-shot "use this photo?" step: the sheet's tiles already
// show every shot with ✕ and a full-screen view, so a confirm would only add a
// tap per photo.
//
// Every failure (no camera, permission refused, not HTTPS, camera busy, a
// platform with no camera plugin) is a Thai message inside the view, never a
// crash. Opening, shooting and releasing the camera is [PhotoCameraSession].
//
// All Thai strings here are `agent ร่าง` (owner to ratify).

import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import 'icon_in_text.dart';
import 'photo_camera_session.dart';

const _title = 'ถ่ายรูป';
const _closeTip = 'ปิดกล้อง';
const _shutterTip = 'ถ่าย';
const _switchTip = 'สลับกล้อง';
const _starting = 'กำลังเปิดกล้อง…';
const _deniedHint = 'อนุญาตให้แอปหรือเบราว์เซอร์ใช้กล้อง แล้วกด ลองอีกครั้ง';
const _fallbackHint = 'หรือปิดหน้านี้ แล้วใช้ปุ่ม เลือกรูปจากเครื่อง';
const _retry = 'ลองอีกครั้ง';
const _shotFailed = 'ถ่ายไม่สำเร็จ ลองกดอีกครั้ง';
String _hint(int limit) => 'ถ่ายต่อได้จนครบ $limit รูป กด ✕ เมื่อเสร็จ';

/// `{n} / {limit} รูป` — the photo counter of the sheet and the camera.
String salePhotoCounter(int n, int limit) => '$n / $limit รูป';

/// Hands one shot to the sheet. Resolves null once the sheet has kept it, or a
/// Thai reason it was dropped (e.g. the photo could not be shrunk).
typedef SalePhotoShotHandler = Future<String?> Function(Uint8List raw);

/// Opens the camera; resolves when it is closed. [count] photos are already in
/// the sheet, at most [limit].
typedef SalePhotoCamera =
    Future<void> Function(
      BuildContext context, {
      required int count,
      required int limit,
      required SalePhotoShotHandler onShot,
    });

/// [hint] replaces the line above the shutter (the Add-product form's photo).
Future<void> showSalePhotoCamera(
  BuildContext context, {
  required int count,
  required int limit,
  required SalePhotoShotHandler onShot,
  String? hint,
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => Dialog.fullscreen(
      backgroundColor: AppColors.navyDeep,
      child: SalePhotoCameraView(
        count: count,
        limit: limit,
        onShot: onShot,
        hint: hint,
      ),
    ),
  );
}

class SalePhotoCameraView extends StatefulWidget {
  const SalePhotoCameraView({
    super.key,
    required this.count,
    required this.limit,
    required this.onShot,
    this.hint,
    this.isWeb = kIsWeb,
  });

  final String? hint;

  /// The web camera mirrors front photos. A parameter for tests only.
  final bool isWeb;
  final int count;
  final int limit;
  final SalePhotoShotHandler onShot;

  @override
  State<SalePhotoCameraView> createState() => _SalePhotoCameraViewState();
}

class _SalePhotoCameraViewState extends State<SalePhotoCameraView> {
  late final _camera = PhotoCameraSession(isWeb: widget.isWeb)
    ..addListener(_changed);
  String? _shotError;

  /// Shots the sheet has accepted during this open.
  int _taken = 0;
  Uint8List? _last;

  int get _count => widget.count + _taken;

  void _changed() => setState(() {});

  @override
  void initState() {
    super.initState();
    _camera; // opens now
  }

  @override
  void dispose() {
    _camera.dispose();
    super.dispose();
  }

  Future<void> _shoot() async {
    if (_count >= widget.limit) return;
    setState(() => _shotError = null);
    try {
      // Wait for the sheet's verdict, so the counter only counts kept photos.
      await _camera.shoot((bytes) async {
        final dropped = await widget.onShot(bytes);
        if (!mounted) return;
        setState(() {
          if (dropped == null) {
            _taken++;
            _last = bytes;
          } else {
            _shotError = dropped;
          }
        });
        if (dropped == null && _count >= widget.limit) {
          Navigator.of(context).pop();
        }
      });
    } catch (_) {
      if (mounted) setState(() => _shotError = _shotFailed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = _camera.live;
    final error = _camera.error;
    final Widget body;
    if (error != null) {
      body = _Message(
        key: const Key('sale-camera-error'),
        text: _camera.errorText,
        hint: error == PhotoCameraError.denied
            ? '$_deniedHint\n$_fallbackHint'
            : _fallbackHint,
        onRetry: error == PhotoCameraError.noCamera ? null : _camera.start,
      );
    } else if (c != null) {
      body = Center(child: CameraPreview(c));
    } else {
      body = const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(color: AppColors.white),
            SizedBox(height: 12),
            Text(_starting, style: TextStyle(color: AppColors.gray300)),
          ],
        ),
      );
    }

    return SafeArea(
      child: Column(
        children: [
          // Top bar: close · title · counter.
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 16, 4),
            child: Row(
              children: [
                IconButton(
                  key: const Key('sale-camera-close'),
                  tooltip: _closeTip,
                  color: AppColors.white,
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.of(context).pop(),
                ),
                const SizedBox(width: 4),
                const Expanded(
                  child: Text(
                    _title,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppColors.white,
                      fontWeight: FontWeight.w700,
                      fontSize: 16,
                    ),
                  ),
                ),
                Text(
                  salePhotoCounter(_count, widget.limit),
                  key: const Key('sale-camera-counter'),
                  style: const TextStyle(
                    color: AppColors.orangeLight,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: ClipRect(
              child: ColoredBox(color: AppColors.black, child: body),
            ),
          ),
          if (_shotError != null || c != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Text.rich(
                iconInText(
                  _shotError ?? widget.hint ?? _hint(widget.limit),
                  '✕',
                  Icons.close,
                  size: 16,
                  color: AppColors.gray300,
                ),
                key: const Key('sale-camera-hint'),
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: _shotError != null
                      ? AppColors.errorTextOnDark
                      : AppColors.gray300,
                  fontSize: 13,
                ),
              ),
            ),
          // Bottom bar: last shot · shutter · switch.
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
            child: Row(
              children: [
                SizedBox(
                  width: 56,
                  height: 56,
                  child: _last == null
                      ? null
                      : ClipRRect(
                          key: const Key('sale-camera-last'),
                          borderRadius: BorderRadius.circular(8),
                          child: Image.memory(
                            _last!,
                            fit: BoxFit.cover,
                            cacheWidth: 112,
                            gaplessPlayback: true,
                            errorBuilder: (_, _, _) =>
                                const ColoredBox(color: AppColors.gray600),
                          ),
                        ),
                ),
                const Spacer(),
                _Shutter(
                  busy: _camera.shooting,
                  onPressed:
                      c != null && !_camera.shooting && _count < widget.limit
                      ? _shoot
                      : null,
                ),
                const Spacer(),
                SizedBox(
                  width: 56,
                  height: 56,
                  child: _camera.canSwitch
                      ? IconButton(
                          key: const Key('sale-camera-switch'),
                          tooltip: _switchTip,
                          color: AppColors.white,
                          iconSize: 28,
                          icon: const Icon(Icons.cameraswitch_outlined),
                          onPressed: c != null && !_camera.shooting
                              ? _camera.switchCamera
                              : null,
                        )
                      : null,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Shutter extends StatelessWidget {
  const _Shutter({required this.busy, required this.onPressed});

  final bool busy;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    return Semantics(
      button: true,
      label: _shutterTip,
      child: Tooltip(
        message: _shutterTip,
        child: InkResponse(
          key: const Key('sale-camera-shutter'),
          onTap: onPressed,
          radius: 40,
          child: Container(
            width: 76,
            height: 76,
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: enabled ? AppColors.white : AppColors.gray500,
                width: 4,
              ),
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: enabled ? AppColors.orange : AppColors.gray600,
              ),
              child: busy
                  ? const Padding(
                      padding: EdgeInsets.all(18),
                      child: CircularProgressIndicator(
                        strokeWidth: 3,
                        color: AppColors.white,
                      ),
                    )
                  : const Icon(
                      Icons.photo_camera,
                      color: AppColors.white,
                      size: 28,
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({
    super.key,
    required this.text,
    required this.hint,
    required this.onRetry,
  });

  final String text;
  final String hint;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.videocam_off_outlined,
              color: AppColors.gray300,
              size: 40,
            ),
            const SizedBox(height: 12),
            Text(
              text,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: AppColors.white,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              hint,
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.gray300, fontSize: 13),
            ),
            if (onRetry != null) ...[
              const SizedBox(height: 16),
              OutlinedButton(
                key: const Key('sale-camera-retry'),
                onPressed: onRetry,
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.white,
                  side: const BorderSide(color: AppColors.gray300),
                  minimumSize: const Size(64, 48),
                ),
                child: const Text(_retry),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
