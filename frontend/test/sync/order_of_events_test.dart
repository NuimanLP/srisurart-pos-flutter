// What the counter does and what the network does, in any order. Every request
// is held: it reaches the server at one step (or never), and its answer reaches
// the till at a later one (or never, or as a 504). In between somebody sells,
// refunds, counts the shelf, refreshes the page. When everything has calmed down
// the till and the server must tell the same story, and every bill must be there
// once.
//
//   flutter test test/sync/order_of_events_test.dart
//   more:  --dart-define=SEEDS=2000      one of them:  --dart-define=SEED=17
import 'dart:async';
import 'dart:math';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:srisurart_pos/core/errors/pos_exception.dart';
import 'package:srisurart_pos/core/network/api_client.dart';
import 'package:srisurart_pos/data/repositories/mechanics_repository.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/api/api_returns_repository.dart';
import 'package:srisurart_pos/data/repositories/api/api_sales_repository.dart';
import 'package:srisurart_pos/data/repositories/api_customers_repository.dart';
import 'package:srisurart_pos/data/repositories/api_mechanics_repository.dart';
import 'package:srisurart_pos/data/repositories/api_products_repository.dart';
import 'package:srisurart_pos/data/repositories/return_plan.dart';
import 'package:srisurart_pos/data/repositories/returns_repository.dart';
import 'package:srisurart_pos/data/repositories/sales_repository.dart';
import 'package:srisurart_pos/data/services/doc_number_service.dart';
import 'package:srisurart_pos/data/sync/sync_facade.dart';
import 'package:srisurart_pos/data/sync/sync_service.dart';
import 'package:srisurart_pos/domain/models/aggregates.dart';

import '../pull_sync_test.dart' show InMemoryTokenStorage;
import '../support/till_server.dart';

const _one = int.fromEnvironment('SEED');
const _seeds = int.fromEnvironment('SEEDS', defaultValue: 60);

void main() {
  for (var seed = _one > 0 ? _one : 1; seed <= (_one > 0 ? _one : _seeds); seed++) {
    test('seed $seed', () async {
      final shop = _Shop(seed);
      addTearDown(shop.close);
      await shop.open();
      for (var i = 0; i < 120; i++) {
        await shop.step();
      }
      await shop.calmDown();
      expect(
        await shop.differences(),
        isEmpty,
        reason: 'SEED=$seed\n${shop.trace.join('\n')}',
      );
    });
  }
}

/// A request that is on its way.
class _OnItsWay {
  _OnItsWay(this.request, this.page);
  final http.Request request;

  /// The page that sent it. After a refresh nobody waits for the answer.
  final int page;
  final answered = Completer<http.Response>();
  http.Response? answer;

  /// Nobody waits for the answer any more.
  bool over = false;

  @override
  String toString() =>
      '${request.method} ${request.url.path.replaceFirst('/api/v1/', '')}';
}

class _Shop {
  _Shop(int seed) : _r = Random(seed);

  final Random _r;
  final trace = <String>[];
  final db = AppDatabase(NativeDatabase.memory());
  final period = DocNumberService.formatPeriod(DateTime.now());
  late final server = TillServer(period: period);
  final net = <_OnItsWay>[];

  late SyncService sync;
  late ApiSalesRepository sales;
  late ApiReturnsRepository returns;
  late ApiProductsRepository products;
  late ApiCustomersRepository customers;
  late ApiMechanicsRepository mechanics;
  var _page = 0;
  var _bad = false;

  /// What the cashier was told, by bill or credit note.
  final sold = <String>{};
  final refunded = <String>{};
  final notSold = <String>{};
  var _selling = 0;

  /// A refund without a clear answer is asked for again until it has one.
  ReturnInput? _refund;
  var _refunding = false;

  /// Pages with a payment or an adjustment that has no clear answer yet: pressed
  /// again until it has one.
  final _open = <Future<void> Function()>[];
  var _pressing = false;

  Future<void> open() async {
    await db.customStatement('PRAGMA foreign_keys = OFF');
    await db.delete(db.products).go();
    await db.delete(db.customers).go();
    await db.delete(db.mechanics).go();
    for (var i = 0; i < 7; i++) {
      server.addProduct('p$i', stock: 12);
    }
    server
      ..addCustomer('c1')
      ..addMechanic('m1')
      ..addMechanic('m2');
    await db.into(db.shifts).insert(
      ShiftsCompanion.insert(
        id: 'shift-1',
        dateStr: '2026-12-26',
        startingCash: 500,
        openedAt: DateTime(2026, 12, 26, 8),
        isActive: const Value(true),
      ),
    );
    final numbers = DocNumberService(db: db);
    await numbers.recordSeedMarker(deviceId: 'd', period: period);
    for (final type in ['receipt', 'cn']) {
      await db.into(db.docCounters).insert(
        DocCountersCompanion.insert(
          deviceId: 'd', deviceNo: 1, docType: type, period: period, lastNo: 0,
        ),
      );
    }
    _loadPage();
    _pull();
    while (net.isNotEmpty) {
      await _arrive(net.first);
      await _answer(net.first);
    }
  }

  Future<void> close() async {
    sync.dispose();
    await db.close();
  }

  void _loadPage() {
    final page = ++_page;
    final wire = MockClient((req) {
      final r = _OnItsWay(req, page);
      net.add(r);
      return r.answered.future;
    });
    final storage = InMemoryTokenStorage();
    const forever = Duration(days: 1); // a lost answer is a step here
    final api = ApiClient(
      baseUrl: 'http://server.test',
      tokenStorage: storage,
      httpClient: wire,
      readTimeout: forever,
      writeTimeout: forever,
    );
    final numbers = DocNumberService(db: db);
    sync = SyncService(
      db: db,
      apiClient: api,
      tokenStorage: storage,
      httpClient: wire,
      healthTimeout: forever,
      autoStartHealthProbe: false,
      docNumberService: numbers,
      onPull: () async => _pull(),
    );
    sales = ApiSalesRepository(
      api: api, db: db, drift: SalesRepository(db), syncService: sync,
      docNumberService: numbers,
    );
    returns = ApiReturnsRepository(
      api: api, db: db, drift: ReturnsRepository(db), syncService: sync,
      docNumberService: numbers,
    );
    products = ApiProductsRepository(db, api);
    customers = ApiCustomersRepository(db, api, syncService: sync);
    mechanics = ApiMechanicsRepository(db, api, syncService: sync);
  }

  void _pull() {
    unawaited(products.syncFromServer());
    unawaited(customers.syncFromServer());
    unawaited(mechanics.syncFromServer());
  }

  Future<void> _quiet() => pumpEventQueue(times: 60);

  T _any<T>(List<T> list) => list[_r.nextInt(list.length)];

  // ── What can happen next ──

  Future<void> step() async {
    final waiting = [for (final n in net) if (n.answer == null) n];
    final there = [for (final n in net) if (n.answer != null) n];
    final events = <(int, String, Future<void> Function())>[
      (5, 'sell', _sell),
      if (_refund == null) (2, 'refund', _newRefund),
      if (_refund != null && !_refunding) (4, 'refund again', _sendRefund),
      (1, 'pull', () async => _pull()),
      (3, 'probe', () async => unawaited(sync.checkHealth())),
      (2, 'unclear bill', _unclear),
      (1, 'owner', _owner),
      if (_open.length < 2) (4, 'pay, adjust, edit', _otherPage),
      if (_open.isNotEmpty && !_pressing) (3, 'press again', _press),
      (1, 'count the shelf', () async {
        final id = _any(server.products.keys.toList());
        final n = _r.nextInt(12);
        trace.add('  $id = $n');
        server.setStock(id, n);
      }),
      // What is refunded with no clear answer is not known after a refresh; the
      // bills list shows it, and that is not here.
      if (_refund == null) (1, 'refresh', () async => _refresh()),
      (1, 'the network changes', () async => _bad = !_bad),
      if (waiting.isNotEmpty) (14, 'arrives', () => _arrive(_any(waiting))),
      if (there.isNotEmpty) (14, 'answer', () => _answer(_any(there))),
      if (_bad && net.isNotEmpty) ...[
        (6, 'answer', () => _answer(_any(net))),
        (12, 'no answer', () => _lose(_any(net))),
      ],
    ];
    var pick = _r.nextInt(events.fold(0, (s, e) => s + e.$1));
    final (_, name, run) = events.firstWhere((e) => (pick -= e.$1) < 0);
    if (!name.startsWith('a')) trace.add(name);
    await run();
    await _quiet();
  }

  Future<void> _arrive(_OnItsWay r) async {
    trace.add('  > $r');
    r.answer ??= server.handle(r.request);
    if (r.over) net.remove(r); // it came too late
  }

  /// The answer gets there: the server's, or the proxy's when that has none yet.
  Future<void> _answer(_OnItsWay r) async {
    final answer = r.answer ?? http.Response('<html>504</html>', 504);
    trace.add('  < $r ${answer.statusCode}');
    _end(r, () => r.answered.complete(answer));
    await _quiet();
  }

  Future<void> _lose(_OnItsWay r) async {
    trace.add('  x $r');
    _end(r, () => r.answered.completeError(http.ClientException('gone')));
  }

  /// The till stops waiting for [r]. One that is still on its way may arrive.
  void _end(_OnItsWay r, void Function() tell) {
    if (!r.over && r.page == _page) tell(); // the code of an old page is gone
    r.over = true;
    if (r.answer != null || _r.nextBool()) net.remove(r);
  }

  void _refresh() {
    sync.dispose();
    _selling = 0;
    _open.clear();
    _pressing = false;
    // The old page is gone: its requests go on, its code does not.
    for (final r in net) {
      r.over = true;
    }
    net.removeWhere((r) => r.answer != null);
    _loadPage();
    _pull();
  }

  Future<void> _sell() async {
    if (_selling > 1) return;
    final ids = [...server.products.keys]..shuffle(_r);
    final lines = [
      for (final id in ids.take(1 + _r.nextInt(2)))
        SaleLineInput(productId: id, name: id, qty: 1 + _r.nextInt(3), price: 100),
    ];
    final pieces = lines.fold(0, (s, l) => s + l.qty);
    final mechanic = _r.nextBool() ? _any(['m1', 'm2']) : null;
    final id = 'sale-${trace.length}';
    final input = SaleInput(
      id: id,
      items: lines,
      subtotal: 100.0 * pieces,
      discount: 0,
      total: 100.0 * pieces,
      paymentMethod: mechanic != null && _r.nextBool() ? 'เครดิตช่าง' : 'เงินสด',
      customerId: _r.nextBool() ? 'c1' : null,
      mechanicId: mechanic,
      mechanicDelta: mechanic == null ? null : _any([-5.0, 0.0, 5.0]) * pieces,
      overrideCreditLimit: true,
    );
    trace.add('  $id ${[for (final l in lines) '${l.productId}x${l.qty}']} '
        '${input.paymentMethod} ${input.customerId} $mechanic');
    final page = _page;
    _selling++;
    unawaited(() async {
      try {
        final bill = await sales.saveSale(input);
        trace.add('  $id sold as ${bill.receiptNo}');
        sold.add(id);
      } on Object catch (e) {
        final unclear = sales.wasLeftUnclear(id);
        trace.add('  $id ${unclear ? 'unclear' : 'not sold'}: $e');
        if (!unclear) notSold.add(id);
      } finally {
        if (page == _page) _selling--;
      }
    }());
  }

  Future<void> _otherPage() async {
    final there = await db.select(db.mechanics).get();
    if (there.isEmpty) return; // nobody to pick yet
    final page = Object();
    final n = 1 + _r.nextInt(4);
    final m = _any(there).id, p = _any(server.products.keys.toList());
    final pay = ('$m pays $n', () => mechanics.addCreditPayment(
      mechanicId: m, amount: n * 10.0, paymentMethod: 'เงินสด',
      allowOverpayment: true, action: page,
    ));
    final (what, run) = _any(<(String, Future<Object?> Function())>[
      pay, pay, // the only one of them that can be queued
      ('$p adjusted by $n', () => products.adjustStock(
        p, n, 'adjustment-in', null, action: page,
      )),
      ('phone $n of c1', () => customers.updateCustomer(
        'c1', CustomersCompanion(phone: Value('$n')),
      )),
    ]);
    late final Future<void> Function() press;
    press = () async {
      trace.add('  $what');
      final open = _page;
      _pressing = true;
      try {
        await run();
        trace.add('  done: $what');
        _open.remove(press);
      } on CreditPaymentQueued {
        trace.add('  queued: $what');
        _open.remove(press);
      } on Object catch (e) {
        trace.add('  $what: $e');
      } finally {
        if (open == _page) _pressing = false;
      }
    };
    _open.add(press);
    if (!_pressing) unawaited(press());
  }

  Future<void> _press() async => unawaited(_any(_open)());

  Future<void> _unclear() async {
    final open = await sales.unclearSale();
    if (open == null) return;
    final again = _r.nextBool();
    trace.add('  ${again ? 'send' : 'check'} ${open.id}');
    unawaited(() async {
      try {
        final (:recorded, why: _) = await (again
            ? sales.resendUnclearSale(open.id)
            : sales.checkUnclearSale(open.id));
        trace.add('  ${open.id} ${recorded == null ? 'not recorded' : 'is recorded'}');
        // Recorded and voided by a full refund is `null` too, with a reason.
        if (recorded != null) sold.add(open.id);
      } on PosException catch (e) {
        trace.add('  ${open.id}: ${e.code}');
      } on Object catch (e) {
        trace.add('  ${open.id}: $e');
      }
    }());
  }

  Future<void> _newRefund() async {
    final bills = [
      for (final s in await db.select(db.sales).get())
        if (!s.voided) s,
    ];
    if (bills.isEmpty) return;
    final bill = _any(bills);
    final back = await refundedQtyOf(db, bill.id);
    final left = [
      for (final i in await (db.select(
        db.saleItems,
      )..where((t) => t.saleId.equals(bill.id))).get())
        if (i.qty > (back[i.productId] ?? 0))
          (i.productId, i.qty - (back[i.productId] ?? 0)),
    ];
    if (left.isEmpty) return;
    final (id, most) = _any(left);
    _refund = ReturnInput(
      saleId: bill.id,
      refundMethod: bill.paymentMethod == 'เครดิตช่าง'
          ? 'หักจากเครดิต'
          : 'เงินสด',
      items: [
        ReturnLineInput(
          productId: id, name: id, qty: 1 + _r.nextInt(most), price: 100,
        ),
      ],
    );
    await _sendRefund();
  }

  Future<void> _sendRefund() async {
    final input = _refund!;
    trace.add('  ${input.saleId} gets back ${input.items.single.productId}'
        'x${input.items.single.qty}');
    _refunding = true;
    unawaited(() async {
      try {
        final note = await returns.createReturn(input);
        trace.add('  refunded as ${note.cnNo}');
        refunded.add(note.id);
        _refund = null;
      } on PosException catch (e) {
        trace.add('  refund: ${e.code}');
        // A verdict is final; everything else is asked again.
        if (const {
          'OVER_REFUND', 'SALE_VOIDED', 'SALE_NOT_FOUND',
        }.contains(e.code)) {
          _refund = null;
        }
      } on Object catch (e) {
        trace.add('  refund: $e');
        if ('$e'.contains('คืนเกินจำนวนที่ขาย')) _refund = null;
      } finally {
        _refunding = false;
      }
    }());
  }

  /// The owner drops what the server refused, or finds the goods on the shelf
  /// after all when the bill has been refunded meanwhile and cannot be dropped.
  Future<void> _owner() async {
    for (final op in sync.currentNeedsOwner) {
      if (op.status == OutboxOpStatus.stuck) {
        trace.add('  send ${op.type} again');
        unawaited(sync.resend(op.opId).then((_) {}, onError: (_) {}));
        return;
      }
      trace.add('  drop ${op.type} ${op.payload['id']} ${op.lastCode}');
      unawaited(() async {
        try {
          final done = await sync.discard(op.opId, 'n');
          if (!done.serverHasRow) {
            sold.remove(op.payload['id']);
            refunded.remove(op.payload['id']);
          }
        } on PosException catch (e) {
          trace.add('  drop: ${e.code}, sent again');
          for (final p in server.products.keys) {
            server.setStock(p, server.products[p]!['stock'] + 9);
          }
          await sync.resend(op.opId);
        } on Object catch (e) {
          trace.add('  drop: $e');
        }
      }());
      return;
    }
  }

  /// The network is good again, and everybody finishes what they began.
  Future<void> calmDown() async {
    trace.add('── calm ──');
    for (var i = 0; i < 80; i++) {
      while (net.isNotEmpty) {
        final r = net.first;
        await _arrive(r);
        await _answer(r);
      }
      if (_open.isNotEmpty && !_pressing) {
        await _press();
      } else if (_refund != null && !_refunding) {
        await _sendRefund();
      } else if (await sales.unclearSale() != null) {
        await _unclear();
      } else if (sync.currentNeedsOwner.isNotEmpty) {
        await _owner();
      } else if (sync.currentStatus != SyncStatus.online) {
        unawaited(sync.checkHealth());
      } else if (await sync.hasSendableOps()) {
        unawaited(sync.push());
      } else {
        break;
      }
      await _quiet();
    }
    _pull();
    await _quiet();
    while (net.isNotEmpty) {
      await _arrive(net.first);
      await _answer(net.first);
    }
  }

  // ── What must be true then ──

  Future<List<String>> differences() async {
    final here = await db.select(db.sales).get();
    final notesHere = await db.select(db.returns).get();
    String set(Iterable<String> ids) => (ids.toList()..sort()).join(' ');
    double baht(Object? wire) => double.parse('$wire');
    final want = <String, Object>{
      'bills': set(server.bills.keys),
      'credit notes': set(server.notes.keys),
      'told as sold, not there': '',
      'told as not sold, but there': '',
      'told as refunded, not there': '',
      'still unsent': 0,
      'receipt numbers twice': 0,
      for (final b in server.bills.values)
        '${b['id']}': '${b['receiptNo']} ${b['voided'] ?? false}',
      for (final p in server.products.values) '${p['id']}': p['stock'] as int,
      for (final c in server.customers.values)
        '${c['id']}': (c['points'], baht(c['totalSpend'])),
      for (final m in server.mechanics.values)
        '${m['id']}': (
          baht(m['creditBalance']),
          baht(m['totalSales']),
          baht(m['totalDiscount']),
          baht(m['totalMarkup']),
        ),
    };
    final have = <String, Object>{
      'bills': set(here.map((s) => s.id)),
      'credit notes': set(notesHere.map((n) => n.id)),
      'told as sold, not there': set(
        sold.difference(server.bills.keys.toSet()),
      ),
      'told as not sold, but there': set(
        notSold.intersection(server.bills.keys.toSet()),
      ),
      'told as refunded, not there': set(
        refunded.difference(server.notes.keys.toSet()),
      ),
      'still unsent': (await db.select(db.outboxOps).get()).length,
      'receipt numbers twice':
          here.length - {for (final s in here) s.receiptNo}.length,
      for (final s in here) s.id: '${s.receiptNo} ${s.voided}',
      for (final p in await db.select(db.products).get()) p.id: p.stock,
      for (final c in await db.select(db.customers).get())
        c.id: (c.points, c.totalSpend),
      for (final m in await db.select(db.mechanics).get())
        m.id: (m.creditBalance, m.totalSales, m.totalDiscount, m.totalMarkup),
    };
    return [
      for (final k in {...want.keys, ...have.keys})
        if (want[k] != have[k]) '$k: server ${want[k]}, till ${have[k]}',
    ];
  }
}
