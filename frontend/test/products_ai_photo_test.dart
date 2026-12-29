// ถ่ายรูปให้ AI กรอก on the Add-product form (02_API_SCREENS.md §3.2.1), against
// a fake server: on, off, slow, error, cancelled and late answers. The scanner
// is the `barcodeScanner` seam, the camera a fake CameraPlatform.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:srisurart_pos/core/errors/pos_exception.dart';
import 'package:srisurart_pos/core/network/api_client.dart';
import 'package:srisurart_pos/core/utils/product_photo.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/api_products_repository.dart';
import 'package:srisurart_pos/data/repositories/products_repository.dart';
import 'package:srisurart_pos/data/services/tenant_cache_guard.dart';
import 'package:srisurart_pos/data/sync/sync_facade.dart';
import 'package:srisurart_pos/presentation/blocs/auth_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/cart_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/pending_quote_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/ui_zoom_cubit.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/screens/products_screen.dart';
import 'package:srisurart_pos/presentation/widgets/barcode_scan_button.dart';
import 'package:srisurart_pos/presentation/widgets/product_image_editor.dart';
import 'package:srisurart_pos/presentation/widgets/ui_zoom.dart';

import 'support/fake_camera_platform.dart';
import 'support/fake_sync_facade.dart';
import 'support/product_form.dart';
import 'support/product_image_test_auth.dart';

const _suggestPath = '/api/v1/ai/product-suggestions';
const _answer = {
  'name': 'Toyota ATF 946 ml',
  'nameTH': 'น้ำมันเกียร์ 946 มล.',
  'brand': 'TOYOTA',
  'category': 'น้ำมัน',
  'unsure': ['nameTH'],
};
const _blank = {
  'name': null,
  'nameTH': 'กรองน้ำมันเครื่อง',
  'brand': null,
  'category': null,
  'unsure': ['name', 'brand', 'category'],
};

http.Response _ok(Object? data) => http.Response(
  jsonEncode({'status': 'success', 'data': data}),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

http.Response _refuse(int status, String code, [String message = 'x']) =>
    http.Response(
      jsonEncode({
        'status': 'error',
        'error': {'code': code, 'message': message},
      }),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

class _Server {
  http.Response Function() status = () => _ok({'productSuggestions': true});

  /// One per photo, in order; the last one repeats.
  List<FutureOr<http.Response> Function()> answers = [() => _ok(_answer)];
  final sent = <http.Request>[];
  int _photos = 0;
  int _products = 0;

  List<http.Request> where(String method, String end) => sent
      .where((r) => r.method == method && r.url.path.endsWith(end))
      .toList();
  List<http.Request> get photos => where('POST', _suggestPath);
  List<http.Request> get creates => where('POST', '/products');

  Future<http.Response> handle(http.Request req) async {
    sent.add(req);
    final path = req.url.path;
    if (path == '/api/v1/ai/status') return status();
    if (path == _suggestPath) {
      final i = _photos++;
      return answers[i < answers.length ? i : answers.length - 1]();
    }
    if (req.method == 'POST' && path == '/api/v1/products') {
      final n = (++_products).toString().padLeft(12, '0');
      return _ok({
        ...(jsonDecode(req.body) as Map<String, dynamic>),
        'id': '0199c3a0-2222-7abc-8def-$n',
        'imageKey': null,
      });
    }
    if (req.method == 'PUT' && path.endsWith('/image')) {
      return _ok({'imageKey': 'a' * 32});
    }
    return _ok(<Object>[]);
  }
}

void main() {
  late CameraPlatform savedCamera;
  setUpAll(() async {
    savedCamera = CameraPlatform.instance;
    await initializeDateFormatting('th', null);
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  final jpeg = Uint8List.fromList(fakeCameraPng); // any decodable picture
  final savedScanner = barcodeScanner;
  late FakeCameraPlatform camera;
  late List<String?> scans; // what each scan answers, in order
  late int scanned;

  setUp(() {
    camera = FakeCameraPlatform();
    CameraPlatform.instance = camera;
    scans = [];
    scanned = 0;
    barcodeScanner = (_) async =>
        scanned < scans.length ? scans[scanned++] : null;
    productPhotoShrinker = (_) async => jpeg;
  });
  tearDown(() {
    barcodeScanner = savedScanner;
    CameraPlatform.instance = savedCamera;
    productPhotoShrinker = shrinkProductPhoto;
    productPhotoPicker = pickProductPhotoBytes;
  });

  final shoot = find.byKey(const Key('ai-photo-camera'));
  final file = find.byKey(const Key('ai-photo-file'));
  final paste = find.byKey(const Key('ai-paste-open'));
  final reading = find.byKey(const Key('ai-photo-reading'));
  final notice = find.textContaining('ห้ามถ่ายใบเสร็จ ข้อมูลลูกค้า หรือคน');
  final cancel = find.byKey(const Key('ai-photo-cancel'));
  final error = find.byKey(const Key('ai-photo-error'));
  final retry = find.byKey(const Key('ai-photo-retry'));
  final unsureNote = find.byKey(const Key('ai-unsure-note'));
  final brandCleared = find.byKey(const Key('ai-photo-brand-cleared'));
  final summary = find.byKey(const Key('ai-paste-summary'));
  final shutter = find.byKey(const Key('sale-camera-shutter'));
  final save = find.byKey(const Key('product-save'));
  final saveNext = find.byKey(const Key('product-save-next'));
  final preview = find.byKey(const Key('product-image-local-preview'));
  const unsureMark = 'AI ไม่แน่ใจ — ตรวจ';
  const blankMark = 'AI อ่านไม่ได้ — กรอกเอง';
  const filledMark = 'จาก AI — ตรวจ';

  // The category Row overflows a few px in the test font (pre-existing).
  void allowOverflow(WidgetTester tester) {
    final e = tester.takeException();
    if (e == null) return;
    expect(e.toString(), contains('A RenderFlex overflowed by'));
  }

  Future<void> settle(WidgetTester tester, [bool Function()? done]) async {
    for (var i = 0; i < 60; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await tester.pump(const Duration(milliseconds: 40));
      if (done != null && done()) break;
      if (done == null && i >= 14) break;
    }
    allowOverflow(tester);
  }

  // Controllers by position (see support/product_form.dart).
  TextEditingController at(WidgetTester tester, int i) => tester
      .widget<EditableText>(
        find
            .descendant(
              of: find.byType(Dialog),
              matching: find.byType(EditableText),
            )
            .at(i),
      )
      .controller;
  String code(WidgetTester t) => at(t, 0).text;
  String nameEn(WidgetTester t) => at(t, 1).text;
  String nameTh(WidgetTester t) => at(t, 2).text;
  String brand(WidgetTester t) => at(t, 3).text;
  String? category(WidgetTester t) => t
      .widget<DropdownButtonFormField<String>>(
        find.byType(DropdownButtonFormField<String>),
      )
      .initialValue;
  Future<void> type(WidgetTester t, int i, String text) async {
    await t.enterText(
      find
          .descendant(
            of: find.byType(Dialog),
            matching: find.byType(EditableText),
          )
          .at(i),
      text,
    );
    await t.pump();
    allowOverflow(t);
  }

  Future<void> tap(WidgetTester t, Finder f, [bool Function()? done]) async {
    await t.ensureVisible(f);
    await t.tap(f);
    await settle(t, done);
  }

  /// Scan (when no code is there) → camera → one shot.
  Future<void> photo(WidgetTester t, [bool Function()? done]) async {
    await tap(t, shoot, () => shutter.evaluate().isNotEmpty);
    await settle(t);
    await tap(t, shutter, done);
    await settle(t);
  }

  Future<void> run(
    WidgetTester tester, {
    String role = 'owner',
    bool api = true,
    _Server? server,
    required Future<void> Function(AppDatabase db, _Server server) body,
  }) async {
    tester.view.physicalSize = const Size(1210, 834);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory(), seedDemoData: false);
    final fake = server ?? _Server();
    await tester.runAsync(() async {
      await db.into(db.appMeta).insert(
        AppMetaCompanion.insert(
          key: TenantCacheGuard.tenantKey,
          value: '0199c3a0-1111-7abc-8def-0123456789ab',
        ),
      );
      await db.into(db.products).insert(
        ProductsCompanion.insert(
          id: 'old',
          partNo: 'OLD-1',
          name: 'Old',
          nameTH: '',
          category: 'เบรก',
          brand: 'BENDIX',
          price: 1,
          cost: 1,
          stock: 1,
          minStock: 1,
          updatedAt: Value(DateTime.utc(2026)),
        ),
      );
      final client = ApiClient(
        baseUrl: 'https://shop.test',
        httpClient: MockClient(fake.handle),
      );
      final cubit = AuthCubit(authRepository: SignedInAs(role));
      await cubit.init();
      await tester.pumpWidget(
        MultiRepositoryProvider(
          providers: [
            ...repositoryProviders(db, useApiRepositories: false),
            RepositoryProvider<ProductsRepository>.value(
              value: api
                  ? ApiProductsRepository(db, client)
                  : ProductsRepository(db),
            ),
            RepositoryProvider<SyncFacade>.value(
              value: FakeSyncFacade(initialStatus: SyncStatus.online),
            ),
          ],
          child: MultiBlocProvider(
            providers: [
              BlocProvider<AuthCubit>.value(value: cubit),
              BlocProvider<UiZoomCubit>(create: (_) => UiZoomCubit()),
              BlocProvider<PendingQuoteCubit>(
                create: (_) => PendingQuoteCubit(),
              ),
              BlocProvider<CartCubit>(create: (_) => CartCubit()),
            ],
            child: MaterialApp(
              builder: (context, child) => UiZoom(zoom: 1.0, child: child!),
              home: const Scaffold(body: ProductsScreen()),
            ),
          ),
        ),
      );
      await settle(tester);
      await tester.tap(find.text('เพิ่มสินค้า'));
      await settle(tester);
      expect(find.text('เพิ่มสินค้าใหม่'), findsOneWidget);
      await body(db, fake);
      allowOverflow(tester);
      await tester.pumpWidget(const SizedBox());
      await cubit.close();
      await db.close();
    });
  }

  group('hidden, and the form as before', () {
    void expectHidden() {
      expect(shoot, findsNothing);
      expect(file, findsNothing);
      expect(find.textContaining('ถ่ายรูป'), findsNothing);
      expect(notice, findsNothing);
      expect(paste, findsOneWidget, reason: 'the paste button stays');
    }

    for (final (name, reply) in [
      ('off', () => _ok({'productSuggestions': false})),
      ('404 from an older server', () => _refuse(404, 'NOT_FOUND')),
      ('a proxy error page', () => http.Response('<html>', 502)),
      ('unreachable', () => throw http.ClientException('gone')),
    ]) {
      testWidgets(name, (tester) async {
        await run(
          tester,
          server: _Server()..status = reply,
          body: (db, server) async {
            expect(server.where('GET', '/ai/status'), hasLength(1));
            expectHidden();
          },
        );
      });
    }

    testWidgets('the Drift build never asks', (tester) async {
      await run(
        tester,
        api: false,
        body: (db, server) async {
          expect(server.sent, isEmpty);
          expectHidden();
        },
      );
    });

    testWidgets('AI_DISABLED on the photo hides the buttons', (tester) async {
      await run(
        tester,
        server: _Server()..answers = [() => _refuse(503, 'AI_DISABLED')],
        body: (db, server) async {
          scans = ['NEW-1'];
          await photo(tester, () => error.evaluate().isNotEmpty);
          expect(shoot, findsNothing);
          expect(retry, findsNothing);
          expect(paste, findsOneWidget);
          expect(code(tester), 'NEW-1');
        },
      );
    });
  });

  testWidgets('scan, one shot → name, Thai name, brand, category; the code is '
      'the scanned one; the unsure field is marked', (tester) async {
    await run(
      tester,
      body: (db, server) async {
        scans = ['8851234567890'];
        await photo(tester, () => summary.evaluate().isNotEmpty);
        expect(shutter, findsNothing, reason: 'closed after one shot');
        expect(camera.open, 0);
        expect(code(tester), '8851234567890');
        expect(nameEn(tester), 'Toyota ATF 946 ml');
        expect(nameTh(tester), 'น้ำมันเกียร์ 946 มล.');
        expect(brand(tester), 'TOYOTA');
        expect(category(tester), 'น้ำมัน');
        expect(find.text(unsureMark), findsOneWidget);
        expect(find.text(filledMark), findsNWidgets(3));
        expect(unsureNote, findsOneWidget);
        expect(find.textContaining('ไม่แน่ใจ: ชื่อ (TH)'), findsOneWidget);

        final req = server.photos.single;
        expect(req.headers['content-type'], 'image/jpeg');
        expect(req.headers.containsKey('Idempotency-Key'), isFalse);
        expect(req.bodyBytes, jpeg);

        await type(tester, 2, 'น้ำมันเกียร์โตโยต้า');
        expect(find.text(unsureMark), findsNothing);
        expect(unsureNote, findsNothing);
      },
    );
  });

  testWidgets('what the AI could not read is blank and marked', (tester) async {
    await run(
      tester,
      server: _Server()..answers = [() => _ok(_blank)],
      body: (db, server) async {
        scans = ['NEW-1'];
        await photo(tester, () => summary.evaluate().isNotEmpty);
        expect(nameEn(tester), '');
        expect(brand(tester), '');
        expect(category(tester), isNull);
        expect(find.text(blankMark), findsNWidgets(3));
        await completeProductForm(tester); // picks a category
        await tester.pump();
        expect(find.text(blankMark), findsNWidgets(2));
      },
    );
  });

  testWidgets('a category this shop does not have is left blank', (
    tester,
  ) async {
    await run(
      tester,
      server: _Server()
        ..answers = [
          () => _ok({..._answer, 'category': 'ยาง'}),
        ],
      body: (db, server) async {
        scans = ['NEW-1'];
        await photo(tester, () => summary.evaluate().isNotEmpty);
        expect(category(tester), isNull);
        expect(find.textContaining('ไม่มีประเภท "ยาง"'), findsOneWidget);
        expect(find.text(blankMark), findsOneWidget);
      },
    );
  });

  testWidgets('typed values are kept, also ones typed while waiting', (
    tester,
  ) async {
    final gate = Completer<http.Response>();
    await run(
      tester,
      server: _Server()..answers = [() => gate.future],
      body: (db, server) async {
        await type(tester, 0, 'TYPED-1');
        await photo(tester, () => reading.evaluate().isNotEmpty);
        expect(scanned, 0, reason: 'the code was there already');
        final codeField = tester.widget<EditableText>(
          find
              .descendant(
                of: find.byType(Dialog),
                matching: find.byType(EditableText),
              )
              .first,
        );
        expect(codeField.focusNode.hasFocus, isFalse);
        expect(reading, findsOneWidget);
        expect(shoot.evaluate(), isNotEmpty);
        expect(tester.widget<ButtonStyleButton>(shoot).onPressed, isNull);
        await type(tester, 1, 'My name');
        await type(tester, 5, '250');
        pickFirstCategory(tester);
        await tester.pump();
        final picked = category(tester);

        gate.complete(_ok(_answer));
        await settle(tester, () => summary.evaluate().isNotEmpty);
        expect(code(tester), 'TYPED-1');
        expect(nameEn(tester), 'My name');
        expect(at(tester, 5).text, '250');
        expect(category(tester), picked);
        expect(brand(tester), 'TOYOTA');
        expect(
          find.textContaining('ไม่ทับช่องที่มีข้อมูลแล้ว: ชื่อ (EN), ประเภทสินค้า'),
          findsOneWidget,
        );
      },
    );
  });

  testWidgets('a second photo replaces the first one\'s untouched values', (
    tester,
  ) async {
    await run(
      tester,
      server: _Server()..answers = [() => _ok(_answer), () => _ok(_blank)],
      body: (db, server) async {
        scans = ['NEW-1'];
        await photo(tester, () => summary.evaluate().isNotEmpty);
        await photo(tester, () => server.photos.length == 2);
        expect(nameEn(tester), '');
        expect(nameTh(tester), 'กรองน้ำมันเครื่อง');
        expect(brand(tester), '');
        expect(category(tester), isNull);
      },
    );
  });

  testWidgets('cancelled: the late answer is dropped, the photo can be sent '
      'again', (tester) async {
    final gate = Completer<http.Response>();
    await run(
      tester,
      server: _Server()..answers = [() => gate.future, () => _ok(_answer)],
      body: (db, server) async {
        scans = ['NEW-1'];
        expect(notice, findsOneWidget, reason: 'before the first photo');
        await photo(tester, () => reading.evaluate().isNotEmpty);
        await tap(tester, cancel);
        expect(reading, findsNothing);
        expect(notice, findsOneWidget, reason: 'and before the next one');
        gate.complete(_ok(_answer));
        await settle(tester);
        expect(nameEn(tester), '');

        await tap(tester, retry, () => summary.evaluate().isNotEmpty);
        expect(nameEn(tester), 'Toyota ATF 946 ml');
        expect(server.photos, hasLength(2));
        expect(camera.shots, 1);
      },
    );
  });

  for (final (name, reply, text) in [
    ('AI off', () => _refuse(503, 'AI_UNAVAILABLE'), 'ตอนนี้ใช้ AI ไม่ได้ กรุณากรอกเอง'),
    ('slow', () => _refuse(504, 'AI_TIMEOUT'), 'AI ตอบช้าเกินไป กรุณากรอกเอง หรือลองใหม่'),
    ('busy', () => _refuse(503, 'AI_BUSY'), 'AI กำลังอ่านรูปอื่นอยู่ กรุณารอสักครู่'),
    ('nginx page', () => http.Response('<html>', 504), 'ตอนนี้ใช้ AI ไม่ได้ กรุณากรอกเอง'),
    ('not the contract\'s shape', () => _ok('?'), 'ตอนนี้ใช้ AI ไม่ได้ กรุณากรอกเอง'),
    (
      'no reply at all',
      () => throw ApiTimeoutException(const Duration(seconds: 30), Uri()),
      'AI ตอบช้าเกินไป กรุณากรอกเอง หรือลองใหม่',
    ),
    (
      'no network',
      () => throw http.ClientException('gone'),
      'เกิดข้อผิดพลาดในการเชื่อมต่อกับเซิร์ฟเวอร์',
    ),
  ]) {
    testWidgets('error ($name): says why, typing works, retry sends the same '
        'photo', (tester) async {
      await run(
        tester,
        server: _Server()..answers = [reply, () => _ok(_answer)],
        body: (db, server) async {
          scans = ['NEW-1'];
          await photo(tester, () => error.evaluate().isNotEmpty);
          expect(find.text(text), findsOneWidget);
          await type(tester, 1, 'By hand');
          expect(nameEn(tester), 'By hand');
          await tap(tester, retry, () => summary.evaluate().isNotEmpty);
          expect(error, findsNothing);
          expect(brand(tester), 'TOYOTA');
          expect(nameEn(tester), 'By hand');
          expect(server.photos[1].bodyBytes, server.photos[0].bodyBytes);
        },
      );
    });
  }

  testWidgets('a code that exists stops before the photo; the next press scans '
      'again', (tester) async {
    await run(
      tester,
      body: (db, server) async {
        scans = ['old-1', 'NEW-1'];
        await tap(tester, shoot);
        expect(
          find.byKey(const Key('product-scan-duplicate')),
          findsOneWidget,
        );
        expect(camera.created, isEmpty);
        await photo(tester, () => summary.evaluate().isNotEmpty);
        expect(code(tester), 'NEW-1');
      },
    );
  });

  testWidgets('scanner closed: no photo, the form waits for a typed code', (
    tester,
  ) async {
    await run(
      tester,
      body: (db, server) async {
        await tap(tester, shoot);
        expect(camera.created, isEmpty);
        await tap(tester, file);
        expect(find.text('กรุณากรอกรหัสสินค้า'), findsOneWidget);
        await type(tester, 0, 'TYPED-1');
        await photo(tester, () => summary.evaluate().isNotEmpty);
        expect(code(tester), 'TYPED-1');
      },
    );
  });

  testWidgets('a picked file works like a shot; an unreadable one can be '
      'picked again', (tester) async {
    await run(
      tester,
      body: (db, server) async {
        productPhotoPicker = () async => jpeg;
        productPhotoShrinker = (_) async =>
            throw const PosException('IMAGE_UNREADABLE', 'อ่านรูปไม่ได้');
        await type(tester, 0, 'TYPED-1');
        await tap(tester, file, () => error.evaluate().isNotEmpty);
        expect(find.text('อ่านรูปไม่ได้'), findsOneWidget);
        expect(tester.widget<ButtonStyleButton>(save).onPressed, isNotNull);
        productPhotoShrinker = (_) async => jpeg;
        await tap(tester, retry, () => summary.evaluate().isNotEmpty);
        expect(nameEn(tester), 'Toyota ATF 946 ml');
        expect(camera.created, isEmpty);
      },
    );
  });

  testWidgets('owner loop: บันทึกและเพิ่มต่อ stores the same photo, then goes '
      'straight to scan and camera with nothing carried over', (tester) async {
    await run(
      tester,
      server: _Server()..answers = [() => _ok(_answer), () => _ok(_blank)],
      body: (db, server) async {
        scans = ['NEW-1', 'NEW-2'];
        await photo(tester, () => summary.evaluate().isNotEmpty);
        expect(preview, findsOneWidget, reason: 'no second shot needed');
        await type(tester, 5, '250');
        await type(tester, 8, '4');
        await tap(tester, saveNext, () => shutter.evaluate().isNotEmpty);
        expect(shutter, findsOneWidget, reason: 'the camera is open again');
        expect(server.where('PUT', '/image').single.bodyBytes, jpeg);

        await settle(tester);
        await tap(tester, shutter, () => server.photos.length == 2);
        await settle(tester);
        expect(code(tester), 'NEW-2');
        expect(nameEn(tester), '');
        expect(nameTh(tester), 'กรองน้ำมันเครื่อง');
        expect(brand(tester), '', reason: 'not the last product\'s');
        expect(
          tester.widget<Text>(summary).data,
          contains('ล้างแบรนด์ของชิ้นก่อนแล้ว'),
        );
        expect(category(tester), isNull);
        expect(at(tester, 5).text, '');
        final first = jsonDecode(server.creates.single.body) as Map;
        expect(first['partNo'], 'NEW-1');
        expect(first['brand'], 'TOYOTA');
      },
    );
  });

  testWidgets('the brand of the last product goes when the next photo is sent, '
      'even if the AI fails', (tester) async {
    await run(
      tester,
      server: _Server()
        ..answers = [
          () => _ok(_answer),
          () => _refuse(503, 'AI_UNAVAILABLE'),
          () => _ok(_answer),
        ],
      body: (db, server) async {
        scans = ['NEW-1', 'NEW-2'];
        await photo(tester, () => summary.evaluate().isNotEmpty);
        expect(brandCleared, findsNothing);
        await type(tester, 5, '250');
        await type(tester, 8, '4');
        await tap(tester, saveNext, () => shutter.evaluate().isNotEmpty);
        await settle(tester);
        await tap(tester, shutter, () => error.evaluate().isNotEmpty);
        expect(brand(tester), '');
        expect(brandCleared, findsOneWidget, reason: 'the user is told');
        await tap(tester, retry, () => summary.evaluate().isNotEmpty);
        expect(brand(tester), 'TOYOTA');
        expect(brandCleared, findsNothing);
        expect(
          tester.widget<Text>(summary).data,
          isNot(contains('ล้างแบรนด์')),
        );
      },
    );
  });

  testWidgets('a save drops the photo still being read: the late answer lands '
      'in neither product', (tester) async {
    final gate = Completer<http.Response>();
    await run(
      tester,
      server: _Server()..answers = [() => gate.future],
      body: (db, server) async {
        scans = ['NEW-1'];
        await photo(tester, () => reading.evaluate().isNotEmpty);
        await completeProductForm(tester);
        await type(tester, 1, 'By hand');
        await tap(tester, saveNext, () => server.creates.isNotEmpty);
        await settle(tester);
        gate.complete(_ok(_answer));
        await settle(tester);
        expect(code(tester), '');
        expect(nameEn(tester), '');
        expect(brand(tester), '');
        expect(category(tester), isNull);
        expect(reading, findsNothing);
        expect(error, findsNothing);
        final body = jsonDecode(server.creates.single.body) as Map;
        expect(body['name'], 'By hand');
        expect(body['brand'], '');
      },
    );
  });

  testWidgets('a form closed while the AI reads: the answer goes nowhere', (
    tester,
  ) async {
    final gate = Completer<http.Response>();
    await run(
      tester,
      server: _Server()..answers = [() => gate.future],
      body: (db, server) async {
        scans = ['NEW-1'];
        await photo(tester, () => reading.evaluate().isNotEmpty);
        await tester.tap(find.widgetWithText(OutlinedButton, 'ยกเลิก'));
        await settle(tester);
        expect(find.byType(Dialog), findsNothing);
        gate.complete(_ok(_answer));
        await settle(tester);
        expect(tester.takeException(), isNull);
      },
    );
  });

  testWidgets('staff: the photo is for the AI only, nothing is stored', (
    tester,
  ) async {
    await run(
      tester,
      role: 'staff',
      body: (db, server) async {
        scans = ['NEW-1'];
        await photo(tester, () => summary.evaluate().isNotEmpty);
        expect(preview, findsNothing);
        await type(tester, 5, '250');
        await type(tester, 8, '4');
        await tap(tester, save, () => find.byType(Dialog).evaluate().isEmpty);
        expect(server.creates, hasLength(1));
        expect(server.where('PUT', '/image'), isEmpty);
      },
    );
  });

  testWidgets('a picture the owner picked is not replaced by the AI photo', (
    tester,
  ) async {
    final own = Uint8List.fromList(jpeg);
    await run(
      tester,
      body: (db, server) async {
        productPhotoPicker = () async => own;
        productPhotoShrinker = (b) async => b;
        await tap(
          tester,
          find.byKey(const Key('product-image-pick')),
          () => preview.evaluate().isNotEmpty,
        );
        productPhotoShrinker = (_) async => jpeg;
        scans = ['NEW-1'];
        await photo(tester, () => summary.evaluate().isNotEmpty);
        final image = tester.widget<Image>(preview).image as ResizeImage;
        final shown = image.imageProvider as MemoryImage;
        expect(identical(shown.bytes, own), isTrue);
      },
    );
  });

  // ── Review of PR #855 ──
  final check = find.byKey(const Key('ai-paste-check'));
  final stale = find.byKey(const Key('ai-photo-stale'));
  final clearStale = find.byKey(const Key('ai-photo-stale-clear'));
  final removePicture = find.byKey(const Key('product-image-remove'));

  /// วางข้อมูลจาก AI with a name, a brand and a CHECK line.
  Future<void> pasteAi(WidgetTester t) async {
    await tap(t, paste);
    await t.enterText(
      find.byKey(const Key('ai-paste-field')),
      '#SRI-PRODUCT v1\nNAME_EN: Pasted name\nBRAND: NGK\nCHECK: ตรวจรหัส 0/O',
    );
    await tap(t, find.byKey(const Key('ai-paste-apply')));
  }

  testWidgets('a paste while the AI reads cancels the photo; its late answer '
      'touches nothing', (tester) async {
    final gate = Completer<http.Response>();
    await run(
      tester,
      server: _Server()..answers = [() => gate.future, () => _ok(_blank)],
      body: (db, server) async {
        scans = ['NEW-1'];
        await photo(tester, () => reading.evaluate().isNotEmpty);
        await pasteAi(tester);
        expect(reading, findsNothing);
        gate.complete(_ok(_blank));
        await settle(tester);
        expect(nameEn(tester), 'Pasted name');
        expect(brand(tester), 'NGK');
        expect(check, findsOneWidget);

        // The same photo sent after all: pasted values and CHECK stay.
        await tap(tester, retry, () => server.photos.length == 2);
        await settle(tester);
        expect(nameEn(tester), 'Pasted name');
        expect(brand(tester), 'NGK');
        expect(nameTh(tester), 'กรองน้ำมันเครื่อง');
        expect(check, findsOneWidget);

        // Edited by hand: no pasted field is left, so a new answer ends it.
        await type(tester, 1, 'Mine');
        await type(tester, 3, 'Mine');
        await photo(tester, () => server.photos.length == 3);
        expect(check, findsNothing);
      },
    );
  });

  testWidgets('an empty second answer keeps the first values and only says '
      'the photo was not read', (tester) async {
    const nothing = {
      'name': null,
      'nameTH': null,
      'brand': null,
      'category': null,
      'unsure': ['name', 'nameTH', 'brand', 'category'],
    };
    await run(
      tester,
      server: _Server()..answers = [() => _ok(_answer), () => _ok(nothing)],
      body: (db, server) async {
        scans = ['NEW-1'];
        await photo(tester, () => summary.evaluate().isNotEmpty);
        await photo(tester, () => server.photos.length == 2);
        await settle(tester, () => error.evaluate().isNotEmpty);
        expect(nameEn(tester), 'Toyota ATF 946 ml');
        expect(nameTh(tester), 'น้ำมันเกียร์ 946 มล.');
        expect(brand(tester), 'TOYOTA');
        expect(category(tester), 'น้ำมัน');
        expect(find.text(unsureMark), findsOneWidget, reason: 'still marked');
        expect(find.text(blankMark), findsNothing);
        expect(find.textContaining('AI อ่านรูปนี้ไม่ออก'), findsOneWidget);
        // Trying again means another photo, not the same one.
        await tap(tester, retry, () => shutter.evaluate().isNotEmpty);
        expect(shutter, findsOneWidget);
      },
    );
  });

  testWidgets('the code changed after the photo: says so, one tap clears the '
      'photo and what the AI filled, not what was typed', (tester) async {
    await run(
      tester,
      body: (db, server) async {
        scans = ['NEW-1'];
        await photo(tester, () => summary.evaluate().isNotEmpty);
        await type(tester, 2, 'พิมพ์เอง');
        expect(stale, findsNothing);
        await type(tester, 0, 'NEW-2');
        expect(stale, findsOneWidget);
        await type(tester, 0, 'NEW-1');
        expect(stale, findsNothing, reason: 'back to the photo\'s code');
        await type(tester, 0, 'NEW-2');
        await tap(tester, clearStale);
        expect(stale, findsNothing);
        expect(preview, findsNothing);
        expect(nameEn(tester), '');
        expect(nameTh(tester), 'พิมพ์เอง');
        expect(brand(tester), '');
        expect(category(tester), isNull);
        expect(code(tester), 'NEW-2');

        await completeProductForm(tester);
        await tap(tester, save, () => find.byType(Dialog).evaluate().isEmpty);
        expect(server.creates, hasLength(1));
        expect(server.where('PUT', '/image'), isEmpty);
      },
    );
  });

  testWidgets('a new photo after the code changed starts from nothing of the '
      'old item, whatever the AI answers', (tester) async {
    await run(
      tester,
      server: _Server()
        ..answers = [
          () => _ok(_answer),
          () => _refuse(503, 'AI_UNAVAILABLE'),
        ],
      body: (db, server) async {
        scans = ['NEW-1'];
        await photo(tester, () => summary.evaluate().isNotEmpty);
        await type(tester, 0, 'NEW-2');
        await photo(tester, () => error.evaluate().isNotEmpty);
        expect(nameEn(tester), '');
        expect(brand(tester), '');
        expect(stale, findsNothing);
      },
    );
  });

  testWidgets('one decode at a time, also after the first one timed out', (
    tester,
  ) async {
    await run(
      tester,
      body: (db, server) async {
        final gates = <Completer<Uint8List>>[];
        productPhotoShrinker = (_) {
          gates.add(Completer<Uint8List>());
          return gates.last.future.timeout(
            // Stands in for the 20 s limit: the decode itself runs on.
            const Duration(days: 1),
          );
        };
        photoShrinkTimeout = const Duration(milliseconds: 200);
        addTearDown(() => photoShrinkTimeout = productPhotoProcessTimeout);
        scans = ['NEW-1'];
        await photo(tester, () => error.evaluate().isNotEmpty);
        expect(gates, hasLength(1));
        photoShrinkTimeout = productPhotoProcessTimeout;
        await tap(tester, retry);
        expect(gates, hasLength(1), reason: 'the first still runs');
        gates.first.complete(jpeg);
        await settle(tester, () => gates.length == 2);
        expect(gates, hasLength(2));
        gates.last.complete(jpeg);
        await settle(tester, () => summary.evaluate().isNotEmpty);
        expect(nameEn(tester), 'Toyota ATF 946 ml');
      },
    );
  });

  testWidgets('AI down: บันทึกและเพิ่มต่อ does not open the camera again; the '
      'next photo that works does', (tester) async {
    await run(
      tester,
      server: _Server()
        ..answers = [() => _refuse(504, 'AI_TIMEOUT'), () => _ok(_answer)],
      body: (db, server) async {
        scans = ['NEW-1', 'NEW-2', 'NEW-3'];
        await photo(tester, () => error.evaluate().isNotEmpty);
        await type(tester, 1, 'By hand');
        await completeProductForm(tester);
        await tap(tester, saveNext, () => server.creates.isNotEmpty);
        await settle(tester);
        expect(scanned, 1, reason: 'no scanner');
        expect(shutter, findsNothing);
        expect(tester.widget<ButtonStyleButton>(shoot).onPressed, isNotNull);

        await photo(tester, () => summary.evaluate().isNotEmpty);
        expect(code(tester), 'NEW-2');
        await type(tester, 5, '250');
        await type(tester, 8, '4');
        await tap(tester, saveNext, () => shutter.evaluate().isNotEmpty);
        expect(shutter, findsOneWidget, reason: 'the loop is back');
      },
    );
  });

  testWidgets('the owner can take the photo off the product: the AI values '
      'stay, nothing is uploaded; the next photo is used again', (tester) async {
    await run(
      tester,
      body: (db, server) async {
        scans = ['NEW-1'];
        await photo(tester, () => summary.evaluate().isNotEmpty);
        expect(preview, findsOneWidget);
        await tap(tester, removePicture);
        expect(preview, findsNothing);
        expect(removePicture, findsNothing);
        expect(nameEn(tester), 'Toyota ATF 946 ml');

        productPhotoShrinker = (_) async => Uint8List.fromList(jpeg);
        await photo(tester, () => server.photos.length == 2);
        expect(preview, findsOneWidget);
        await tap(tester, removePicture);
        await type(tester, 5, '250');
        await type(tester, 8, '4');
        await tap(tester, save, () => find.byType(Dialog).evaluate().isEmpty);
        expect(server.creates, hasLength(1));
        expect(server.where('PUT', '/image'), isEmpty);
      },
    );
  });

  test('the client waits longer than the server (25 s, AI_TIMEOUT_MS)', () {
    expect(
      ApiProductsRepository.aiSuggestionTimeout,
      greaterThan(const Duration(seconds: 25)),
    );
  });

  test('completing abort cancels the request on the wire', () async {
    final aborted = Completer<void>();
    final client = ApiClient(
      baseUrl: 'https://shop.test',
      httpClient: MockClient.streaming((req, _) async {
        await (req as http.AbortableRequest).abortTrigger;
        aborted.complete();
        throw http.RequestAbortedException(req.url);
      }),
    );
    final db = AppDatabase(NativeDatabase.memory(), seedDemoData: false);
    addTearDown(db.close);
    final abort = Completer<void>();
    final call = ApiProductsRepository(
      db,
      client,
    ).suggestFromPhotos([jpeg], abort: abort.future);
    final failed = expectLater(call, throwsA(isA<PosException>()));
    await Future<void>.delayed(Duration.zero);
    abort.complete();
    await aborted.future;
    await failed;
  });
}
