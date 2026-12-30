// UX overhaul stage C: every shared text colour reaches WCAG AA (4.5:1) on
// every surface of its own theme, light and dark; shared text is at least
// 13 px and shared buttons at least 48 px tall.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:srisurart_pos/core/theme/app_colors.dart';
import 'package:srisurart_pos/core/theme/app_theme.dart';
import 'package:srisurart_pos/core/theme/app_tones.dart';
import 'package:srisurart_pos/presentation/widgets/app_button.dart';
import 'package:srisurart_pos/presentation/widgets/confirm_dialog.dart';
import 'package:srisurart_pos/presentation/widgets/place_nav.dart';
import 'package:srisurart_pos/presentation/widgets/status_chip.dart';

double _contrast(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  return x > y ? (x + .05) / (y + .05) : (y + .05) / (x + .05);
}

void _expectAA(String what, Color fg, Color bg) => expect(
  _contrast(fg, bg),
  greaterThanOrEqualTo(4.5),
  reason: '$what: $fg on $bg',
);

void main() {
  for (final (name, theme, tones) in [
    ('light', AppTheme.light, AppTones.light),
    ('dark', AppTheme.dark, AppTones.dark),
  ]) {
    final s = theme.colorScheme;
    group(name, () {
      test('text and tones on every surface', () {
        final surfaces = {
          'page': theme.scaffoldBackgroundColor,
          'surface': s.surface,
          'containerLowest': s.surfaceContainerLowest,
          'containerLow': s.surfaceContainerLow,
          'container': s.surfaceContainer,
          'containerHigh': s.surfaceContainerHigh,
          'containerHighest': s.surfaceContainerHighest,
        };
        final texts = {
          'onSurface': s.onSurface,
          'onSurfaceVariant': s.onSurfaceVariant,
          'primary': s.primary,
          'secondary': s.secondary,
          'error': s.error,
          'muted': tones.muted,
          'success': tones.success,
          'warning': tones.warning,
          'danger': tones.danger,
        };
        for (final bg in surfaces.entries) {
          for (final fg in texts.entries) {
            _expectAA('${fg.key} / ${bg.key}', fg.value, bg.value);
          }
        }
      });

      test('text on filled colours', () {
        _expectAA('low stock', AppColors.onLow, AppColors.low);
        _expectAA('out of stock', AppColors.white, AppColors.error);
        _expectAA('rail', AppColors.gray300, AppColors.navyDeep);
        _expectAA('onPrimary', s.onPrimary, s.primary);
        _expectAA('onSecondary', s.onSecondary, s.secondary);
        _expectAA('onError', s.onError, s.error);
        final filled = theme.filledButtonTheme.style!;
        for (final states in [
          <WidgetState>{},
          {WidgetState.disabled},
        ]) {
          _expectAA(
            'filled button $states',
            filled.foregroundColor!.resolve(states)!,
            filled.backgroundColor!.resolve(states)!,
          );
        }
      });

      // Marks and icons need 3:1; only the printed label has text on one.
      test('category and place colours on every surface they lie on', () {
        final light = name == 'light';
        final places = [
          for (final p in [...navPlaces, navSettings]) p.hue,
        ];
        expect({for (final h in places) h.deep}, hasLength(places.length));
        expect({for (final h in places) h.bright}, hasLength(places.length));
        for (final hue in places) {
          // The rail is navy in both themes, its selected tile white.
          for (final (mark, back) in [
            (hue.beside(AppColors.gray300), AppColors.navyDeep),
            (hue.beside(AppColors.navy), AppColors.white),
          ]) {
            expect(_contrast(mark, back), greaterThanOrEqualTo(4.5));
          }
        }
        // Orange, yellow and red mean something else.
        for (final hue in [...places, ...AppColors.catPalette]) {
          final c = HSVColor.fromColor(hue.deep);
          expect(
            c.saturation < 0.45 || (c.hue > 70 && c.hue < 325),
            isTrue,
            reason: '${hue.deep}',
          );
        }
        final surfaces = {
          'page': theme.scaffoldBackgroundColor,
          'sheet': s.surface,
          'quiet block': Color.alphaBlend(tones.quiet, s.surface),
          'containerHighest': s.surfaceContainerHighest,
        };
        for (final hue in [...places, ...AppColors.catPalette]) {
          final mark = hue.beside(s.onSurface);
          expect(mark, light ? hue.deep : hue.bright);
          for (final b in surfaces.entries) {
            expect(
              _contrast(mark, b.value),
              greaterThanOrEqualTo(3),
              reason: '$mark on ${b.key}',
            );
          }
          // A selected chip.
          expect(
            _contrast(hue.beside(s.onPrimary), s.primary),
            greaterThanOrEqualTo(3),
          );
          _expectAA('printed label', AppColors.white, hue.deep);
        }
      });

      test('orange is the next step only', () {
        final filled = theme.filledButtonTheme.style!;
        final fill = filled.backgroundColor!.resolve({})!;
        expect(HSVColor.fromColor(fill).hue, inInclusiveRange(15, 25));
        for (final c in [s.primary, s.secondary, s.secondaryContainer]) {
          expect(HSVColor.fromColor(c).hue, greaterThan(180));
        }
      });

      test('no shared text style is under 13 px, all in Sarabun', () {
        // Sizes come from the locale's script; Thai is a "tall" one.
        final t = ThemeData.localize(theme, Typography.tall2021).textTheme;
        for (final style in [
          t.displayLarge, t.displayMedium, t.displaySmall, //
          t.headlineLarge, t.headlineMedium, t.headlineSmall,
          t.titleLarge, t.titleMedium, t.titleSmall,
          t.bodyLarge, t.bodyMedium, t.bodySmall,
          t.labelLarge, t.labelMedium, t.labelSmall,
        ]) {
          expect(style!.fontSize, greaterThanOrEqualTo(13));
          expect(style.fontFamily, 'Sarabun');
        }
      });

      // What is painted, not what the theme promises: AppButton and the
      // confirm dialog could override it.
      testWidgets('buttons: enabled stands out, disabled does not', (
        tester,
      ) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Column(
                children: [
                  AppButton(label: 'primary', onPressed: () {}),
                  AppButton.danger(label: 'danger', onPressed: () {}),
                  AppButton.secondary(label: 'secondary', onPressed: () {}),
                  FilledButton(onPressed: () {}, child: const Text('plain')),
                  const AppButton(label: 'primary off', onPressed: null),
                  const AppButton.danger(label: 'danger off', onPressed: null),
                  const FilledButton(onPressed: null, child: Text('plain off')),
                ],
              ),
            ),
          ),
        );
        (Color, Color) painted(String label) {
          final text = find.text(label);
          final fill = tester
              .widget<Material>(
                find.ancestor(of: text, matching: find.byType(Material)).first,
              )
              .color!;
          return (
            tester.renderObject<RenderParagraph>(text).text.style!.color!,
            fill,
          );
        }

        final backs = {
          'page': theme.scaffoldBackgroundColor,
          'card': s.surfaceContainerLow,
          'surface': s.surface,
          'dialog': s.surfaceContainerHigh,
        };
        for (final kind in ['primary', 'danger', 'plain']) {
          final (label, fill) = painted(kind);
          final (offLabel, offFill) = painted('$kind off');
          _expectAA(kind, label, fill);
          _expectAA('$kind off', offLabel, offFill);
          for (final b in backs.entries) {
            final on = _contrast(fill, b.value);
            expect(on, greaterThanOrEqualTo(3), reason: '$kind / ${b.key}');
            expect(
              _contrast(offFill, b.value),
              lessThan(on / 1.5),
              reason: '$kind off / ${b.key}',
            );
          }
        }
        for (final b in backs.entries) {
          _expectAA('secondary / ${b.key}', painted('secondary').$1, b.value);
        }
      });

      testWidgets('confirm dialog buttons', (tester) async {
        for (final danger in [false, true]) {
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: Builder(
                builder: (context) => TextButton(
                  onPressed: () =>
                      showConfirm(context, 'title', 'message', danger: danger),
                  child: const Text('open'),
                ),
              ),
            ),
          );
          await tester.tap(find.text('open'));
          await tester.pumpAndSettle();
          final ok = find.text('ตกลง');
          final fill = tester
              .widget<Material>(
                find.ancestor(of: ok, matching: find.byType(Material)).first,
              )
              .color!;
          _expectAA(
            'confirm danger=$danger',
            tester.renderObject<RenderParagraph>(ok).text.style!.color!,
            fill,
          );
          expect(
            _contrast(fill, s.surfaceContainerHigh),
            greaterThanOrEqualTo(3),
          );
          await tester.tap(find.text('ยกเลิก'));
          await tester.pumpAndSettle();
        }
      });

      testWidgets('selected chips and segments read and stand out', (
        tester,
      ) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Column(
                children: [
                  for (final on in [true, false])
                    ChoiceChip(
                      label: Text('chip $on'),
                      selected: on,
                      onSelected: (_) {},
                    ),
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(value: true, label: Text('seg true')),
                      ButtonSegment(value: false, label: Text('seg false')),
                    ],
                    selected: const {true},
                    onSelectionChanged: (_) {},
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Color label(String t) => tester
            .renderObject<RenderParagraph>(find.text(t))
            .text
            .style!
            .color!;
        final chip = tester
            .widgetList<Ink>(
              find.ancestor(
                of: find.text('chip true'),
                matching: find.byType(Ink),
              ),
            )
            .first;
        final chipFill = (chip.decoration! as ShapeDecoration).color!;
        final segFill = tester
            .widget<Material>(
              find
                  .ancestor(
                    of: find.text('seg true'),
                    matching: find.byType(Material),
                  )
                  .first,
            )
            .color!;
        for (final (what, fg, fill) in [
          ('chip', label('chip true'), chipFill),
          ('segment', label('seg true'), segFill),
        ]) {
          _expectAA('selected $what', fg, fill);
          expect(
            _contrast(fill, s.surface),
            greaterThanOrEqualTo(3),
            reason: '$what: $fill',
          );
        }
        for (final t in ['chip false', 'seg false']) {
          _expectAA(t, label(t), s.surface);
        }
      });

      testWidgets(
        'shared buttons are at least 48 px tall; chip label reads',
        (tester) async {
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: Scaffold(
                body: ListView(
                  children: [
                    for (final w in [
                      FilledButton(onPressed: () {}, child: const Text('ก')),
                      OutlinedButton(onPressed: () {}, child: const Text('ก')),
                      TextButton(onPressed: () {}, child: const Text('ก')),
                      ElevatedButton(onPressed: () {}, child: const Text('ก')),
                      IconButton(onPressed: () {}, icon: const Icon(Icons.add)),
                      AppButton(label: 'ก', onPressed: () {}),
                      AppButton.secondary(label: 'ก', onPressed: () {}),
                      AppButton.danger(label: 'ก', onPressed: null),
                    ])
                      Align(child: w),
                    for (final tone in StatusTone.values)
                      StatusChip('chip-${tone.name}', tone: tone),
                  ],
                ),
              ),
            ),
          );
          // The painted button, not only its padded hit area.
          final buttons = find.descendant(
            of: find.byWidgetPredicate(
              (w) => w is ButtonStyleButton || w is IconButton,
            ),
            matching: find.byType(InkWell),
          );
          expect(buttons, findsNWidgets(8));
          for (final e in buttons.evaluate()) {
            expect(e.size!.height, greaterThanOrEqualTo(48));
          }
          for (final tone in StatusTone.values) {
            final label = find.text('chip-${tone.name}');
            final style = tester.widget<Text>(label).style!;
            expect(style.fontSize, greaterThanOrEqualTo(13));
            final box = tester.widget<Container>(
              find.ancestor(of: label, matching: find.byType(Container)).first,
            );
            _expectAA(
              'chip ${tone.name}',
              style.color!,
              Color.alphaBlend(
                (box.decoration! as BoxDecoration).color!,
                s.surface,
              ),
            );
          }
        },
        variant: const TargetPlatformVariant({
          TargetPlatform.iOS,
          TargetPlatform.windows,
        }),
      );
    });
  }
}
