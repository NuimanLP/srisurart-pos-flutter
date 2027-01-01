// The products page on the API build shows what is on the device while the server
// is still being asked, and is for looking only until it has answered.

import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:srisurart_pos/core/network/api_client.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/api_products_repository.dart';
import 'package:srisurart_pos/data/repositories/products_repository.dart';
import 'package:srisurart_pos/presentation/blocs/cart_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/pending_quote_cubit.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/screens/products_screen.dart';
import 'package:srisurart_pos/presentation/widgets/loading_view.dart';
import 'package:srisurart_pos/presentation/widgets/stock_block.dart';

import 'support/fake_sync_facade.dart';
import 'support/stock_tasks.dart';

/// Each [getCategories] after the first gives what the test hands it.
class _Categories extends ProductsRepository {
  _Categories(super.db);
  final answers = <Completer<List<String>>>[];
  bool opened = false;

  @override
  Future<List<String>> getCategories() {
    if (!opened) {
      opened = true;
      return super.getCategories();
    }
    answers.add(Completer());
    return answers.last.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  late AppDatabase db;

  /// The server answers nothing before this.
  late Completer<void> answer;

  /// Not pumpAndSettle: a spinner may be the right thing to see.
  Future<void> wait(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  http.Response json(Object data) => http.Response(
    jsonEncode({'status': 'success', 'data': data, 'meta': {}}),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );

  /// The server has one product with 3 in stock; here it has 9, if it is here.
  Future<void> open(
    WidgetTester tester,
    Future<void> Function() body, {
    bool local = true,
    ProductsRepository Function(AppDatabase db)? repository,
  }) => tester.runAsync(() async {
    tester.view.physicalSize = const Size(1180, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    db = AppDatabase(NativeDatabase.memory());
    answer = Completer();
    await db.delete(db.products).go();
    if (local) {
      await db
          .into(db.products)
          .insert(
            ProductsCompanion.insert(
              id: 'p1',
              partNo: 'NK-1',
              name: 'Oil Filter',
              nameTH: 'ไส้กรอง',
              category: 'เบรก',
              brand: '',
              price: 185,
              cost: 100,
              stock: 9,
              minStock: 1,
            ),
          );
    }
    final api = ApiClient(
      httpClient: MockClient((req) async {
        await answer.future;
        if (req.url.path.endsWith('/categories')) {
          return json([
            {'name': 'เบรก'},
          ]);
        }
        return json([
          {
            'id': 'p1',
            'partNo': 'NK-1',
            'name': 'Oil Filter',
            'nameTH': 'ไส้กรอง',
            'category': 'เบรก',
            'price': '185.00',
            'cost': '100.00',
            'stock': 3,
            'minStock': 1,
            'updatedAt': '2026-09-20T10:00:00.000Z',
          },
        ]);
      }),
    );
    await tester.pumpWidget(
      MultiRepositoryProvider(
        providers: [
          ...repositoryProviders(
            db,
            useApi: false,
            useApiRepositories: false,
            syncFacade: FakeSyncFacade(),
          ),
          RepositoryProvider<ProductsRepository>(
            create: (_) =>
                repository?.call(db) ?? ApiProductsRepository(db, api),
          ),
        ],
        child: MultiBlocProvider(
          providers: [
            BlocProvider(create: (_) => PendingQuoteCubit()),
            BlocProvider(create: (_) => CartCubit()),
          ],
          child: const MaterialApp(home: ProductsScreen()),
        ),
      ),
    );
    await wait(tester);
    await body();
    await tester.pumpWidget(const SizedBox());
    await wait(tester);
    await db.close();
  });

  final part = find.text('NK-1');
  final search = find.byType(TextField).first;
  int stock(WidgetTester tester) =>
      tester.widget<StockBlock>(find.byType(StockBlock)).product.stock;
  VoidCallback? adjust(WidgetTester tester) => tester
      .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'ปรับสต็อก'))
      .onPressed;

  testWidgets('what is here is shown at once, and nothing is changed from it', (
    tester,
  ) async {
    await open(tester, () async {
      expect(part, findsOneWidget);
      expect(stock(tester), 9);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);

      expect(adjust(tester), isNull);
      await tester.tap(part);
      await wait(tester);
      expect(find.byType(Dialog), findsNothing);
      expect(find.textContaining('รอสักครู่แล้วลองอีกครั้ง'), findsOneWidget);

      answer.complete();
      await wait(tester);
      expect(stock(tester), 3);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(adjust(tester), isNotNull);
      await tester.tap(part);
      await wait(tester);
      expect(find.byType(Dialog), findsOneWidget);
    });
  });

  testWidgets('a code that is not here is not "not found" before the answer', (
    tester,
  ) async {
    await open(tester, () async {
      await tester.enterText(search, 'ZZ-404');
      await wait(tester);
      expect(find.byType(LoadingView), findsOneWidget);
      expect(find.text('ไม่พบสินค้า'), findsNothing);
      answer.complete();
      await wait(tester);
      expect(find.byType(LoadingView), findsNothing);
      expect(find.text('ไม่พบสินค้า'), findsOneWidget);
    });
  });

  testWidgets('an empty device is loading, not empty', (tester) async {
    await open(tester, local: false, () async {
      expect(find.byType(LoadingView), findsOneWidget);
      expect(find.text('ไม่พบสินค้า'), findsNothing);
      answer.complete();
      await wait(tester);
      expect(part, findsOneWidget);
    });
  });

  testWidgets('an older answer does not take the place of a newer one', (
    tester,
  ) async {
    late _Categories repo;
    await open(tester, repository: (db) => repo = _Categories(db), () async {
      await tapStockTask(tester, find.text('จัดการประเภท'));
      await wait(tester);
      for (final name in ['แรก', 'สอง']) {
        await tester.enterText(
          find.widgetWithText(TextField, 'ประเภทใหม่…'),
          name,
        );
        await tester.tap(find.text('+ เพิ่ม'));
        await wait(tester);
      }
      repo.answers[1].complete(['แรก', 'สอง']);
      await wait(tester);
      expect(find.widgetWithText(Chip, 'สอง'), findsOneWidget);
      repo.answers[0].complete(['แรก']);
      await wait(tester);
      expect(find.widgetWithText(Chip, 'สอง'), findsOneWidget);
    });
  });
}
