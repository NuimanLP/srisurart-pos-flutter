// PaymentStep: what each method shows, when the confirm button is ready, the
// keypad, and that confirm is on screen without scrolling at the iPad sizes.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:srisurart_pos/core/theme/app_theme.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/presentation/widgets/payment_step.dart';
import 'package:srisurart_pos/presentation/widgets/qr_payment_panel.dart';
import 'package:srisurart_pos/presentation/widgets/ui_zoom.dart';

const _tao = MechanicRow(
  id: 'm1',
  code: 'M001',
  name: 'Tao',
  nameTH: 'ช่างเต่า',
  creditLimit: 1000,
  creditBalance: 500,
  totalSales: 0,
  totalCredit: 0,
  totalDiscount: 0,
  totalMarkup: 0,
  createdAt: '2026-12-25',
);

PaymentAccountRow _acc(int i) => PaymentAccountRow(
  id: 'a$i',
  nickname: 'บัญชีร้าน $i',
  bankCode: 'kbank',
  kind: 'promptpay',
  promptpayId: '081234567$i',
  isDefault: i == 0,
  sortOrder: i,
);

/// Holds the values the way CheckoutScreen will.
class _Host extends StatefulWidget {
  const _Host({
    super.key,
    required this.total,
    this.method = PaymentMethod.cash,
    this.cash = '',
    this.mechanic,
    this.accounts = const [],
    this.submitting = false,
  });
  final double total;
  final PaymentMethod method;
  final String cash;
  final MechanicRow? mechanic;
  final List<PaymentAccountRow> accounts;
  final bool submitting;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  late var method = widget.method;
  late var cash = widget.cash;
  late var account = widget.accounts.firstOrNull;
  int confirmed = 0;
  int backs = 0;

  @override
  Widget build(BuildContext context) => PaymentStep(
    total: widget.total,
    method: method,
    onMethodChanged: (m) => setState(() => method = m),
    cashText: cash,
    onCashChanged: (t) => setState(() => cash = t),
    mechanic: widget.mechanic,
    accounts: widget.accounts,
    selectedAccount: account,
    onAccountSelected: (a) => setState(() => account = a),
    onConfirm: () => confirmed++,
    onBack: () => backs++,
    submitting: widget.submitting,
  );
}

void main() {
  final key = GlobalKey<_HostState>();
  final confirm = find.byKey(const Key('payment-confirm'));

  Future<void> pump(
    WidgetTester tester,
    _Host host, {
    Size size = const Size(698, 760),
    double zoom = 1,
    double textScale = 1,
    ThemeData? theme,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme ?? AppTheme.light,
        home: Scaffold(body: host),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: UiZoom(zoom: zoom, child: child!),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> press(WidgetTester tester, String keys) async {
    for (final k in keys.split('')) {
      await tester.tap(find.byKey(ValueKey('cash-key-$k')));
      await tester.pump();
    }
  }

  String label(WidgetTester tester) => tester
      .widget<Text>(find.descendant(of: confirm, matching: find.byType(Text)))
      .data!;
  bool ready(WidgetTester tester) =>
      tester.widget<FilledButton>(confirm).onPressed != null;

  test('cash keypad text', () {
    String type(String keys) => keys.split('').fold('', pressCashKey);
    expect(type('205'), '205');
    expect(type('205.50'), '205.50');
    expect(type('205.505'), '205.50'); // satang only
    expect(type('1.2.3'), '1.23');
    expect(type('.5'), '0.5');
    expect(type('007'), '7');
    expect(type('0.5'), '0.5');
    expect(type('12345678'), '1234567'); // a till never takes 8 digits
    expect(pressCashKey('30', cashKeyBackspace), '3');
    expect(pressCashKey('', cashKeyBackspace), '');
  });

  test('banknote amounts are above the total, without repeats', () {
    expect(quickCashAmounts(205), [300, 500, 1000]);
    expect(quickCashAmounts(100), [500, 1000]);
    expect(quickCashAmounts(1000), isEmpty);
    expect(quickCashAmounts(1205), [1300, 1500]);
    expect(quickCashAmounts(0), [1000]);
  });

  test('change ignores rounding crumbs', () {
    expect(cashChange(0.1 + 0.2, '0.3'), 0);
    expect(cashChange(205, ''), -205);
    expect(cashAmountText(205.5), '205.50');
    expect(cashAmountText(205), '205');
  });

  test('method labels are the stored values', () {
    expect(PaymentMethod.values.map((m) => m.label), [
      'เงินสด',
      'โอน/QR',
      'เครดิตช่าง',
    ]);
    expect(PaymentMethod.fromLabel('โอน/QR'), PaymentMethod.qr);
    expect(PaymentMethod.fromLabel(null), PaymentMethod.cash);
  });

  testWidgets('cash: short, then change, on the button and in large', (
    tester,
  ) async {
    await pump(tester, _Host(key: key, total: 205));
    expect(label(tester), 'ยังขาด ฿205');
    expect(ready(tester), isFalse);

    await press(tester, '150');
    expect(label(tester), 'ยังขาด ฿55');
    expect(find.byKey(const Key('cash-short')), findsOneWidget);
    expect(ready(tester), isFalse);

    await tester.tap(find.byKey(const ValueKey('cash-note-300')));
    await tester.pump();
    expect(key.currentState!.cash, '300');
    expect(label(tester), 'รับเงินสด ฿205 · ทอน ฿95');
    expect(
      tester.widget<Text>(find.byKey(const Key('cash-change'))).data,
      '฿95',
    );
    await tester.tap(confirm);
    expect(key.currentState!.confirmed, 1);
  });

  testWidgets('exact amount, satang included', (tester) async {
    await pump(tester, _Host(key: key, total: 205.5));
    await tester.tap(find.byKey(const Key('cash-exact')));
    await tester.pump();
    expect(key.currentState!.cash, '205.50');
    expect(label(tester), 'รับเงินสด ฿205.5');
    expect(ready(tester), isTrue);
  });

  testWidgets('a digit after a banknote starts a new amount', (tester) async {
    await pump(tester, _Host(key: key, total: 205));
    await tester.tap(find.byKey(const ValueKey('cash-note-300')));
    await tester.pump();
    await press(tester, '25');
    expect(key.currentState!.cash, '25');
    await press(tester, cashKeyBackspace);
    expect(key.currentState!.cash, '2');
  });

  testWidgets('QR: allowed with and without an account', (tester) async {
    await pump(
      tester,
      _Host(key: key, total: 205, method: PaymentMethod.qr),
    );
    expect(find.text(qrNoAccountsHint), findsOneWidget);
    expect(label(tester), 'ได้รับเงินโอนแล้ว ฿205');
    expect(ready(tester), isTrue);

    final key2 = GlobalKey<_HostState>();
    await pump(
      tester,
      _Host(
        key: key2,
        total: 205,
        method: PaymentMethod.qr,
        accounts: [_acc(0), _acc(1)],
      ),
    );
    await tester.tap(find.byKey(const ValueKey('qr-account-a1')));
    await tester.pump();
    expect(key2.currentState!.account!.id, 'a1');
  });

  testWidgets('credit needs a mechanic', (tester) async {
    await pump(tester, _Host(key: key, total: 205));
    expect(find.text('เลือกช่างก่อน'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('pay-method-credit')));
    await tester.pump();
    expect(key.currentState!.method, PaymentMethod.cash);
  });

  testWidgets('credit: balance after, and over the limit still confirms', (
    tester,
  ) async {
    await pump(tester, _Host(key: key, total: 205, mechanic: _tao));
    await tester.tap(find.byKey(const ValueKey('pay-method-credit')));
    await tester.pump();
    expect(find.text('ช่างเต่า'), findsOneWidget);
    expect(find.text('฿705'), findsOneWidget);
    expect(find.text('⚠ เกินวงเงินเครดิต!'), findsNothing);
    expect(label(tester), 'ลงเครดิตช่าง ฿205');
    expect(ready(tester), isTrue);

    // The caller asks 'ยืนยันขายเครดิต?', so the button must reach it.
    final key2 = GlobalKey<_HostState>();
    await pump(
      tester,
      _Host(
        key: key2,
        total: 600,
        mechanic: _tao,
        method: PaymentMethod.credit,
      ),
    );
    expect(find.text('⚠ เกินวงเงินเครดิต!'), findsOneWidget);
    await tester.tap(confirm);
    expect(key2.currentState!.confirmed, 1);
  });

  testWidgets('while saving nothing can be pressed', (tester) async {
    await pump(
      tester,
      _Host(key: key, total: 205, cash: '300', submitting: true),
    );
    expect(label(tester), 'กำลังบันทึก…');
    expect(ready(tester), isFalse);
    await tester.tap(
      find.byKey(const ValueKey('cash-key-1')),
      warnIfMissed: false,
    );
    await tester.tap(find.text('กลับ'));
    await tester.pump();
    expect(key.currentState!.cash, '300');
    expect(key.currentState!.backs, 0);
  });

  // The whole iPad screen, the pane the review planned (rail + top bar + cart
  // taken off), and a phone.
  for (final (name, size) in const [
    ('landscape', Size(1210, 834)),
    ('portrait', Size(834, 1210)),
    ('landscape pane', Size(698, 760)),
    ('portrait pane', Size(434, 1080)),
    ('phone', Size(400, 800)),
  ]) {
    for (final m in PaymentMethod.values) {
      testWidgets('$name: ${m.name} fits without scrolling', (tester) async {
        await pump(
          tester,
          _Host(
            key: key,
            total: 123456.75,
            method: m,
            cash: '200000',
            mechanic: _tao,
            accounts: [for (var i = 0; i < 5; i++) _acc(i)],
          ),
          size: size,
        );
        expect(tester.takeException(), isNull);
        expect(tester.getRect(confirm).bottom, lessThanOrEqualTo(size.height));
        final scroll = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        if (name != 'phone') {
          expect(scroll.position.maxScrollExtent, 0);
        }
      });
    }
  }

  // The zoom sizes of route_smoke_test.dart, and the largest text setting.
  for (final (name, size, zoom, scale) in const [
    ('3x full HD', Size(1920, 1080), 3.0, 1.0),
    ('2x laptop', Size(1366, 768), 2.0, 1.0),
    ('3x laptop', Size(1366, 768), 3.0, 1.0),
    ('large text', Size(698, 760), 1.0, 1.6),
  ]) {
    for (final m in PaymentMethod.values) {
      testWidgets('$name: ${m.name} has no overflow, confirm on screen', (
        tester,
      ) async {
        await pump(
          tester,
          _Host(
            key: key,
            total: 205,
            method: m,
            mechanic: _tao,
            accounts: [_acc(0), _acc(1)],
          ),
          size: size,
          zoom: zoom,
          textScale: scale,
          theme: AppTheme.dark,
        );
        expect(tester.takeException(), isNull);
        expect(confirm.hitTestable(), findsOneWidget);
        if (m == PaymentMethod.cash) {
          final note = find.byKey(const ValueKey('cash-note-300'));
          await tester.ensureVisible(note);
          await tester.pump();
          await tester.tap(note);
          await tester.pump();
          expect(label(tester), 'รับเงินสด ฿205 · ทอน ฿95');
          await tester.tap(confirm);
          expect(key.currentState!.confirmed, 1);
        }
      });
    }
  }
}
