// วางข้อมูลจาก AI on the Add-product form (owner request 2026-11-30): the
// owner pastes a "#SRI-PRODUCT v1" answer and only the empty fields fill.

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/products_repository.dart';
import 'package:srisurart_pos/data/sync/sync_facade.dart';
import 'package:srisurart_pos/presentation/blocs/cart_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/pending_quote_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/ui_zoom_cubit.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/screens/products_screen.dart';
import 'package:srisurart_pos/presentation/widgets/ui_zoom.dart';

import 'support/fake_sync_facade.dart';
import 'support/product_form.dart';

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

Future<void> _pump(WidgetTester tester, AppDatabase db) async {
  tester.view.physicalSize = const Size(1180, 820);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MultiRepositoryProvider(
      providers: [
        ...repositoryProviders(db, useApiRepositories: false),
        RepositoryProvider<SyncFacade>.value(
          value: FakeSyncFacade(initialStatus: SyncStatus.online),
        ),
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
  await tester.tap(find.text('เพิ่มสินค้า'));
  await _settle(tester);
  expect(find.text('เพิ่มสินค้าใหม่'), findsOneWidget);
}

/// The text field next to the form label [label] (see ipad_stock_entry_test).
Finder _field(String label) {
  final labelText = find.descendant(
    of: find.byType(Dialog),
    matching: find.byWidgetPredicate((w) {
      if (w is! RichText) return false;
      final t = w.text.toPlainText();
      return t == label || t == '$label *';
    }),
  );
  final around = find.ancestor(
    of: labelText.first,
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

String _text(WidgetTester tester, String label) =>
    tester.widget<EditableText>(_field(label)).controller.text;

Future<void> _type(WidgetTester tester, String label, String text) async {
  await tester.ensureVisible(_field(label));
  await tester.enterText(_field(label), text);
  await tester.pump();
  _allowCategoryOverflow(tester);
}

final _open = find.byKey(const Key('ai-paste-open'));
final _pasteField = find.byKey(const Key('ai-paste-field'));
final _apply = find.byKey(const Key('ai-paste-apply'));
const _mark = 'จาก AI — ตรวจ';

/// Opens the sheet, pastes [text] and taps เติมข้อมูล.
Future<void> _paste(WidgetTester tester, String text) async {
  await tester.ensureVisible(_open);
  await tester.tap(_open);
  await _settle(tester);
  await tester.enterText(_pasteField, text);
  await tester.tap(_apply);
  await _settle(tester);
}

const _answer = '''
```text
#SRI-PRODUCT v1
PART_NO: 8851 234 567 890
NAME_EN: NGK Spark Plug BKR6E
NAME_TH: หัวเทียน NGK
BRAND: NGK
CATEGORY: ไฟฟ้า
COMPAT: Toyota Vios 2008-2012
CHECK: -
```''';

String? _category(WidgetTester tester) => tester
    .widget<DropdownButtonFormField<String>>(
      find.byType(DropdownButtonFormField<String>),
    )
    .initialValue;

void main() {
  setUpAll(() async {
    await initializeDateFormatting('th', null);
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  testWidgets('a paste fills the empty fields, marks them, never prices', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    await tester.runAsync(() async {
      await _pump(tester, db);
      await _paste(tester, _answer);
      expect(_pasteField, findsNothing, reason: 'the sheet closed');
      expect(_text(tester, 'รหัสสินค้า'), '8851234567890');
      expect(_text(tester, 'ชื่อ (EN)'), 'NGK Spark Plug BKR6E');
      expect(_text(tester, 'ชื่อ (TH)'), 'หัวเทียน NGK');
      expect(_text(tester, 'แบรนด์'), 'NGK');
      expect(_text(tester, 'ใช้กับรถรุ่น'), 'Toyota Vios 2008-2012');
      expect(_category(tester), 'ไฟฟ้า');
      // 5 text fields + the category.
      expect(find.text(_mark), findsNWidgets(6));
      expect(_text(tester, 'ราคาขาย ฿ (รวม VAT)'), '');
      expect(_text(tester, 'ราคาทุน ฿'), '');
      expect(_text(tester, 'สต็อก'), '0');
      expect(find.byKey(const Key('ai-paste-check')), findsNothing);
      expect(
        tester.widget<Text>(find.byKey(const Key('ai-paste-summary'))).data,
        contains('เติมจาก AI: รหัสสินค้า'),
      );

      // An edit takes that field's mark away.
      await _type(tester, 'แบรนด์', 'NGK Japan');
      expect(find.text(_mark), findsNWidgets(5));
      await db.close();
    });
  });

  testWidgets('what the owner already typed is not overwritten', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    await tester.runAsync(() async {
      await _pump(tester, db);
      await _type(tester, 'รหัสสินค้า', 'MY-CODE');
      await _type(tester, 'ชื่อ (TH)', 'หัวเทียนของร้าน');
      await _paste(tester, _answer);
      expect(_text(tester, 'รหัสสินค้า'), 'MY-CODE');
      expect(_text(tester, 'ชื่อ (TH)'), 'หัวเทียนของร้าน');
      expect(_text(tester, 'ชื่อ (EN)'), 'NGK Spark Plug BKR6E');
      final summary = tester
          .widget<Text>(find.byKey(const Key('ai-paste-summary')))
          .data!;
      expect(
        summary,
        contains('ไม่ทับช่องที่มีข้อมูลแล้ว: รหัสสินค้า, ชื่อ (TH)'),
      );
      await db.close();
    });
  });

  testWidgets('a pasted part number that exists shows the scan dup note', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    await tester.runAsync(() async {
      final cat = (await ProductsRepository(db).getCategories()).first;
      await ProductsRepository(db).add(
        ProductsCompanion.insert(
          id: '',
          partNo: 'DUP-AI-1',
          name: 'Existing',
          nameTH: 'มีแล้ว',
          category: cat,
          brand: '',
          price: 10,
          cost: 1,
          stock: 1,
          minStock: 1,
        ),
      );
      await _pump(tester, db);
      await _paste(tester, '#SRI-PRODUCT v1\nPART_NO: dup-ai-1\nNAME_EN: X');
      expect(find.byKey(const Key('product-scan-duplicate')), findsOneWidget);
      expect(
        find.byKey(const Key('product-scan-open-existing')),
        findsOneWidget,
      );
      await db.close();
    });
  });

  testWidgets('CHECK shows as a warning banner; an unknown category is not '
      'picked', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    await tester.runAsync(() async {
      await _pump(tester, db);
      final before = _category(tester);
      await _paste(
        tester,
        'NAME_EN: Wiper\nCATEGORY: ที่ปัดน้ำฝน\nCHECK: อ่านบาร์โค้ดไม่ชัด',
      );
      expect(find.byKey(const Key('ai-paste-check')), findsOneWidget);
      expect(find.text('อ่านบาร์โค้ดไม่ชัด'), findsOneWidget);
      expect(_category(tester), before);
      expect(
        tester.widget<Text>(find.byKey(const Key('ai-paste-summary'))).data,
        contains('ไม่มีประเภท "ที่ปัดน้ำฝน" ในร้าน'),
      );
      await db.close();
    });
  });

  /// One product saved with บันทึกและเพิ่มต่อ, the owner having typed brand
  /// WD-40 and picked น้ำยาอเนกประสงค์: only the brand is carried over.
  Future<void> saveNextWithCarry(WidgetTester tester, AppDatabase db) async {
    await ProductsRepository(db).addCategory('น้ำยาอเนกประสงค์');
    await _pump(tester, db);
    await completeProductForm(tester);
    await _type(tester, 'รหัสสินค้า', 'CARRY-1');
    await _type(tester, 'ชื่อ (TH)', 'สเปรย์อเนกประสงค์');
    await _type(tester, 'แบรนด์', 'WD-40');
    final dropdown = find.byType(DropdownButtonFormField<String>);
    await tester.ensureVisible(dropdown);
    await tester.tap(dropdown);
    await _settle(tester);
    await tester.tap(find.text('น้ำยาอเนกประสงค์').last);
    await _settle(tester);
    final saveNext = find.byKey(const Key('product-save-next'));
    await tester.ensureVisible(saveNext);
    await tester.tap(saveNext);
    await _settle(tester);
    expect(find.byKey(const Key('product-saved-note')), findsOneWidget);
    expect(_text(tester, 'แบรนด์'), 'WD-40');
    expect(_category(tester), isNull);
  }

  const castrol = '#SRI-PRODUCT v1\nBRAND: Castrol\nCATEGORY: น้ำมัน';

  testWidgets('after บันทึกและเพิ่มต่อ a paste replaces the carried brand '
      'and fills the category', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    await tester.runAsync(() async {
      await saveNextWithCarry(tester, db);
      await _paste(tester, castrol);
      expect(_text(tester, 'แบรนด์'), 'Castrol');
      expect(_category(tester), 'น้ำมัน');
      expect(
        tester.widget<Text>(find.byKey(const Key('ai-paste-summary'))).data,
        'เติมจาก AI: แบรนด์, ประเภทสินค้า',
      );
      await db.close();
    });
  });

  testWidgets('a paste without a brand clears the carried one, never one the '
      'owner typed', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    await tester.runAsync(() async {
      await saveNextWithCarry(tester, db);
      await _paste(tester, '#SRI-PRODUCT v1\nNAME_EN: Oil Filter\nBRAND: -');
      expect(_text(tester, 'แบรนด์'), '');
      expect(
        tester.widget<Text>(find.byKey(const Key('ai-paste-summary'))).data,
        contains('ล้างแบรนด์ของชิ้นก่อนแล้ว'),
      );
      await _type(tester, 'แบรนด์', 'Baldwin');
      await _paste(tester, '#SRI-PRODUCT v1\nNAME_EN: Oil Filter\nBRAND: -');
      expect(_text(tester, 'แบรนด์'), 'Baldwin');
      expect(
        tester.widget<Text>(find.byKey(const Key('ai-paste-summary'))).data,
        isNot(contains('ล้างแบรนด์')),
      );
      await db.close();
    });
  });

  testWidgets('after the carry-over, a brand the owner edits is kept; the '
      'category is still filled', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    await tester.runAsync(() async {
      await saveNextWithCarry(tester, db);
      await _type(tester, 'แบรนด์', 'Sonax');
      await _paste(tester, castrol);
      expect(_text(tester, 'แบรนด์'), 'Sonax');
      expect(_category(tester), 'น้ำมัน');
      final summary = tester
          .widget<Text>(find.byKey(const Key('ai-paste-summary')))
          .data!;
      expect(summary, contains('เติมจาก AI: ประเภทสินค้า'));
      expect(summary, contains('ไม่ทับช่องที่มีข้อมูลแล้ว: แบรนด์'));
      await db.close();
    });
  });

  testWidgets('คัดลอกคำสั่งสำหรับ AI copies the prompt with the shop\'s '
      'categories and says so', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.runAsync(() async {
      final cats = await ProductsRepository(db).getCategories();
      await _pump(tester, db);
      await tester.ensureVisible(_open);
      await tester.tap(_open);
      await _settle(tester);
      expect(find.byKey(const Key('ai-prompt-copied')), findsNothing);
      await tester.tap(find.byKey(const Key('ai-prompt-copy')));
      await _settle(tester);
      expect(copied, startsWith('You help a Thai auto-parts shop'));
      expect(
        copied,
        contains('CATEGORY: <exactly one of: ${cats.join(' | ')} ;'),
      );
      expect(
        find.text('คัดลอกแล้ว — วางใน Gemini Gem / ChatGPT Project'),
        findsOneWidget,
      );
      expect(_pasteField, findsOneWidget, reason: 'the sheet stays open');
      await db.close();
    });
  });

  testWidgets('an unreadable paste errors inside the sheet and keeps the '
      'text', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    await tester.runAsync(() async {
      await _pump(tester, db);
      await _paste(tester, 'just a photo of a car');
      expect(find.byKey(const Key('ai-paste-error')), findsOneWidget);
      expect(
        tester.widget<TextField>(_pasteField).controller!.text,
        'just a photo of a car',
      );

      await tester.enterText(_pasteField, '#SRI-PRODUCT v2\nNAME_EN: X');
      await tester.tap(_apply);
      await _settle(tester);
      expect(
        tester.widget<Text>(find.byKey(const Key('ai-paste-error'))).data,
        contains('ใหม่กว่า'),
      );
      expect(_pasteField, findsOneWidget);
      await db.close();
    });
  });
}
