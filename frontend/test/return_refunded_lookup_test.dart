// What was given back before decides how much can still be given back. Until that
// is known — not yet read, or the read failed — nothing can be chosen: an unknown
// answer must not count as "nothing returned yet".

import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/sales_repository.dart';
import 'package:srisurart_pos/data/sync/sync_facade.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/screens/returns_screen.dart';
import 'package:srisurart_pos/presentation/widgets/list_page.dart';

class _SlowLookup extends SalesRepository {
  _SlowLookup(super.db);

  final asked = <Completer<Map<String, int>>>[];

  @override
  Future<Map<String, int>> getRefundedQty(String saleId) {
    asked.add(Completer());
    return asked.last.future;
  }
}

void main() {
  setUpAll(() => initializeDateFormatting('th', null));

  late AppDatabase db;
  late _SlowLookup sales;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    sales = _SlowLookup(db);
    await db.batch((b) {
      b.insert(
        db.sales,
        SalesCompanion.insert(
          id: 's1',
          receiptNo: 'RC-1',
          subtotal: 370,
          total: 370,
          paymentMethod: 'เงินสด',
          date: DateTime(2026, 12, 29),
        ),
      );
      b.insert(
        db.saleItems,
        SaleItemsCompanion.insert(
          saleId: 's1',
          productId: 'p1',
          name: 'ไส้กรอง',
          qty: 2,
          price: 185,
        ),
      );
      b.insert(
        db.returns,
        ReturnsCompanion.insert(
          id: 'r1',
          cnNo: 'CN-1',
          saleId: 's1',
          receiptNo: 'RC-1',
          date: DateTime(2026, 12, 29),
          refundSubtotal: 185,
          refundDiscount: 0,
          refundTotal: 185,
          refundMethod: 'เงินสด',
          reason: const Value(''),
        ),
      );
      b.insert(
        db.returnItems,
        ReturnItemsCompanion.insert(
          returnId: 'r1',
          productId: 'p1',
          name: 'ไส้กรอง',
          qty: 1,
          price: 185,
          originalQty: const Value(2),
        ),
      );
    });
  });
  tearDown(() => db.close());

  Future<void> openBill(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiRepositoryProvider(
        providers: [
          ...repositoryProviders(
            db,
            useApiRepositories: false,
            syncFacade: const NullSyncFacade(),
          ),
          RepositoryProvider<SalesRepository>.value(value: sales),
        ],
        child: const MaterialApp(home: ReturnsScreen()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('RC-1'));
    await tester.pumpAndSettle();
  }

  final qty = find.descendant(
    of: find.byType(SidePane),
    matching: find.byType(TextField),
  );
  String chosen(WidgetTester tester) =>
      tester.widget<TextField>(qty.first).controller!.text;

  /// Every way to choose what comes back.
  Future<void> tryEverything(WidgetTester tester) async {
    await tester.tap(find.text('คืนหมด'), warnIfMissed: false);
    await tester.tap(find.text('+'), warnIfMissed: false);
    await tester.tap(find.text('ยกเลิกบิลทั้งบิล'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.widget<TextField>(qty.first).enabled, isFalse);
    expect(chosen(tester), '0');
    expect(find.textContaining('คืนได้อีก'), findsNothing);
  }

  testWidgets('before the lookup answers nothing can be chosen', (tester) async {
    await openBill(tester);
    await tryEverything(tester);

    sales.asked.single.complete({'p1': 1});
    await tester.pumpAndSettle();
    expect(chosen(tester), '0');
    await tester.tap(find.text('คืนหมด'));
    await tester.pumpAndSettle();
    expect(chosen(tester), '1');
    expect(find.text('คืน 1 รายการ · ฿185'), findsOneWidget);
  });

  testWidgets('a failed lookup says so, and can be tried again', (tester) async {
    await openBill(tester);
    sales.asked.single.completeError(Exception('disk'));
    await tester.pumpAndSettle();
    expect(find.textContaining('โหลดข้อมูลไม่สำเร็จ'), findsOneWidget);
    await tryEverything(tester);

    await tester.tap(find.text('ลองใหม่อีกครั้ง'));
    await tester.pumpAndSettle();
    expect(find.textContaining('โหลดข้อมูลไม่สำเร็จ'), findsNothing);
    await tryEverything(tester); // asking again, still not known
    sales.asked.last.complete({'p1': 1});
    await tester.pumpAndSettle();
    await tester.tap(find.text('คืนหมด'));
    await tester.pumpAndSettle();
    expect(chosen(tester), '1');
  });
}
