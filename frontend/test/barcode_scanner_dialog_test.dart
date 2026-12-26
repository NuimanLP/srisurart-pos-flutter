// The real scanner dialog (showBarcodeScannerDialog) against a fake
// MobileScannerPlatform: how it closes, and that the camera is stopped before
// the code is handed over. What the web build does on top (mobile_scanner never
// stops its tracks there) is barcode_scan_web_test.dart.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'package:srisurart_pos/presentation/widgets/barcode_scan_button.dart';

class _FakeScanner extends MobileScannerPlatform {
  final _codes = StreamController<BarcodeCapture?>.broadcast();
  int started = 0;

  /// stop() or dispose(): both release the camera (✕ and back only dispose).
  int stopped = 0;

  /// When set, stop() waits for it.
  Completer<void>? stopGate;

  void see(String code) =>
      _codes.add(BarcodeCapture(barcodes: [Barcode(rawValue: code)]));

  @override
  Stream<BarcodeCapture?> get barcodesStream => _codes.stream;
  @override
  Stream<TorchState> get torchStateStream => const Stream.empty();
  @override
  Stream<double> get zoomScaleStateStream => const Stream.empty();
  @override
  Widget buildCameraView() => const SizedBox.expand();
  @override
  Future<MobileScannerViewAttributes> start(StartOptions startOptions) async {
    started++;
    return const MobileScannerViewAttributes(
      cameraDirection: CameraFacing.back,
      currentTorchMode: TorchState.unavailable,
      size: Size(640, 480),
    );
  }

  @override
  Future<void> stop() async {
    stopped++;
    await stopGate?.future;
  }

  @override
  Future<void> dispose() async => stopped++;
}

void main() {
  late _FakeScanner scanner;
  late MobileScannerPlatform original;
  setUpAll(() => original = MobileScannerPlatform.instance);
  final originalHold = scannerCameraHold;
  final originalPrepare = scannerPrepare;
  late int held;
  late int released;
  setUp(() {
    MobileScannerPlatform.instance = scanner = _FakeScanner();
    held = released = 0;
    scannerCameraHold = () {
      held++;
      return () => released++;
    };
  });
  tearDown(() {
    MobileScannerPlatform.instance = original;
    scannerCameraHold = originalHold;
    scannerPrepare = originalPrepare;
  });

  final dialog = find.byType(MobileScanner);
  final nav = GlobalKey<NavigatorState>();
  late List<String?> answers;

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 12; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> show(WidgetTester tester) async {
    answers = [];
    tester.view.physicalSize = const Size(1210, 834);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        home: const Scaffold(body: Text('form')),
      ),
    );
    unawaited(
      showBarcodeScannerDialog(
        nav.currentContext!,
      ).then<void>((v) => answers.add(v)),
    );
    await settle(tester);
  }

  Future<void> open(WidgetTester tester) async {
    await show(tester);
    expect(dialog, findsOneWidget);
    expect(scanner.started, 1);
  }

  testWidgets('a scan stops the camera, then answers and closes', (
    tester,
  ) async {
    await open(tester);
    scanner.stopGate = Completer<void>();
    scanner.see(' 8851 ');
    await settle(tester);
    expect(scanner.stopped, 1);
    expect(answers, isEmpty, reason: 'not before the camera is released');
    scanner.see('9999'); // still in view: the first code wins
    scanner.stopGate!.complete();
    await settle(tester);
    expect(answers, ['8851']);
    expect(dialog, findsNothing);
  });

  testWidgets('✕ and back answer null and stop the camera', (tester) async {
    await open(tester);
    await tester.tap(find.byIcon(Icons.close));
    await settle(tester);
    expect(answers, [null]);
    expect(dialog, findsNothing);
    expect(scanner.stopped, greaterThan(0));

    MobileScannerPlatform.instance = scanner = _FakeScanner();
    await open(tester);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(answers, [null]);
    expect(dialog, findsNothing);
    expect(scanner.stopped, greaterThan(0));
  });

  for (final (name, close) in <(String, Future<void> Function(WidgetTester))>[
    ('✕', (t) => t.tap(find.byIcon(Icons.close))),
    ('Escape', (t) => t.sendKeyEvent(LogicalKeyboardKey.escape)),
    ('a tap outside', (t) => t.tapAt(const Offset(5, 5))),
    ('back', (t) => t.binding.handlePopRoute()),
  ]) {
    testWidgets('$name releases the camera at once, not after the closing '
        'animation', (tester) async {
      await open(tester);
      expect((held, released), (1, 0));
      await close(tester);
      await tester.pump();
      expect(released, greaterThan(0));
      expect(dialog, findsOneWidget, reason: 'still animating out');
      await settle(tester);
      expect(answers, [null]);
    });
  }

  testWidgets('closed while the decoder loads: ready during the closing '
      'animation, it still opens no camera', (tester) async {
    final ready = Completer<String?>();
    scannerPrepare = () => ready.future;
    await show(tester);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pump();
    ready.complete(null);
    await tester.pump();
    expect(find.byType(Dialog), findsOneWidget, reason: 'still animating out');
    await settle(tester);
    expect(answers, [null]);
    expect((held, scanner.started), (0, 0));
  });

  testWidgets(
    'closed by hand while the camera stops: only the scanner closes',
    (tester) async {
      await open(tester);
      scanner.stopGate = Completer<void>();
      scanner.see('8851');
      await tester.pump();
      await tester.tap(find.byIcon(Icons.close));
      await tester.pump();
      scanner.stopGate!.complete();
      await settle(tester);
      expect(answers, [null]);
      expect(
        find.text('form'),
        findsOneWidget,
        reason: 'the page is not popped',
      );
    },
  );

  testWidgets('a scan while another route is on top closes the scanner under '
      'it and leaves that route', (tester) async {
    await open(tester);
    unawaited(
      showDialog<void>(
        context: nav.currentContext!,
        builder: (_) => const AlertDialog(content: Text('on top')),
      ),
    );
    await settle(tester);
    scanner.see('8851');
    await settle(tester);
    expect(answers, ['8851']);
    expect(find.text('on top'), findsOneWidget);
    nav.currentState!.pop();
    await settle(tester);
    expect(dialog, findsNothing);
    expect(find.text('form'), findsOneWidget);
  });
}
