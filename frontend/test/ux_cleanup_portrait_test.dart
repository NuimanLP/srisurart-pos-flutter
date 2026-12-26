// iPad portrait (834x1194) and dark mode, UX stage E: controls that ran off
// the edge and text that vanished on the dark page.

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:srisurart_pos/core/theme/app_theme.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/sync/sync_facade.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/screens/customers_screen.dart';
import 'package:srisurart_pos/presentation/screens/mechanics_screen.dart';

/// Content width of a screen beside the menu rail, iPad portrait.
const _portrait = Size(746, 1000);

Future<void> _pump(WidgetTester tester, Widget screen, {ThemeData? theme}) async {
  tester.view.physicalSize = _portrait;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final db = AppDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  await tester.pumpWidget(
    MultiRepositoryProvider(
      providers: repositoryProviders(
        db,
        useApiRepositories: false,
        syncFacade: const NullSyncFacade(),
      ),
      child: MaterialApp(theme: theme ?? AppTheme.light, home: screen),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('ลูกค้า: แก้ไข and ลบ are on screen in portrait', (tester) async {
    await _pump(tester, const CustomersScreen());
    for (final label in ['แก้ไข', 'ลบ']) {
      expect(find.text(label), findsNWidgets(3));
      for (final e in find.text(label).evaluate()) {
        final box = e.renderObject! as RenderBox;
        final right = box.localToGlobal(box.size.topRight(Offset.zero)).dx;
        expect(right, lessThanOrEqualTo(_portrait.width), reason: label);
      }
    }
  });

  testWidgets('ช่าง: a phone number stays on one line in portrait', (
    tester,
  ) async {
    await _pump(tester, const MechanicsScreen());
    final phone = find.text('081-555-1111');
    expect(phone, findsOneWidget);
    expect(tester.getSize(phone).height, lessThan(26));
  });
}
