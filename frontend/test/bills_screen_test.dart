// บิลทั้งหมด: find a bill, see its lines, print its receipt again.

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'package:srisurart_pos/core/theme/app_theme.dart';
import 'package:srisurart_pos/core/utils/money.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/bills_repository.dart';
import 'package:srisurart_pos/data/repositories/sales_repository.dart';
import 'package:srisurart_pos/data/repositories/settings_repository.dart';
import 'package:srisurart_pos/data/sync/sync_facade.dart';
import 'package:srisurart_pos/domain/models/aggregates.dart';
import 'package:srisurart_pos/presentation/screens/bills_screen.dart';
import 'package:srisurart_pos/presentation/widgets/list_page.dart';
import 'package:srisurart_pos/presentation/widgets/receipt_view.dart';

import 'support/fake_sync_facade.dart';

const _landscape = Size(1210, 834);
const _portrait = Size(834, 1210);

SaleRow _sale(
  String id, {
  required DateTime date,
  double subtotal = 1000,
  double discount = 0,
  String method = 'เงินสด',
  String? customer,
  String? mechanic,
  bool voided = false,
  int points = 0,
  String? account,
}) => SaleRow(
  id: id,
  receiptNo: 'RC01-$id',
  subtotal: subtotal,
  discount: discount,
  total: subtotal - discount,
  paymentMethod: method,
  customerId: customer == null ? null : 'c1',
  customerName: customer,
  mechanicId: mechanic == null ? null : 'm1',
  mechanicName: mechanic,
  mechanicDelta: mechanic == null ? null : -200,
  pointsGranted: points,
  date: date,
  voided: voided,
  soldOffline: false,
  paymentAccountId: account,
);

SaleItemRow _item(String saleId, {double price = 1000, String? name}) =>
    SaleItemRow(
      rowId: 0,
      saleId: saleId,
      productId: 'p1',
      partNo: 'BP-1',
      name: name ?? 'Brake pad $saleId',
      nameTH: 'ผ้าเบรก',
      qty: 1,
      price: price,
    );

/// Answers with [bills] in the asked days and remembers what was asked.
class _FakeBills implements BillsRepository {
  _FakeBills(this.bills);
  List<BillEntry> bills;
  bool localOnly = false;
  final asked = <({DateTime from, DateTime to, bool askServer})>[];

  @override
  AppDatabase get db => throw UnimplementedError();

  @override
  Future<BillList> getBills({
    required DateTime from,
    required DateTime to,
    bool askServer = true,
  }) async {
    asked.add((from: from, to: to, askServer: askServer));
    return BillList([
      for (final b in bills)
        if (!b.bill.sale.date.isBefore(from) && b.bill.sale.date.isBefore(to))
          b,
    ], localOnly: localOnly || !askServer);
  }
}

const _settings = SettingsRowData(
  id: 1,
  shopName: 'ร้านศรีสุรัตน์',
  shopNameEN: 'Srisurart Autopart',
  taxRate: 0.07,
  quoteValidDays: 7,
  cashierName: 'คนขายวันนี้',
);

class _FakeSettings implements SettingsRepository {
  @override
  Future<SettingsRowData> getSettings() async => _settings;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

List<String> _receiptTexts(WidgetTester t) => [
  for (final w in t.widgetList<Text>(
    find.descendant(of: find.byType(ReceiptView), matching: find.byType(Text)),
  ))
    w.data!,
];

void main() {
  setUpAll(() async {
    await initializeDateFormatting('th');
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  final now = DateTime.now();
  DateTime at(int daysAgo, int hour) =>
      DateTime(now.year, now.month, now.day - daysAgo, hour);

  Future<void> pump(
    WidgetTester t,
    BillsRepository repo, {
    Size size = _landscape,
    SyncFacade? sync,
    ThemeData? theme,
  }) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MultiRepositoryProvider(
        providers: [
          RepositoryProvider<BillsRepository>.value(value: repo),
          RepositoryProvider<SettingsRepository>.value(value: _FakeSettings()),
          if (sync != null) RepositoryProvider<SyncFacade>.value(value: sync),
        ],
        child: MaterialApp(theme: theme, home: const BillsScreen()),
      ),
    );
    await t.pumpAndSettle();
  }

  BillEntry entry(SaleRow s, {Map<String, int> returned = const {}}) =>
      BillEntry(SaleWithItems(s, [_item(s.id)]), returned: returned);

  Finder card(String id) => find.byKey(Key('bill-$id'));

  testWidgets('turning the iPad keeps the search text and its filter', (
    t,
  ) async {
    await pump(
      t,
      _FakeBills([
        entry(_sale('a', date: at(0, 9), mechanic: 'บอย')),
        entry(_sale('b', date: at(0, 8))),
      ]),
    );
    await t.enterText(find.byType(TextField), 'บอย');
    await t.pumpAndSettle();
    expect(card('b'), findsNothing);
    t.view.physicalSize = _portrait;
    await t.pumpAndSettle();
    expect(card('b'), findsNothing);
    expect(
      t.widget<TextField>(find.byType(TextField)).controller!.text,
      'บอย',
    );
  });

  testWidgets('opens on today; the other days are one tap away', (t) async {
    final repo = _FakeBills([
      entry(_sale('now', date: at(0, 0))),
      entry(_sale('yday', date: at(1, 23))),
      entry(_sale('d6', date: at(6, 0))),
      entry(_sale('d7', date: at(7, 23))),
      entry(_sale('d29', date: at(29, 0))),
      entry(_sale('d30', date: at(30, 23))),
    ]);
    await pump(t, repo, size: const Size(1210, 2000));
    List<String> shown() => [
      for (final id in ['now', 'yday', 'd6', 'd7', 'd29', 'd30'])
        if (card(id).evaluate().isNotEmpty) id,
    ];
    expect(shown(), ['now']);
    await t.tap(find.byKey(const Key('bills-yesterday')));
    await t.pumpAndSettle();
    expect(shown(), ['yday']);
    await t.tap(find.byKey(const Key('bills-week')));
    await t.pumpAndSettle();
    expect(shown(), ['now', 'yday', 'd6']);
    await t.tap(find.byKey(const Key('bills-month')));
    await t.pumpAndSettle();
    expect(shown(), ['now', 'yday', 'd6', 'd7', 'd29']);
  });

  testWidgets('search: receipt number, customer, mechanic; a miss offers 30 '
      'days', (t) async {
    final repo = _FakeBills([
      entry(_sale('AAA', date: at(0, 3))),
      entry(_sale('BBB', date: at(0, 2), customer: 'สมชาย ใจดี')),
      entry(_sale('CCC', date: at(0, 1), mechanic: 'เอก อู่กลาง')),
      entry(_sale('OLD', date: at(20, 1), mechanic: 'ช่างบอย')),
    ]);
    await pump(t, repo);
    Future<void> search(String q) async {
      await t.enterText(find.byType(TextField), q);
      await t.pumpAndSettle();
    }

    for (final (q, id) in [
      ('01-aaa', 'AAA'),
      ('สมชาย', 'BBB'),
      ('อู่กลาง', 'CCC'),
    ]) {
      await search(q);
      expect(card(id), findsOneWidget, reason: q);
      expect(find.textContaining('พบ 1 จาก 3 บิล'), findsOneWidget);
    }
    await search('ช่างบอย');
    expect(find.text('ไม่พบบิล'), findsOneWidget);
    await t.tap(find.text('ค้นใน 30 วันล่าสุด'));
    await t.pumpAndSettle();
    expect(card('OLD'), findsOneWidget);
  });

  testWidgets('a voided and a part-returned bill are marked', (t) async {
    await pump(
      t,
      _FakeBills([
        entry(_sale('V', date: at(0, 2), voided: true)),
        entry(_sale('P', date: at(0, 1)), returned: {'p1': 1}),
        entry(_sale('N', date: at(0, 0))),
      ]),
    );
    Finder inCard(String id, String text) =>
        find.descendant(of: card(id), matching: find.text(text));
    expect(inCard('V', 'ยกเลิกแล้ว'), findsOneWidget);
    expect(inCard('P', 'คืนบางส่วน 1/1'), findsOneWidget);
    expect(find.text('ยกเลิกแล้ว'), findsOneWidget);
    expect(find.textContaining('คืนบางส่วน'), findsOneWidget);
  });

  testWidgets('server away: says so, and asks again when it is back', (
    t,
  ) async {
    final sync = FakeSyncFacade();
    final repo = _FakeBills([entry(_sale('A', date: at(0, 1)))]);
    await pump(t, repo, sync: sync);
    expect(find.byKey(const Key('bills-local-only')), findsNothing);

    sync.emitStatus(SyncStatus.degraded);
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('bills-today')));
    await t.pumpAndSettle();
    expect(repo.asked.last.askServer, isFalse);
    expect(find.byKey(const Key('bills-local-only')), findsOneWidget);

    sync.emitStatus(SyncStatus.online);
    await t.pumpAndSettle();
    expect(repo.asked.last.askServer, isTrue);
    expect(find.byKey(const Key('bills-local-only')), findsNothing);
  });

  for (final (name, size) in [
    ('landscape', _landscape),
    ('portrait', _portrait),
  ]) {
    testWidgets('$name: a long name and a large amount fit; big enough to '
        'touch', (t) async {
      final s = _sale(
        'LONG',
        date: at(0, 1),
        subtotal: 12345678.25,
        customer: 'บริษัท ${'รวมช่างและอะไหล่ยนต์ ' * 6}จำกัด',
        mechanic: 'ช่าง${'ประเสริฐศักดิ์' * 6}',
      );
      await pump(
        t,
        size: size,
        // What a Mac gets by default, and Safari on an iPad says it is one.
        theme: AppTheme.light.copyWith(
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        _FakeBills([
          BillEntry(
            SaleWithItems(s, [
              _item('LONG', name: 'Brake pad ' * 12, price: 12345678.25),
            ]),
          ),
        ]),
      );
      expect(find.text('฿12,345,678.25'), findsOneWidget);
      for (final p in ['today', 'yesterday', 'week', 'month', 'day']) {
        expect(
          t.getSize(find.byKey(Key('bills-$p'))).height,
          greaterThanOrEqualTo(44),
          reason: p,
        );
      }
      await t.tap(card('LONG'));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('bill-reprint')), findsOneWidget);
      for (final key in ['bill-reprint', 'bill-close']) {
        expect(
          t.getSize(find.byKey(Key(key))).height,
          greaterThanOrEqualTo(48),
          reason: key,
        );
      }
      expect(t.takeException(), isNull);

      await t.tap(find.byKey(const Key('bill-close')));
      await t.pumpAndSettle();
      expect(card('LONG'), findsOneWidget);
    });
  }

  group('a copy has the figures of the original', () {
    // The receipt as checkout_screen.dart builds it right after the sale.
    ReceiptData original(SaleRow s, List<SaleItemRow> items, double cash) =>
        ReceiptData(
          sale: s,
          items: [
            for (final i in items)
              ReceiptLine(
                name: i.name,
                nameTH: i.nameTH,
                partNo: i.partNo,
                qty: i.qty,
                price: i.price,
              ),
          ],
          settings: _settings,
          customerName: s.customerName,
          customerPoints: s.customerName == null ? null : 777,
          cashReceived: s.paymentMethod == 'เงินสด'
              ? cash
              : (s.paymentMethod == 'เครดิตช่าง' ? 0 : s.total),
          change: s.paymentMethod == 'เงินสด' ? cash - s.total : 0,
        );

    Future<List<String>> texts(WidgetTester t, ReceiptData d) async {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(body: SingleChildScrollView(child: ReceiptView(data: d))),
        ),
      );
      // The paper; the buttons over it differ.
      return _receiptTexts(
        t,
      ).where((s) => s != 'พิมพ์ใบเสร็จ' && s != 'ปิด').toList();
    }

    for (final (name, method, account) in [
      ('cash', 'เงินสด', null),
      ('transfer into an account', 'โอน/QR', 'acc1'),
      ('mechanic credit', 'เครดิตช่าง', null),
    ]) {
      testWidgets('$name, with a discount, a customer and a mechanic price', (
        t,
      ) async {
        t.view.physicalSize = const Size(900, 2400);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final s = _sale(
          'X',
          date: DateTime(2026, 12, 20, 14, 5),
          subtotal: 1070.75,
          discount: 70.5,
          method: method,
          customer: 'สมชาย',
          mechanic: 'ช่างเอก',
          points: 100,
          account: account,
        );
        final items = [_item('X', price: 800.25), _item('X', price: 270.5)];
        final first = await texts(t, original(s, items, 1500));
        final copy = await texts(
          t,
          ReceiptData.copy(SaleWithItems(s, items), settings: _settings),
        );

        expect(copy, contains('*** สำเนา ***'));
        // Not stored with the bill: today's value would be a made-up one.
        const notStored = ['แคชเชียร์', 'คนขายวันนี้', 'รวม 777 แต้ม'];
        final cashOnly = method == 'เงินสด'
            ? [baht(1500), 'เงินทอน', baht(1500 - s.total)]
            : const <String>[];
        expect(
          copy.where((x) => x != '*** สำเนา ***' && x.isNotEmpty),
          first.where((x) => !notStored.contains(x) && !cashOnly.contains(x)),
        );
      });
    }

    testWidgets('a voided or returned bill says so on the paper', (t) async {
      t.view.physicalSize = const Size(900, 2400);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final day = DateTime(2026, 12, 20);
      SaleWithItems bill(bool voided) =>
          SaleWithItems(_sale('X', date: day, voided: voided), [_item('X')]);
      expect(
        await texts(
          t,
          ReceiptData.copy(bill(true), settings: _settings, hasReturns: true),
        ),
        contains('*** บิลนี้ยกเลิกแล้ว ***'),
      );
      expect(
        await texts(
          t,
          ReceiptData.copy(bill(false), settings: _settings, hasReturns: true),
        ),
        contains('*** มีการคืนสินค้าแล้ว ***'),
      );
    });
  });

  testWidgets('sold, then the price changed: the reprint keeps the sold '
      'price, without the "sale done" banner', (t) async {
    late AppDatabase db;
    await t.runAsync(() async {
      db = AppDatabase(NativeDatabase.memory());
      final p = (await db.select(db.products).get()).firstWhere(
        (p) => p.stock > 2,
      );
      await SalesRepository(db).saveSale(
        SaleInput(
          subtotal: 246.9,
          discount: 6.9,
          total: 240,
          paymentMethod: 'เงินสด',
          items: [
            SaleLineInput(
              productId: p.id,
              name: p.name,
              partNo: p.partNo,
              qty: 2,
              price: 123.45, // an override, not the shelf price
            ),
          ],
        ),
      );
      await (db.update(db.products)..where((x) => x.id.equals(p.id))).write(
        const ProductsCompanion(price: Value(999), name: Value('Renamed')),
      );
    });
    t.view.physicalSize = _landscape;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    Future<void> settle() => t.runAsync(() async {
      for (var i = 0; i < 10; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await t.pump(const Duration(milliseconds: 50));
      }
    });
    await t.pumpWidget(
      MultiRepositoryProvider(
        providers: [
          RepositoryProvider<BillsRepository>.value(value: BillsRepository(db)),
          RepositoryProvider<SettingsRepository>.value(
            value: SettingsRepository(db),
          ),
        ],
        child: const MaterialApp(home: BillsScreen()),
      ),
    );
    await settle();
    await t.tap(find.byWidgetPredicate(
      (w) => '${w.key}'.contains('bill-') && w is NameCell,
    ));
    await settle();
    await t.tap(find.byKey(const Key('bill-reprint')));
    await settle();

    expect(find.byKey(const Key('receipt-sale-done')), findsNothing);
    final texts = _receiptTexts(t);
    expect(texts, containsAll(['2 x ฿123.45', '฿246.9', '-฿6.9', '฿240']));
    expect(texts, isNot(contains('Renamed')));
    // With ฿: the random part of a receipt number can hold 999 too.
    expect(texts.join(), isNot(contains('฿999')));
    expect(texts, contains('ชำระ (เงินสด)'));
    expect(texts, isNot(contains('เงินทอน')));

    await t.pumpWidget(const SizedBox());
    await t.runAsync(() => db.close());
  });
}
