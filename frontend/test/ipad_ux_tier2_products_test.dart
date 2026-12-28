// iPad stock entry, UX review "Tier 2" (owner decisions 2026-11-30):
//
// 1. A new product's สต็อกขั้นต่ำ starts at 1 (was 5), also after
//    บันทึกและเพิ่มต่อ resets the form.
// 3. The form reads รหัสสินค้า → names → แบรนด์ → ประเภทสินค้า → ราคาขาย,
//    ราคาทุน (+ ค่าขนส่ง beside it), สต็อก → ใช้กับรถรุ่น, สต็อกขั้นต่ำ, and
//    Next walks it in that order, at 1180x820, 820x1180 and 507x820.
// 4. A tap on a product row (table) or card (portrait) opens แก้ไขสินค้า;
//    ลบ moved from the row/card into that dialog (same confirm, same
//    gating). In เลือกเพื่อลบ mode a tap still toggles the selection, and the
//    row's own buttons never also fire the row tap.

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:srisurart_pos/core/errors/pos_exception.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/products_repository.dart';
import 'package:srisurart_pos/data/sync/sync_facade.dart';
import 'package:srisurart_pos/presentation/blocs/cart_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/pending_quote_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/ui_zoom_cubit.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/screens/products_screen.dart';
import 'package:srisurart_pos/presentation/widgets/lazy_data_table.dart';
import 'package:srisurart_pos/presentation/widgets/ui_zoom.dart';

import 'support/fake_sync_facade.dart';
import 'support/product_form.dart';

const _landscape = Size(1180, 820);
const _portrait = Size(820, 1180);
const _split = Size(507, 820);

/// The add-product form's category Row overflows a few px in the test font
/// (pre-existing, see ipad_stock_entry_test.dart). Anything else fails.
void _allowCategoryOverflow(WidgetTester tester) {
  final e = tester.takeException();
  if (e == null) return;
  expect(e.toString(), contains('A RenderFlex overflowed by'));
}

Future<void> _settle(WidgetTester tester) async {
  await Future<void>.delayed(const Duration(milliseconds: 50));
  await tester.pumpAndSettle(const Duration(milliseconds: 100));
  _allowCategoryOverflow(tester);
}

Future<FakeSyncFacade> _pump(
  WidgetTester tester,
  AppDatabase db, {
  Size screen = _landscape,
  ProductsRepository? products,
  SyncStatus status = SyncStatus.online,
}) async {
  tester.view.physicalSize = screen;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final sync = FakeSyncFacade(initialStatus: status);
  await tester.pumpWidget(
    MultiRepositoryProvider(
      providers: [
        ...repositoryProviders(db, useApiRepositories: false),
        if (products != null)
          RepositoryProvider<ProductsRepository>.value(value: products),
        RepositoryProvider<SyncFacade>.value(value: sync),
      ],
      child: MultiBlocProvider(
        providers: [
          BlocProvider<UiZoomCubit>(create: (_) => UiZoomCubit()),
          BlocProvider<PendingQuoteCubit>(create: (_) => PendingQuoteCubit()),
          BlocProvider<CartCubit>(create: (_) => CartCubit()),
        ],
        child: MaterialApp(
          builder: (context, child) => UiZoom(zoom: 1.0, child: child!),
          home: const Scaffold(body: ProductsScreen()),
        ),
      ),
    ),
  );
  await _settle(tester);
  return sync;
}

Future<void> _openAdd(WidgetTester tester) async {
  await tester.tap(find.text('เพิ่มสินค้า'));
  await _settle(tester);
  expect(find.text('เพิ่มสินค้าใหม่'), findsOneWidget);
}

/// The form label [label] (a required one ends in " *") in the open dialog.
Finder _label(String label) => find.descendant(
  of: find.byType(Dialog),
  matching: find.byWidgetPredicate((w) {
    if (w is! RichText) return false;
    final t = w.text.toPlainText();
    return t == label || t == '$label *';
  }),
);

/// The text field next to the form label [label] (see ipad_stock_entry_test).
Finder _field(String label) {
  final around = find.ancestor(
    of: _label(label).first,
    matching: find.byWidgetPredicate((w) => w is Column || w is Row),
  );
  for (final e in around.evaluate()) {
    final f = find.descendant(
      of: find.byElementPredicate((x) => x == e),
      matching: find.byType(EditableText),
    );
    if (f.evaluate().isNotEmpty) return f.first;
  }
  throw StateError('no text field for "$label"');
}

EditableText _edit(WidgetTester tester, String label) =>
    tester.widget<EditableText>(_field(label));

String _text(WidgetTester tester, String label) =>
    _edit(tester, label).controller.text;

Future<void> _type(WidgetTester tester, String label, String text) async {
  await tester.ensureVisible(_field(label));
  await tester.enterText(_field(label), text);
  await tester.pump();
  _allowCategoryOverflow(tester);
}

final _saveNext = find.byKey(const Key('product-save-next'));
final _delete = find.byKey(const Key('product-delete'));
final _search = find.widgetWithText(TextField, 'ค้นหา ชื่อ / รหัส…');

Future<ProductRow?> _byPartNo(AppDatabase db, String partNo) => (db.select(
  db.products,
)..where((t) => t.partNo.equals(partNo))).getSingleOrNull();

Future<ProductRow> _insert(AppDatabase db, String partNo) async {
  final cat = (await ProductsRepository(db).getCategories()).first;
  return (await ProductsRepository(db).add(
    ProductsCompanion.insert(
      id: '',
      partNo: partNo,
      name: 'Test $partNo',
      nameTH: 'ทดสอบ $partNo',
      category: cat,
      brand: '',
      price: 100,
      cost: 10,
      stock: 3,
      minStock: 2,
    ),
  ))!;
}

/// deleteMany refuses every id with [reason], or throws [error].
class _RefusingDelete extends ProductsRepository {
  _RefusingDelete(super.db, {this.reason, this.error});
  final String? reason;
  final Object? error;
  int calls = 0;

  @override
  Future<BulkDeleteResult> deleteMany(List<String> ids) async {
    calls++;
    if (error != null) throw error!;
    return BulkDeleteResult(const [], {for (final id in ids) id: reason!});
  }
}

/// The list narrowed to [partNo] (the seed holds 12 other products).
Future<void> _searchFor(WidgetTester tester, String partNo) async {
  await tester.enterText(_search, partNo);
  await _settle(tester);
  expect(find.text('Test $partNo'), findsOneWidget);
}

/// The form in the order the owner reads it (2026-11-30).
const _formOrder = [
  'รหัสสินค้า',
  'ชื่อ (EN)',
  'ชื่อ (TH)',
  'แบรนด์',
  'ประเภทสินค้า',
  'ราคาขาย ฿ (รวม VAT)',
  'ราคาทุน ฿',
  'ค่าขนส่ง ฿',
  'สต็อก',
  'ใช้กับรถรุ่น',
  'สต็อกขั้นต่ำ',
];

void main() {
  setUpAll(() async {
    await initializeDateFormatting('th', null);
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  group('สต็อกขั้นต่ำ default', () {
    testWidgets('Add opens at 1; บันทึกและเพิ่มต่อ resets it to 1', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      await tester.runAsync(() async {
        await _pump(tester, db);
        await _openAdd(tester);
        expect(_text(tester, 'สต็อกขั้นต่ำ'), '1');

        await completeProductForm(tester);
        await _type(tester, 'รหัสสินค้า', 'MIN-001');
        await _type(tester, 'ชื่อ (TH)', 'ผ้าเบรก');
        await _type(tester, 'สต็อกขั้นต่ำ', '3');
        await tester.ensureVisible(_saveNext);
        await tester.tap(_saveNext);
        await _settle(tester);
        expect((await _byPartNo(db, 'MIN-001'))!.minStock, 3);
        expect(_text(tester, 'สต็อกขั้นต่ำ'), '1');

        await completeProductForm(tester);
        await _type(tester, 'รหัสสินค้า', 'MIN-002');
        await _type(tester, 'ชื่อ (TH)', 'กรองน้ำมัน');
        await tester.ensureVisible(_saveNext);
        await tester.tap(_saveNext);
        await _settle(tester);
        expect((await _byPartNo(db, 'MIN-002'))!.minStock, 1);
        await db.close();
      });
    });

    testWidgets('an existing product keeps its own สต็อกขั้นต่ำ', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      await tester.runAsync(() async {
        await _insert(db, 'MIN-OLD'); // minStock 2
        await _pump(tester, db);
        await _searchFor(tester, 'MIN-OLD');
        await tester.tap(find.text('Test MIN-OLD'));
        await _settle(tester);
        expect(find.text('แก้ไขสินค้า'), findsOneWidget);
        expect(_text(tester, 'สต็อกขั้นต่ำ'), '2');
        await db.close();
      });
    });
  });

  group('form order', () {
    for (final (name, size) in [
      ('landscape', _landscape),
      ('portrait', _portrait),
      ('split view', _split),
    ]) {
      testWidgets('$name ${size.width.toInt()}x${size.height.toInt()}: the '
          'fields read in the owner\'s order; ค่าขนส่ง sits beside ราคาทุน', (
        tester,
      ) async {
        final db = AppDatabase(NativeDatabase.memory());
        await tester.runAsync(() async {
          await _pump(tester, db, screen: size);
          await _openAdd(tester);
          final rects = {
            for (final l in _formOrder) l: tester.getRect(_label(l).first),
          };
          for (var i = 0; i + 1 < _formOrder.length; i++) {
            final a = rects[_formOrder[i]]!;
            final b = rects[_formOrder[i + 1]]!;
            // Reading order: a row above, or the same row further left.
            final sameRow = (a.top - b.top).abs() <= 4;
            expect(
              sameRow ? a.left < b.left : a.top < b.top,
              isTrue,
              reason:
                  '${_formOrder[i]} $a should come before '
                  '${_formOrder[i + 1]} $b',
            );
          }
          final cost = rects['ราคาทุน ฿']!;
          final freight = rects['ค่าขนส่ง ฿']!;
          expect(
            (cost.top - freight.top).abs(),
            lessThanOrEqualTo(4),
            reason: 'ค่าขนส่ง $freight beside ราคาทุน $cost',
          );
          // Every field inside the dialog, none cut off on the right.
          final dialog = tester.getRect(find.byType(Dialog));
          for (final l in _formOrder) {
            expect(rects[l]!.right, lessThanOrEqualTo(dialog.right), reason: l);
          }
          await db.close();
        });
      });
    }

    testWidgets('Edit: Next walks the editable fields in the same order', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      await tester.runAsync(() async {
        await _insert(db, 'ORD-EDIT');
        await _pump(tester, db);
        await _searchFor(tester, 'ORD-EDIT');
        await tester.tap(find.text('Test ORD-EDIT'));
        await _settle(tester);
        expect(find.text('แก้ไขสินค้า'), findsOneWidget);
        const order = [
          'ชื่อ (EN)',
          'ชื่อ (TH)',
          'แบรนด์',
          'ราคาขาย ฿ (รวม VAT)',
          'ราคาทุน ฿',
          // สต็อก is locked on edit (ปรับสต็อก changes it).
          'ใช้กับรถรุ่น',
          'สต็อกขั้นต่ำ',
        ];
        await tester.tap(_field(order.first));
        await _settle(tester);
        for (var i = 0; i + 1 < order.length; i++) {
          expect(
            _edit(tester, order[i]).focusNode.hasFocus,
            isTrue,
            reason: order[i],
          );
          await tester.testTextInput.receiveAction(TextInputAction.next);
          await _settle(tester);
          expect(
            _edit(tester, order[i + 1]).focusNode.hasFocus,
            isTrue,
            reason: 'Next from ${order[i]} should land on ${order[i + 1]}',
          );
        }
        await db.close();
      });
    });
  });

  group('tap a product to edit it', () {
    for (final (name, size) in [('table', _landscape), ('card', _portrait)]) {
      testWidgets('$name: a tap on the product opens แก้ไขสินค้า', (
        tester,
      ) async {
        final db = AppDatabase(NativeDatabase.memory());
        await tester.runAsync(() async {
          final p = await _insert(db, 'TAP-1');
          await _pump(tester, db, screen: size);
          if (name == 'card') {
            expect(find.byKey(const Key('products-card-list')), findsOneWidget);
          } else {
            expect(find.byType(LazyDataTable), findsOneWidget);
          }
          await _searchFor(tester, 'TAP-1');
          await tester.tap(find.text('Test TAP-1'));
          await _settle(tester);
          expect(find.text('แก้ไขสินค้า'), findsOneWidget);
          expect(_text(tester, 'รหัสสินค้า'), p.partNo);
          await db.close();
        });
      });

      testWidgets('$name: ปรับสต็อก and พิมพ์ป้าย do not also open แก้ไข', (
        tester,
      ) async {
        final db = AppDatabase(NativeDatabase.memory());
        await tester.runAsync(() async {
          await _insert(db, 'TAP-BTN');
          await _pump(tester, db, screen: size);
          await _searchFor(tester, 'TAP-BTN');
          final adjustIcon = find.byTooltip('ปรับสต็อก');
          final adjust = adjustIcon.evaluate().isNotEmpty
              ? adjustIcon.first
              : find.text('ปรับสต็อก').first;
          // The table scrolls sideways: bring the action column on screen.
          await tester.ensureVisible(adjust);
          await _settle(tester);
          await tester.tap(adjust);
          await _settle(tester);
          expect(find.widgetWithText(Dialog, 'ปรับสต็อก'), findsOneWidget);
          expect(find.text('แก้ไขสินค้า'), findsNothing);
          await tester.tap(find.text('ยกเลิก').last);
          await _settle(tester);
          expect(find.byType(Dialog), findsNothing);

          await tester.ensureVisible(find.byTooltip('พิมพ์ป้าย'));
          await _settle(tester);
          await tester.tap(find.byTooltip('พิมพ์ป้าย'));
          await _settle(tester);
          expect(find.text('แก้ไขสินค้า'), findsNothing);
          await db.close();
        });
      });

      testWidgets('$name: offline, a tap says why instead of nothing, and '
          'opens no แก้ไข', (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        await tester.runAsync(() async {
          await _insert(db, 'TAP-OFF');
          await _pump(tester, db, screen: size, status: SyncStatus.degraded);
          await _searchFor(tester, 'TAP-OFF');
          await tester.tap(find.text('Test TAP-OFF'));
          await _settle(tester);
          expect(find.byType(Dialog), findsNothing);
          expect(
            find.text(
              'ระบบอยู่ในสถานะออฟไลน์ ไม่สามารถดำเนินการเกี่ยวกับสินค้าได้',
            ),
            findsOneWidget,
          );
          await db.close();
        });
      });

      testWidgets('$name: no ลบ on the row/card any more', (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        await tester.runAsync(() async {
          await _insert(db, 'TAP-NODEL');
          await _pump(tester, db, screen: size);
          await _searchFor(tester, 'TAP-NODEL');
          expect(find.byTooltip('ลบ'), findsNothing);
          expect(find.byIcon(Icons.delete_outline), findsNothing);
          // ปรับสต็อก and พิมพ์ป้าย stay.
          expect(find.byTooltip('พิมพ์ป้าย'), findsOneWidget);
          expect(
            find.byTooltip('ปรับสต็อก').evaluate().length +
                find.text('ปรับสต็อก').evaluate().length,
            greaterThan(0),
          );
          await db.close();
        });
      });

      testWidgets('$name: in เลือกเพื่อลบ a tap toggles the selection, never '
          'opens แก้ไข', (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        await tester.runAsync(() async {
          await _insert(db, 'TAP-SEL');
          await _pump(tester, db, screen: size);
          await _searchFor(tester, 'TAP-SEL');
          await tester.tap(find.byKey(const Key('bulk-delete-toggle')));
          await _settle(tester);
          expect(find.text('เลือกแล้ว 0 รายการ'), findsOneWidget);
          await tester.tap(find.text('Test TAP-SEL'));
          await _settle(tester);
          expect(find.byType(Dialog), findsNothing);
          expect(find.text('เลือกแล้ว 1 รายการ'), findsOneWidget);
          await tester.tap(find.text('Test TAP-SEL'));
          await _settle(tester);
          expect(find.text('เลือกแล้ว 0 รายการ'), findsOneWidget);
          await db.close();
        });
      });
    }
  });

  group('ลบ in แก้ไขสินค้า', () {
    Future<void> openEdit(WidgetTester tester, String partNo) async {
      await _searchFor(tester, partNo);
      await tester.tap(find.text('Test $partNo'));
      await _settle(tester);
      expect(find.text('แก้ไขสินค้า'), findsOneWidget);
    }

    testWidgets('the same confirm; ยกเลิก keeps it, ตกลง deletes it and '
        'closes the dialog', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      await tester.runAsync(() async {
        final p = await _insert(db, 'DEL-1');
        await _pump(tester, db);
        await openEdit(tester, 'DEL-1');
        expect(_delete, findsOneWidget);
        await tester.ensureVisible(_delete);
        await tester.tap(_delete);
        await _settle(tester);
        expect(find.text('ลบสินค้า'), findsOneWidget);
        expect(
          find.text(
            'ลบสินค้า "${p.name}" (${p.partNo}) ?\nการลบจะไม่สามารถกู้คืนได้',
          ),
          findsOneWidget,
        );
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('ยกเลิก'),
          ),
        );
        await _settle(tester);
        expect(find.text('แก้ไขสินค้า'), findsOneWidget, reason: 'still open');
        expect(
          (await ProductsRepository(db).getAll()).any((x) => x.id == p.id),
          isTrue,
        );

        await tester.tap(_delete);
        await _settle(tester);
        await tester.tap(find.text('ตกลง'));
        await _settle(tester);
        expect(find.byType(Dialog), findsNothing);
        final left = await ProductsRepository(db).getAll();
        expect(left.any((x) => x.id == p.id), isFalse);
        expect(find.text('Test DEL-1'), findsNothing);
        await db.close();
      });
    });

    testWidgets('offline (degraded): ลบ is disabled, as on the row before', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      await tester.runAsync(() async {
        await _insert(db, 'DEL-OFF');
        final sync = await _pump(tester, db);
        await openEdit(tester, 'DEL-OFF');
        expect(tester.widget<ButtonStyleButton>(_delete).onPressed, isNotNull);
        sync.emitStatus(SyncStatus.degraded);
        await _settle(tester);
        expect(tester.widget<ButtonStyleButton>(_delete).onPressed, isNull);
        await db.close();
      });
    });

    Future<void> confirmDelete(WidgetTester tester) async {
      await tester.ensureVisible(_delete);
      await tester.tap(_delete);
      await _settle(tester);
      await tester.tap(find.text('ตกลง'));
      await _settle(tester);
    }

    final refusal = find.descendant(
      of: find.byType(Dialog),
      matching: find.byKey(const Key('product-save-error')),
    );

    testWidgets('a refused delete is said inside แก้ไขสินค้า, which stays '
        'open with ลบ usable again', (tester) async {
      const reason = 'ลบไม่ได้ มีรายการที่ยังไม่ได้ส่ง (ทดสอบ)';
      final db = AppDatabase(NativeDatabase.memory());
      final repo = _RefusingDelete(db, reason: reason);
      await tester.runAsync(() async {
        await _insert(db, 'DEL-NO');
        await _pump(tester, db, products: repo);
        await openEdit(tester, 'DEL-NO');
        await confirmDelete(tester);
        expect(repo.calls, 1);
        expect(find.text('แก้ไขสินค้า'), findsOneWidget);
        expect(refusal, findsOneWidget);
        expect(tester.widget<Text>(refusal).data, reason);
        expect(find.byType(SnackBar), findsNothing);
        expect(tester.widget<ButtonStyleButton>(_delete).onPressed, isNotNull);
        await db.close();
      });
    });

    testWidgets('a delete that throws is said inside the dialog and ลบ is '
        'usable again (never stuck)', (tester) async {
      const msg = 'ไม่สามารถเชื่อมต่อเซิร์ฟเวอร์ได้ (ทดสอบ)';
      final db = AppDatabase(NativeDatabase.memory());
      final repo = _RefusingDelete(
        db,
        error: const PosException('NETWORK_ERROR', msg),
      );
      await tester.runAsync(() async {
        await _insert(db, 'DEL-THROW');
        await _pump(tester, db, products: repo);
        await openEdit(tester, 'DEL-THROW');
        await confirmDelete(tester);
        expect(find.text('แก้ไขสินค้า'), findsOneWidget);
        expect(refusal, findsOneWidget);
        expect(tester.widget<Text>(refusal).data, msg);
        expect(tester.widget<ButtonStyleButton>(_delete).onPressed, isNotNull);
        expect(
          tester
              .widget<ButtonStyleButton>(find.byKey(const Key('product-save')))
              .onPressed,
          isNotNull,
        );
        await db.close();
      });
    });

    for (final (name, size) in [
      ('landscape', _landscape),
      ('portrait', _portrait),
      ('split view', _split),
    ]) {
      testWidgets('$name: ลบ sits at the far left, apart from ยกเลิก / บันทึก', (
        tester,
      ) async {
        final db = AppDatabase(NativeDatabase.memory());
        await tester.runAsync(() async {
          await _insert(db, 'DEL-POS');
          await _pump(tester, db, screen: size);
          await openEdit(tester, 'DEL-POS');
          final del = tester.getRect(_delete);
          final cancel = tester.getRect(
            find.descendant(
              of: find.byType(Dialog),
              matching: find.widgetWithText(OutlinedButton, 'ยกเลิก'),
            ),
          );
          final save = tester.getRect(find.byKey(const Key('product-save')));
          // The dialog's card (Dialog itself spans its inset padding too).
          final dialog = tester.getRect(
            find
                .descendant(
                  of: find.byType(Dialog),
                  matching: find.byType(Material),
                )
                .first,
          );
          expect(del.left - dialog.left, lessThanOrEqualTo(32),
              reason: 'ลบ $del at the left edge of $dialog');
          // Same line, with a clear gap before ยกเลิก.
          expect((del.center.dy - cancel.center.dy).abs(), lessThan(4));
          expect(cancel.left - del.right, greaterThanOrEqualTo(24),
              reason: 'ลบ $del, ยกเลิก $cancel');
          expect(save.left, greaterThan(cancel.left));
          expect(save.right, lessThanOrEqualTo(dialog.right));
          await db.close();
        });
      });
    }

    testWidgets('not on the Add dialog', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      await tester.runAsync(() async {
        await _pump(tester, db);
        await _openAdd(tester);
        expect(_delete, findsNothing);
        await db.close();
      });
    });
  });
}
