// Adding a product by photo, against a fake server and a fake camera: the
// normal way, one test per row of the bad-case table, and the rules (the code
// never from the AI, nothing of one box reaches the next, one stock adjustment
// however often it is tapped). What the camera "sees" are the seams
// `frameCodeReader` (live) and `photoCodeReader` (in a photo).

import 'dart:async';
import 'dart:convert';

import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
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
import 'package:srisurart_pos/core/router/app_router.dart';
import 'package:srisurart_pos/core/utils/product_photo.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/api/api_wire.dart';
import 'package:srisurart_pos/data/repositories/api_products_repository.dart';
import 'package:srisurart_pos/data/repositories/products_repository.dart';
import 'package:srisurart_pos/data/services/tenant_cache_guard.dart';
import 'package:srisurart_pos/data/sync/sync_facade.dart';
import 'package:srisurart_pos/presentation/blocs/auth_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/cart_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/pending_quote_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/ui_zoom_cubit.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/screens/add_by_photo.dart';
import 'package:srisurart_pos/presentation/screens/products_screen.dart';
import 'package:srisurart_pos/presentation/widgets/photo_code_reader.dart';
import 'package:srisurart_pos/presentation/widgets/product_image_editor.dart';
import 'package:srisurart_pos/presentation/widgets/ui_zoom.dart';

import 'support/fake_camera_platform.dart';
import 'support/fake_sync_facade.dart';
import 'support/product_image_test_auth.dart';

const _suggestPath = '/api/v1/ai/product-suggestions';
const _answer = {
  'name': 'Toyota ATF 946 ml',
  'nameTH': 'น้ำมันเกียร์ 946 มล.',
  'brand': 'TOYOTA',
  'category': 'น้ำมัน',
  'compat': 'Hilux Revo',
  'unsure': ['nameTH', 'compat'],
};
const _blank = {
  'name': null,
  'nameTH': null,
  'brand': null,
  'category': null,
  'unsure': ['name', 'nameTH', 'brand', 'category'],
};

http.Response _ok(Object? data) => http.Response(
  jsonEncode({'status': 'success', 'data': data}),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

http.Response _refuse(int status, String code) => http.Response(
  jsonEncode({
    'status': 'error',
    'error': {'code': code, 'message': 'x'},
  }),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

class _Server {
  http.Response Function() status = () => _ok({'productSuggestions': true});

  /// One per question, in order; the last one repeats.
  List<FutureOr<http.Response> Function()> answers = [() => _ok(_answer)];
  FutureOr<http.Response?> Function()? onCreate;
  FutureOr<http.Response?> Function()? onAdjust;
  FutureOr<http.Response?> Function()? onImage;
  final sent = <http.Request>[];
  int _questions = 0;
  int _products = 0;

  List<http.Request> where(String method, String end) => sent
      .where((r) => r.method == method && r.url.path.endsWith(end))
      .toList();
  List<http.Request> get questions => where('POST', _suggestPath);
  List<http.Request> get creates => where('POST', '/products');
  List<http.Request> get adjusts => where('POST', '/adjust-stock');
  List<http.Request> get pictures => where('PUT', '/image');
  Map<String, dynamic> created(int i) =>
      jsonDecode(creates[i].body) as Map<String, dynamic>;

  Future<http.Response> handle(http.Request req) async {
    sent.add(req);
    final path = req.url.path;
    if (path == '/api/v1/ai/status') return status();
    if (path == _suggestPath) {
      final i = _questions++;
      return answers[i < answers.length ? i : answers.length - 1]();
    }
    if (req.method == 'POST' && path == '/api/v1/products') {
      if (await onCreate?.call() case final r?) return r;
      final n = (++_products).toString().padLeft(12, '0');
      return _ok({
        ...(jsonDecode(req.body) as Map<String, dynamic>),
        'id': '0199c3a0-2222-7abc-8def-$n',
        'imageKey': null,
      });
    }
    if (path.endsWith('/adjust-stock')) {
      if (await onAdjust?.call() case final r?) return r;
      return _ok({'productId': 'old', 'stockAfter': 13});
    }
    if (req.method == 'PUT' && path.endsWith('/image')) {
      if (await onImage?.call() case final r?) return r;
      return _ok({'imageKey': 'a' * 32});
    }
    return _ok(<Object>[]);
  }
}

class _Repo extends ApiProductsRepository {
  _Repo(super.db, super.apiClient);
  static bool failGetAll = false;

  /// add() finds the code taken and answers null, as the interface allows.
  static bool addFindsDuplicate = false;

  @override
  Future<ProductRow?> add(ProductsCompanion data) async {
    if (!addFindsDuplicate) return super.add(data);
    final old = await (db.select(
      db.products,
    )..where((t) => t.id.equals('old'))).getSingle();
    await db
        .into(db.products)
        .insert(old.copyWith(id: 'other', partNo: data.partNo.value));
    return null;
  }

  @override
  Future<List<ProductRow>> getAll() =>
      failGetAll ? Future.error(StateError('no list')) : super.getAll();
}

void main() {
  late CameraPlatform savedCamera;
  setUpAll(() async {
    savedCamera = CameraPlatform.instance;
    await initializeDateFormatting('th', null);
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  late FakeCameraPlatform camera;

  /// The codes in front of the camera now, and in a photo taken now.
  late List<String> live;
  late List<String> still;

  /// Every shrunk photo is another picture (a new trailing byte).
  late int shrunk;

  setUp(() {
    camera = FakeCameraPlatform();
    CameraPlatform.instance = camera;
    live = [];
    still = [];
    shrunk = 0;
    frameCodeReader = () async => live;
    photoCodeReader = (_) async => still;
    productPhotoShrinker = (_) async =>
        Uint8List.fromList([...fakeCameraPng, ++shrunk]);
  });
  tearDown(() {
    PendingWrites.now = DateTime.now;
    CameraPlatform.instance = savedCamera;
    productPhotoShrinker = shrinkProductPhoto;
    productPhotosPicker = pickProductPhotos;
    photoShrinkTimeout = productPhotoProcessTimeout;
    aiSlowAfter = const Duration(seconds: 8);
  });

  Finder key(String k) => find.byKey(Key(k));
  final shutter = key('camera-shutter');
  final next = key('camera-next');
  final padDone = key('pad-done');
  final cardMain = key('card-main');
  final seen = key('seen-code');
  final note = key('card-ai-note');
  final form = find.byType(Dialog);
  bool closed() =>
      find.byType(AddByPhotoPage, skipOffstage: false).evaluate().isEmpty;

  bool shown(Finder f) => f.evaluate().isNotEmpty;

  Future<void> settle(WidgetTester tester, [bool Function()? done]) async {
    for (var i = 0; i < 80; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await tester.pump(const Duration(milliseconds: 40));
      if (done != null && done()) break;
      if (done == null && i >= 11) break;
    }
    // The form's category row overflows a few px in the test font.
    final e = tester.takeException();
    if (e != null) expect(e.toString(), contains('A RenderFlex overflowed by'));
  }

  Future<void> tap(WidgetTester t, Finder f, [bool Function()? done]) async {
    await t.ensureVisible(f);
    await t.tap(f);
    await settle(t, done);
  }

  Future<void> shoot(WidgetTester t, {List<String> codes = const []}) async {
    still = codes;
    final before = camera.shots;
    await tap(t, shutter, () => camera.shots > before);
    await settle(t);
  }

  Future<void> pad(WidgetTester t, String number) async {
    for (final c in number.split('')) {
      await t.ensureVisible(key('pad-$c'));
      await t.tap(key('pad-$c'));
      await t.pump();
    }
    await tap(t, padDone);
  }

  Future<void> typeStep(WidgetTester t, String text) async {
    await t.enterText(key('step-text'), text);
    await t.pump();
    await tap(t, key('step-text-done'));
  }

  /// One box: a photo with [code] on it, price and count, up to the card.
  Future<void> toCard(
    WidgetTester t, {
    String code = 'NEW-1',
    String price = '185',
    String count = '4',
  }) async {
    await shoot(t, codes: [code]);
    await tap(t, next);
    await pad(t, price);
    await pad(t, count);
    expect(cardMain, findsOneWidget);
  }

  String label(WidgetTester t) => t
      .widget<Text>(
        find.descendant(of: cardMain, matching: find.byType(Text)).first,
      )
      .data!;
  Finder on(String card, String text) =>
      find.descendant(of: key(card), matching: find.textContaining(text));

  Future<void> run(
    WidgetTester tester, {
    String role = 'owner',
    bool api = true,
    bool router = false,
    bool open = true,
    ApiProductsRepository Function(AppDatabase, ApiClient) repo =
        ApiProductsRepository.new,
    _Server? server,
    Size size = const Size(1180, 820),
    TargetPlatform platform = TargetPlatform.iOS,
    required Future<void> Function(AppDatabase db, _Server server) body,
  }) async {
    debugDefaultTargetPlatformOverride = platform;
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory(), seedDemoData: false);
    final fake = server ?? _Server();
    try {
      await tester.runAsync(() async {
        await db
            .into(db.appMeta)
            .insert(
              AppMetaCompanion.insert(
                key: TenantCacheGuard.tenantKey,
                value: '0199c3a0-1111-7abc-8def-0123456789ab',
              ),
            );
        for (final n in [1, 2]) {
          await db
              .into(db.products)
              .insert(
                ProductsCompanion.insert(
                  id: n == 1 ? 'old' : 'old2',
                  partNo: 'OLD-$n',
                  name: 'Old',
                  nameTH: '',
                  category: 'เบรก',
                  brand: 'BENDIX',
                  price: 1,
                  cost: 1,
                  stock: 8,
                  minStock: 1,
                  updatedAt: Value(DateTime.utc(2026)),
                ),
              );
        }
        final client = ApiClient(
          baseUrl: 'https://shop.test',
          httpClient: MockClient(fake.handle),
        );
        final cubit = AuthCubit(authRepository: SignedInAs(role));
        await cubit.init();
        final refresh = AuthRefreshListenable(cubit);
        Widget zoom(BuildContext _, Widget? child) =>
            UiZoom(zoom: 1.0, child: child!);
        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              ...repositoryProviders(db, useApiRepositories: false),
              RepositoryProvider<ProductsRepository>.value(
                value: api ? repo(db, client) : ProductsRepository(db),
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
              child: router
                  ? MaterialApp.router(
                      builder: zoom,
                      routerConfig: buildAppRouter(
                        auth: cubit,
                        refresh: refresh,
                        initialLocation: AppRoutes.products,
                      ),
                    )
                  : MaterialApp(
                      builder: zoom,
                      home: const Scaffold(body: ProductsScreen()),
                    ),
            ),
          ),
        );
        await settle(tester);
        if (open) await tap(tester, find.text('เพิ่มสินค้า'));
        await body(db, fake);
        await tester.pumpWidget(const SizedBox());
        await settle(tester);
        refresh.dispose();
        await cubit.close();
        await db.close();
      });
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  group('the normal way', () {
    testWidgets('one photo, price, count, one card, บันทึก, camera again', (
      tester,
    ) async {
      await run(
        tester,
        body: (db, server) async {
          expect(form, findsNothing, reason: 'the camera, not a form');
          expect(camera.created, [fakeBackCamera]);
          expect(find.textContaining('ไม่ถ่ายใบเสร็จหรือคน'), findsOneWidget);

          live = ['90915-YZZD2'];
          await settle(tester, () => shown(seen));
          expect(on('seen-code', '90915-YZZD2'), findsOneWidget);

          await shoot(tester, codes: ['90915-YZZD2']);
          expect(
            server.questions,
            isEmpty,
            reason: 'asked on ต่อไป, not before',
          );
          await tap(tester, next);
          expect(find.text('ขายชิ้นละเท่าไร'), findsOneWidget);
          final at = tester.getCenter(padDone);
          await pad(tester, '185');
          expect(find.text('มีกี่ชิ้น'), findsOneWidget);
          expect(tester.getCenter(padDone), at, reason: 'the button stays put');

          await pad(tester, '24');

          expect(server.questions, hasLength(1));
          expect(
            server.questions.single.headers['content-type'],
            contains('image/jpeg'),
            reason: 'one photo goes raw: any server takes it',
          );
          expect(on('card-name', 'น้ำมันเกียร์ 946 มล.'), findsOneWidget);
          expect(on('card-name', 'ดูอีกที'), findsOneWidget);
          expect(on('card-car', 'ดูอีกที'), findsOneWidget);
          expect(on('card-code', '90915-YZZD2'), findsOneWidget);
          expect(on('card-cost', 'ยังไม่ใส่'), findsOneWidget);
          expect(label(tester), 'บันทึก');

          live = [];
          await tap(tester, cardMain, () => server.pictures.isNotEmpty);
          await settle(tester);
          expect(server.created(0), {
            'partNo': '90915-YZZD2',
            'name': 'Toyota ATF 946 ml',
            'nameTH': 'น้ำมันเกียร์ 946 มล.',
            'category': 'น้ำมัน',
            'brand': 'TOYOTA',
            'price': '185.00',
            'cost': '0.00',
            'stock': 24,
            'minStock': 1,
            'compat': 'Hilux Revo',
          });
          expect(shutter, findsOneWidget);
          expect(key('shot-0'), findsNothing);
          expect(seen, findsNothing);
          expect(find.text('เพิ่มแล้ว 1 ชิ้น'), findsOneWidget);
          expect(
            camera.created,
            hasLength(1),
            reason: 'one camera all the way',
          );
        },
      );
    });

    testWidgets('three photos go in ONE question; a server that takes one '
        'photo gets the first', (tester) async {
      final server = _Server()
        ..answers = [
          () => _refuse(400, 'PRODUCT_IMAGE_INVALID'),
          () => _ok(_answer),
        ];
      await run(
        tester,
        server: server,
        body: (db, _) async {
          await shoot(tester, codes: ['N-1']);
          await shoot(tester);
          await shoot(tester);
          expect(find.text('ต่อไป (3)'), findsOneWidget);
          await tap(tester, next, () => server.questions.length == 2);
          final all = jsonDecode(server.questions.first.body) as Map;
          expect(
            (all['photos'] as List).map((p) => base64Decode(p as String).last),
            [1, 2, 3],
          );
          expect(server.questions.last.bodyBytes.last, 1);
          expect(
            server.questions.last.headers['content-type'],
            contains('image/jpeg'),
          );
          await pad(tester, '10');
          await pad(tester, '1');
          expect(on('card-name', 'น้ำมันเกียร์'), findsOneWidget);
        },
      );
    });

    testWidgets('several pictures from the library at once, at most four', (
      tester,
    ) async {
      await run(
        tester,
        body: (db, server) async {
          late int asked;
          productPhotosPicker = (limit) async {
            asked = limit;
            return [
              for (var i = 0; i < 6; i++) Uint8List.fromList(fakeCameraPng),
            ];
          };
          await tap(tester, key('camera-pick'), () => shown(key('shot-3')));
          expect(asked, 4);
          expect(key('shot-4'), findsNothing);
          expect(find.text('ครบ 4 รูปแล้ว'), findsOneWidget);
          expect(tester.widget<InkResponse>(shutter).onTap, isNull);
        },
      );
    });

    testWidgets('another photo can be the main one; the server keeps that', (
      tester,
    ) async {
      await run(
        tester,
        body: (db, server) async {
          await shoot(tester, codes: ['N-1']);
          await shoot(tester);
          await tap(tester, key('shot-1'));
          await tap(tester, key('shot-main'));
          await tap(tester, next);
          await pad(tester, '10');
          await pad(tester, '1');
          await tap(tester, cardMain, () => server.pictures.isNotEmpty);
          expect(server.pictures.single.bodyBytes.last, 2);
        },
      );
    });

    testWidgets('รายละเอียดเพิ่มเติม: the form with everything filled; saved '
        'there, the camera is next', (tester) async {
      await run(
        tester,
        body: (db, server) async {
          await toCard(tester);
          await tap(tester, key('card-more'), () => shown(form));
          final texts = tester
              .widgetList<EditableText>(
                find.descendant(of: form, matching: find.byType(EditableText)),
              )
              .map((e) => e.controller.text)
              .toList();
          expect(
            texts,
            containsAll(['NEW-1', 'Toyota ATF 946 ml', 'TOYOTA', '185', '4']),
          );
          expect(camera.open, 0, reason: 'the form may scan with it');
          expect(key('product-save-next'), findsNothing);
          await tap(tester, key('product-save'), () => !shown(form));
          await settle(tester);
          expect(server.creates, hasLength(1));
          expect(server.pictures, hasLength(1));
          expect(find.text('เพิ่มแล้ว 1 ชิ้น'), findsOneWidget);
          expect(shutter, findsOneWidget);
          expect(camera.open, 1);
        },
      );
    });
  });

  group('which code belongs to the photo', () {
    testWidgets('box A read live, box B in front at the shutter: A does not '
        'count', (tester) async {
      await run(
        tester,
        body: (db, server) async {
          live = ['BOX-A'];
          await settle(tester, () => shown(seen));
          expect(seen, findsOneWidget);
          // B's code is not readable, live or in the photo.
          live = [];
          await Future<void>.delayed(const Duration(milliseconds: 380));
          await shoot(tester);
          await tap(tester, next);
          await pad(tester, '10');
          await pad(tester, '1');
          expect(find.text('หันบาร์โค้ดมาที่กล้อง'), findsOneWidget);
        },
      );
    });

    testWidgets('a code in view at the shutter counts when the photo itself '
        'shows none; the photo\'s own code wins', (tester) async {
      await run(
        tester,
        body: (db, server) async {
          live = ['LIVE-1'];
          await settle(tester, () => shown(seen));
          await shoot(tester);
          await tap(tester, next);
          expect(
            find.textContaining('LIVE-1', findRichText: true),
            findsWidgets,
          );
          await tap(tester, key('add-back'));
          await tap(tester, key('shot-0'));
          await tap(tester, key('shot-remove'));
          await shoot(tester, codes: ['PHOTO-1']);
          live = [];
          await tap(tester, next);
          expect(
            find.textContaining('PHOTO-1', findRichText: true),
            findsWidgets,
          );
          expect(
            find.textContaining('LIVE-1', findRichText: true),
            findsNothing,
          );
        },
      );
    });

    testWidgets('several codes on the photos: asks which; a web address is '
        'none', (tester) async {
      await run(
        tester,
        body: (db, server) async {
          await shoot(tester, codes: ['8851234567890', 'https://x.test/1']);
          await shoot(tester, codes: ['04465-0K240']);
          await tap(tester, next);
          await pad(tester, '10');
          await pad(tester, '1');
          expect(find.text('เจอหลายรหัส เลือกอันที่ถูก'), findsOneWidget);
          expect(find.textContaining('x.test'), findsNothing);
          await tap(tester, find.text('04465-0K240'));
          await tap(tester, cardMain, () => server.creates.isNotEmpty);
          expect(server.created(0)['partNo'], '04465-0K240');
        },
      );
    });

    testWidgets('none in the photos: turn it to the camera and it goes on by '
        'itself', (tester) async {
      await run(
        tester,
        body: (db, server) async {
          await shoot(tester);
          await tap(tester, next);
          await pad(tester, '10');
          await pad(tester, '1');
          expect(find.text('หันบาร์โค้ดมาที่กล้อง'), findsOneWidget);
          live = ['TURNED-1'];
          await settle(tester, () => shown(cardMain));
          expect(on('card-code', 'TURNED-1'), findsOneWidget);
          expect(server.questions, hasLength(1));
        },
      );
    });

    testWidgets('no barcode on the box: typed, with the photo in view', (
      tester,
    ) async {
      await run(
        tester,
        body: (db, server) async {
          await shoot(tester);
          await tap(tester, next);
          await pad(tester, '10');
          await pad(tester, '1');
          await tap(tester, key('code-type'));
          expect(find.byType(InteractiveViewer), findsOneWidget);
          await typeStep(tester, 'TYPED-1');
          expect(on('card-code', 'TYPED-1'), findsOneWidget);
        },
      );
    });

    testWidgets('a searched code that is not in the list stays the code', (
      tester,
    ) async {
      await run(
        tester,
        open: false,
        body: (db, server) async {
          await tester.enterText(find.byType(TextField).first, 'SEARCH-9');
          await settle(tester);
          await tap(tester, key('products-add-from-search'));
          await shoot(tester, codes: ['EAN-ON-BOX']);
          await tap(tester, next);
          await pad(tester, '10');
          await pad(tester, '1');
          expect(on('card-code', 'SEARCH-9'), findsOneWidget);
        },
      );
    });
  });

  group('waiting for the AI and its bad days', () {
    testWidgets('slow: price and count go on, the name can be typed and the '
        'late answer does not replace it', (tester) async {
      aiSlowAfter = const Duration(milliseconds: 200);
      final gate = Completer<http.Response>();
      final server = _Server()..answers = [() => gate.future];
      await run(
        tester,
        server: server,
        body: (db, _) async {
          await toCard(tester);
          await settle(tester);
          expect(find.textContaining('ช้ากว่าปกติ'), findsOneWidget);
          expect(label(tester), 'พิมพ์ชื่อ');
          await tap(tester, cardMain);
          await typeStep(tester, 'พิมพ์เอง');
          gate.complete(_ok(_answer));
          await settle(tester, () => shown(on('card-brand', 'TOYOTA')));
          expect(on('card-name', 'พิมพ์เอง'), findsOneWidget);
          expect(on('card-brand', 'TOYOTA'), findsOneWidget);
        },
      );
    });

    for (final (name, status, code) in [
      ('busy', 503, 'AI_BUSY'),
      ('down', 503, 'AI_UNAVAILABLE'),
      ('timed out', 504, 'AI_TIMEOUT'),
      ('too many', 429, 'RATE_LIMITED'),
    ]) {
      testWidgets('$name: says so, the name can be typed, ลองอีกครั้ง sends '
          'the same photos', (tester) async {
        final server = _Server()
          ..answers = [() => _refuse(status, code), () => _ok(_answer)];
        await run(
          tester,
          server: server,
          body: (db, _) async {
            await toCard(tester);
            expect(note, findsOneWidget);
            expect(label(tester), 'พิมพ์ชื่อ');
            await tap(
              tester,
              key('card-ai-retry'),
              () => !shown(key('card-ai-retry')),
            );
            await settle(tester);
            expect(server.questions, hasLength(2));
            expect(
              server.questions[1].bodyBytes,
              server.questions[0].bodyBytes,
            );
            expect(on('card-brand', 'TOYOTA'), findsOneWidget);
            expect(label(tester), 'บันทึก');
          },
        );
      });
    }

    for (final (name, reply) in [
      ('off', () => _ok({'productSuggestions': false})),
      ('an older server', () => _refuse(404, 'NOT_FOUND')),
      ('unreachable', () => throw http.ClientException('gone')),
    ]) {
      testWidgets('AI $name: the same way, with the name asked', (
        tester,
      ) async {
        await run(
          tester,
          server: _Server()..status = reply,
          body: (db, server) async {
            expect(find.textContaining('AI'), findsNothing);
            await shoot(tester, codes: ['N-1']);
            await tap(tester, next);
            expect(find.text('ชื่อสินค้า'), findsOneWidget);
            await typeStep(tester, 'กรองน้ำมัน');
            await pad(tester, '10');
            await pad(tester, '1');
            expect(server.questions, isEmpty);
            expect(label(tester), 'เลือกประเภท');
            await tap(tester, cardMain);
            await tap(tester, find.text('เบรก'));
            await tap(tester, cardMain, () => server.pictures.isNotEmpty);
            expect(server.created(0)['name'], 'กรองน้ำมัน');
            expect(server.pictures, hasLength(1), reason: 'still its picture');
          },
        );
      });
    }

    testWidgets('unreadable: another side first, typing beside it; the next '
        'answer comes from all photos', (tester) async {
      final server = _Server()
        ..answers = [() => _ok(_blank), () => _ok(_answer)];
      await run(
        tester,
        server: server,
        body: (db, _) async {
          await toCard(tester);
          expect(find.text('อ่านรูปไม่ออก'), findsOneWidget);
          expect(label(tester), 'ถ่ายเพิ่ม');
          expect(key('card-type-name'), findsOneWidget);
          await tap(tester, cardMain);
          await shoot(tester);
          await tap(tester, next, () => server.questions.length == 2);
          await settle(tester);
          expect(jsonDecode(server.questions[1].body)['photos'], hasLength(2));
          expect(
            on('card-price', '185'),
            findsOneWidget,
            reason: 'nothing typed is lost',
          );
          expect(label(tester), 'บันทึก');
        },
      );
    });

    testWidgets('ถ่ายเพิ่ม: only the AI\'s own values are replaced', (
      tester,
    ) async {
      final server = _Server()
        ..answers = [
          () => _ok(_answer),
          () => _ok({..._answer, 'nameTH': 'ใหม่', 'brand': 'DENSO'}),
        ];
      await run(
        tester,
        server: server,
        body: (db, _) async {
          await toCard(tester);
          await tap(tester, key('card-brand'));
          await typeStep(tester, 'AISIN');
          await tap(tester, key('card-more-photos'));
          await shoot(tester);
          await tap(tester, next, () => server.questions.length == 2);
          await settle(tester);
          expect(on('card-name', 'ใหม่'), findsOneWidget);
          expect(on('card-brand', 'AISIN'), findsOneWidget);
        },
      );
    });

    testWidgets('a photo removed takes its code and the AI\'s words with it', (
      tester,
    ) async {
      final server = _Server()
        ..answers = [() => _ok(_answer), () => _refuse(503, 'AI_UNAVAILABLE')];
      await run(
        tester,
        server: server,
        body: (db, _) async {
          await shoot(tester, codes: ['BOX-A']);
          await tap(tester, next);
          await tap(tester, key('add-back'));
          await tap(tester, key('shot-0'));
          await tap(tester, key('shot-remove'));
          await shoot(tester, codes: ['BOX-B']);
          await tap(tester, next, () => server.questions.length == 2);
          await pad(tester, '10');
          await pad(tester, '1');
          expect(on('card-code', 'BOX-B'), findsOneWidget);
          expect(on('card-name', 'น้ำมัน'), findsNothing);
          expect(on('card-brand', 'TOYOTA'), findsNothing);
        },
      );
    });

    testWidgets('saved before the answer: it lands in neither product', (
      tester,
    ) async {
      final gate = Completer<http.Response>();
      final server = _Server()
        ..answers = [() => gate.future, () => _ok(_blank)];
      await run(
        tester,
        server: server,
        body: (db, _) async {
          await toCard(tester, code: 'BOX-A');
          await tap(tester, cardMain);
          await typeStep(tester, 'ชิ้นแรก');
          await tap(tester, cardMain);
          await tap(tester, find.text('เบรก'));
          await tap(tester, cardMain, () => server.creates.isNotEmpty);
          expect(server.created(0)['brand'], '');
          await settle(tester);

          await shoot(tester, codes: ['BOX-B']);
          gate.complete(_ok(_answer));
          await tap(tester, next, () => server.questions.length == 2);
          await pad(tester, '10');
          await pad(tester, '1');
          expect(on('card-code', 'BOX-B'), findsOneWidget);
          expect(on('card-name', 'น้ำมัน'), findsNothing);
          expect(find.text('TOYOTA'), findsNothing);
          expect(
            jsonDecode(utf8.decode(server.creates.single.bodyBytes))['partNo'],
            'BOX-A',
          );
        },
      );
    });

    testWidgets('one photo is decoded at a time; one that hangs is dropped '
        'and says so', (tester) async {
      await run(
        tester,
        body: (db, server) async {
          photoShrinkTimeout = const Duration(milliseconds: 150);
          final hang = Completer<Uint8List>();
          var running = 0;
          var most = 0;
          productPhotoShrinker = (_) async {
            most = most < ++running ? running : most;
            final jpeg = await hang.future;
            running--;
            return jpeg;
          };
          await shoot(tester);
          await shoot(tester);
          await settle(tester, () => !shown(key('shot-0')));
          expect(key('shot-0'), findsNothing);
          expect(
            tester.widget<Text>(key('camera-note')).data,
            productPhotoTimeoutMessage,
          );
          expect(most, 1);
          hang.complete(Uint8List.fromList(fakeCameraPng));
        },
      );
    });
  });

  group('the product exists', () {
    testWidgets('stock went in, only the reload failed: that is no error to '
        'retry', (tester) async {
      await run(
        tester,
        repo: _Repo.new,
        body: (db, server) async {
          await shoot(tester, codes: ['OLD-1']);
          await tap(tester, next);
          await tap(tester, key('exists-add-stock'));
          _Repo.failGetAll = true;
          addTearDown(() => _Repo.failGetAll = false);
          await pad(tester, '5');
          expect(key('pad-error'), findsNothing);
          expect(shutter, findsOneWidget);
          expect(server.adjusts, hasLength(1));
        },
      );
    });

    testWidgets('a try without an answer locks the number of that product '
        'only', (tester) async {
      final server = _Server()
        ..onAdjust = () => throw http.ClientException('lost');
      await run(
        tester,
        server: server,
        body: (db, _) async {
          await shoot(tester, codes: ['OLD-1']);
          await tap(tester, next);
          await tap(tester, key('exists-add-stock'));
          await pad(tester, '5');
          await tap(tester, key('add-back'));
          await tap(tester, key('exists-other'));
          await typeStep(tester, 'OLD-2');
          await tap(tester, key('exists-add-stock'));
          await tester.tap(key('pad-7'));
          await tester.pump();
          expect(tester.widget<Text>(key('pad-amount')).data, '7');
        },
      );
    });

    testWidgets('offers its stock; two taps and a retry after a lost answer '
        'are one adjustment', (tester) async {
      final server = _Server()
        ..onAdjust = () => throw http.ClientException('lost');
      await run(
        tester,
        server: server,
        body: (db, _) async {
          await shoot(tester, codes: ['old-1']);
          await tap(tester, next);
          expect(key('product-exists'), findsOneWidget);
          await tap(tester, key('exists-add-stock'));
          await tester.tap(key('pad-5'));
          await tester.pump();
          await tester.tap(padDone);
          await tester.tap(padDone);
          await settle(tester, () => shown(key('pad-error')));
          expect(
            server.adjusts,
            hasLength(1),
            reason: 'the second tap is nothing',
          );

          // It may have been added: another number cannot go out now.
          await tester.tap(key('pad-9'));
          await tester.pump();
          expect(tester.widget<Text>(key('pad-amount')).data, '5');
          server.onAdjust = null;
          // He comes back to the page a while later.
          final later = DateTime.now().add(const Duration(minutes: 11));
          PendingWrites.now = () => later;
          await tap(tester, padDone);
          expect(server.adjusts, hasLength(2));
          expect(
            server.adjusts[1].headers['Idempotency-Key'],
            server.adjusts[0].headers['Idempotency-Key'],
          );
          expect(server.adjusts[1].body, server.adjusts[0].body);
          expect(jsonDecode(server.adjusts[1].body), containsPair('delta', 5));
          expect(shutter, findsOneWidget);
          expect(server.creates, isEmpty);
        },
      );
    });

    testWidgets(
      'ไม่ใช่ตัวนี้ asks for the right code; แก้ไขสินค้านี้ opens it',
      (tester) async {
        await run(
          tester,
          body: (db, server) async {
            await shoot(tester, codes: ['OLD-1']);
            await tap(tester, next);
            await tap(tester, key('exists-edit'), () => shown(form));
            expect(find.text('แก้ไขสินค้า'), findsOneWidget);
            await tap(tester, find.text('ยกเลิก'));
            expect(shutter, findsOneWidget);

            await shoot(tester, codes: ['OLD-1']);
            await tap(tester, next);
            await tap(tester, key('exists-other'));
            await typeStep(tester, 'OLD-1B');
            expect(find.text('ขายชิ้นละเท่าไร'), findsOneWidget);
          },
        );
      },
    );

    testWidgets('บันทึก whose answer was lost: the retry finds it and shows '
        'the product, never a second one', (tester) async {
      var tries = 0;
      final server = _Server()
        ..onCreate = () => ++tries == 1
            ? throw http.ClientException('lost')
            : _refuse(409, 'DUPLICATE_PART_NO');
      await run(
        tester,
        server: server,
        body: (db, _) async {
          await toCard(tester);
          await tap(tester, cardMain, () => shown(key('card-error')));
          expect(on('card-price', '185'), findsOneWidget);
          await tap(tester, cardMain, () => tries == 2);
          await settle(tester);
          expect(
            find.text(ApiProductsRepository.addMayHaveSavedMessage),
            findsOneWidget,
          );
        },
      );
    });
  });

  group('saving', () {
    testWidgets('the code was taken meanwhile: shows that product and why', (
      tester,
    ) async {
      _Repo.addFindsDuplicate = true;
      addTearDown(() => _Repo.addFindsDuplicate = false);
      await run(
        tester,
        repo: _Repo.new,
        body: (db, server) async {
          await toCard(tester);
          await tap(tester, cardMain, () => shown(key('product-exists')));
          expect(key('product-exists'), findsOneWidget);
          expect(find.text('รหัส "NEW-1" มีอยู่แล้วในระบบ'), findsOneWidget);
        },
      );
    });

    testWidgets('ยังไม่รู้ราคา and 0 pieces end in the zero question', (
      tester,
    ) async {
      await run(
        tester,
        body: (db, server) async {
          await shoot(tester, codes: ['N-1']);
          await tap(tester, next);
          await tap(tester, key('pad-quiet'));
          await pad(tester, '0');
          expect(on('card-price', 'ยังไม่รู้ราคา'), findsOneWidget);
          await tap(tester, cardMain);
          expect(find.textContaining('ราคาขาย ฿0'), findsOneWidget);
          expect(find.textContaining('สต็อก 0 ชิ้น'), findsOneWidget);
          await tap(tester, find.text('กลับไปแก้'));
          expect(server.creates, isEmpty);
          await tap(tester, cardMain);
          await tap(
            tester,
            find.text('บันทึกเลย'),
            () => server.creates.isNotEmpty,
          );
          expect(server.created(0)['price'], '0.00');
        },
      );
    });

    testWidgets('no connection: the card stays with everything on it', (
      tester,
    ) async {
      final server = _Server()
        ..onCreate = () => throw http.ClientException('offline');
      await run(
        tester,
        server: server,
        body: (db, _) async {
          await toCard(tester);
          await tap(tester, cardMain, () => shown(key('card-error')));
          expect(key('card-error'), findsOneWidget);
          server.onCreate = null;
          await tap(tester, cardMain, () => server.creates.length == 2);
          await settle(tester);
          expect(
            server.creates[1].headers['Idempotency-Key'],
            server.creates[0].headers['Idempotency-Key'],
          );
          expect(shutter, findsOneWidget);
        },
      );
    });

    testWidgets('บันทึก twice in a row makes one product', (tester) async {
      await run(
        tester,
        body: (db, server) async {
          await toCard(tester);
          await tester.tap(cardMain);
          await tester.tap(cardMain);
          await settle(tester);
          expect(server.creates, hasLength(1));
        },
      );
    });

    testWidgets('the picture did not go up: the product is saved, the clerk '
        'is told and can send it again', (tester) async {
      final server = _Server()..onImage = () => _refuse(503, 'IMAGE_BUSY');
      await run(
        tester,
        server: server,
        body: (db, _) async {
          await toCard(tester);
          await tap(tester, cardMain, () => shown(key('pictures-failed')));
          expect(find.text('รูป 1 ชิ้นยังไม่ขึ้น'), findsOneWidget);
          expect(await db.select(db.products).get(), hasLength(3));

          await tap(tester, key('add-back'));
          expect(find.textContaining('เพิ่มรูปทีหลังได้'), findsOneWidget);
          await tap(tester, find.text('กลับไป'));
          server.onImage = null;
          await tap(
            tester,
            key('pictures-retry'),
            () => server.pictures.length == 2,
          );
          await settle(tester);
          expect(key('pictures-failed'), findsNothing);
          expect(server.pictures[1].bodyBytes, server.pictures[0].bodyBytes);
        },
      );
    });

    testWidgets('closed while the picture was on its way: only that is lost, '
        'and the list says so', (tester) async {
      final gate = Completer<http.Response>();
      final server = _Server()..onImage = () => gate.future;
      await run(
        tester,
        server: server,
        body: (db, _) async {
          await toCard(tester);
          await tap(tester, cardMain, () => server.pictures.isNotEmpty);
          await settle(tester);
          await tap(tester, key('add-back'), closed);
          expect(closed(), isTrue);
          gate.complete(_refuse(503, 'IMAGE_BUSY'));
          await settle(tester, () => shown(find.byType(SnackBar)));
          expect(find.textContaining('ยังไม่ขึ้น'), findsOneWidget);
          expect(await db.select(db.products).get(), hasLength(3));
        },
      );
    });

    testWidgets('saved before its photo was ready, and the photo is no good: '
        'said', (tester) async {
      final hang = Completer<Uint8List>();
      productPhotoShrinker = (_) => hang.future;
      await run(
        tester,
        body: (db, server) async {
          await toCard(tester);
          await tap(tester, cardMain);
          await typeStep(tester, 'ชื่อ');
          await tap(tester, cardMain);
          await tap(tester, find.text('เบรก'));
          await tap(tester, cardMain, () => server.creates.isNotEmpty);
          await settle(tester);
          hang.completeError(StateError('bad photo'));
          await settle(tester);
          expect(find.textContaining('เพิ่มรูปทีหลังได้'), findsOneWidget);
          expect(server.pictures, isEmpty);
        },
      );
    });

    testWidgets('staff: the photo is for the AI only', (tester) async {
      await run(
        tester,
        role: 'staff',
        body: (db, server) async {
          await toCard(tester);
          await tap(tester, cardMain, () => server.creates.isNotEmpty);
          await settle(tester);
          expect(server.questions, hasLength(1));
          expect(server.pictures, isEmpty);
        },
      );
    });
  });

  group('the camera', () {
    testWidgets(
      'refused: says why, ลองอีกครั้ง, and typing is the big button',
      (tester) async {
        camera.initError = CameraException('CameraAccessDenied', '');
        await run(
          tester,
          body: (db, server) async {
            expect(find.text('ไม่ได้รับอนุญาตให้ใช้กล้อง'), findsOneWidget);
            await tap(tester, key('camera-error-type'), () => shown(form));
            expect(find.text('เพิ่มสินค้าใหม่'), findsOneWidget);
            camera.initError = null;
            await tap(tester, find.text('ยกเลิก'));
            await settle(tester);
            expect(key('camera-error'), findsNothing);
          },
        );
      },
    );

    testWidgets('leaving a half-done product asks; the camera goes off', (
      tester,
    ) async {
      await run(
        tester,
        body: (db, server) async {
          await shoot(tester);
          await tap(tester, key('add-back'));
          expect(find.text('ทิ้งสินค้านี้ไหม'), findsOneWidget);
          await tap(tester, find.text('กลับไปทำต่อ'));
          expect(camera.open, 1);
          await tap(tester, key('add-back'));
          await tap(tester, find.text('ทิ้ง'), closed);
          expect(closed(), isTrue);
          expect(camera.open, 0);
        },
      );
    });

    testWidgets('off while the app is hidden, on any step', (tester) async {
      await run(
        tester,
        body: (db, server) async {
          await shoot(tester);
          await tap(tester, next);
          for (final s in [
            AppLifecycleState.inactive,
            AppLifecycleState.hidden,
          ]) {
            tester.binding.handleAppLifecycleStateChanged(s);
          }
          await settle(tester);
          expect(camera.open, 0);
          for (final s in [
            AppLifecycleState.inactive,
            AppLifecycleState.resumed,
          ]) {
            tester.binding.handleAppLifecycleStateChanged(s);
          }
          await settle(tester);
          expect(camera.open, 1);
        },
      );
    });

    testWidgets('off when the session ends: the page goes with it', (
      tester,
    ) async {
      await run(
        tester,
        router: true,
        body: (db, server) async {
          expect(find.byType(AddByPhotoPage), findsOneWidget);
          expect(camera.open, 1);
          final auth = tester
              .element(find.byType(AddByPhotoPage))
              .read<AuthCubit>();
          await auth.logout();
          await settle(tester, closed);
          expect(closed(), isTrue);
          expect(camera.open, 0);
        },
      );
    });

    testWidgets('two quick taps open one; closed, it opens again', (
      tester,
    ) async {
      await run(
        tester,
        open: false,
        body: (db, server) async {
          await tester.tap(find.text('เพิ่มสินค้า'));
          await tester.tap(find.text('เพิ่มสินค้า'));
          await settle(tester);
          expect(camera.created, hasLength(1));
          await tap(tester, key('add-back'), closed);
          expect(camera.open, 0);
          await settle(tester);
          await tap(tester, find.text('เพิ่มสินค้า'));
          expect(shutter, findsOneWidget);
          expect(camera.open, 1);
        },
      );
    });

    testWidgets('reads no code while the other steps are open', (tester) async {
      await run(
        tester,
        body: (db, server) async {
          var reads = 0;
          frameCodeReader = () async {
            reads++;
            return const [];
          };
          await shoot(tester, codes: ['N-1']);
          await tap(tester, next);
          await settle(tester);
          final before = reads;
          await Future<void>.delayed(const Duration(milliseconds: 700));
          expect(reads, before);
        },
      );
    });
  });

  group('the form is still there', () {
    testWidgets('on a till with a keyboard: ถ่ายรูป goes on with what is '
        'typed', (tester) async {
      await run(
        tester,
        platform: TargetPlatform.windows,
        body: (db, server) async {
          expect(find.text('เพิ่มสินค้าใหม่'), findsOneWidget);
          expect(key('product-save-next'), findsOneWidget);
          final fields = find.descendant(
            of: form,
            matching: find.byType(EditableText),
          );
          await tester.enterText(fields.at(0), 'PC-1');
          await tester.enterText(fields.at(2), 'ชื่อที่พิมพ์');
          await tap(tester, key('product-form-photo'));
          expect(form, findsNothing);
          await shoot(tester, codes: ['OTHER']);
          await tap(tester, next);
          await pad(tester, '10');
          await pad(tester, '1');
          expect(on('card-code', 'PC-1'), findsOneWidget);
          expect(on('card-name', 'ชื่อที่พิมพ์'), findsOneWidget);
          expect(on('card-brand', 'TOYOTA'), findsOneWidget);
        },
      );
    });

    testWidgets('the Drift build has no photo way', (tester) async {
      await run(
        tester,
        api: false,
        body: (db, server) async {
          expect(find.text('เพิ่มสินค้าใหม่'), findsOneWidget);
          expect(key('product-form-photo'), findsNothing);
          expect(camera.created, isEmpty);
        },
      );
    });
  });

  for (final size in const [
    Size(1180, 820),
    Size(820, 1180),
    Size(390, 844),
    Size(640, 360),
  ]) {
    testWidgets('every step fits $size', (tester) async {
      await run(
        tester,
        size: size,
        body: (db, server) async {
          void fits() => expect(tester.takeException(), isNull);
          await shoot(tester);
          await shoot(tester);
          fits();
          await tap(tester, next);
          fits();
          await pad(tester, '1234567');
          await pad(tester, '12345');
          fits();
          await tap(tester, key('code-type'));
          fits();
          await typeStep(tester, 'NEW-1');
          fits();
          await tap(tester, key('card-category'));
          fits();
          await tap(tester, find.text('เบรก'));
          await tap(tester, key('card-code'));
          await typeStep(tester, 'OLD-1');
          expect(key('product-exists'), findsOneWidget);
          fits();
          await tap(tester, key('exists-add-stock'));
          fits();
        },
      );
    });
  }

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
    final call = ApiProductsRepository(db, client).suggestFromPhotos([
      Uint8List.fromList(fakeCameraPng),
    ], abort: abort.future);
    final failed = expectLater(call, throwsA(isA<PosException>()));
    await Future<void>.delayed(Duration.zero);
    abort.complete();
    await aborted.future;
    await failed;
  });
}
