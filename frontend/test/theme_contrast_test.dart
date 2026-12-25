// UX overhaul stage C: every shared text colour reaches WCAG AA (4.5:1) on
// every surface of its own theme, light and dark; shared text is at least
// 13 px and shared buttons at least 48 px tall.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:srisurart_pos/core/theme/app_colors.dart';
import 'package:srisurart_pos/core/theme/app_theme.dart';
import 'package:srisurart_pos/core/theme/app_tones.dart';
import 'package:srisurart_pos/presentation/widgets/app_button.dart';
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
          'accent': tones.accent,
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
        _expectAA('danger button', AppColors.white, AppColors.error);
      });

      test('orange is the next step only', () {
        final filled = theme.filledButtonTheme.style!;
        expect(filled.backgroundColor!.resolve({}), AppColors.action);
        expect(s.primary, isNot(anyOf(AppColors.orange, AppColors.action)));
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
                      IconButton(
                        onPressed: () {},
                        icon: const Icon(Icons.add),
                      ),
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
