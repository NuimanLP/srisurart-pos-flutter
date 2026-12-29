// AppButton — brand button with primary / secondary / danger variants.
//
// Orange primary: the main button, one per screen. Quiet grey secondary for
// every other action, red danger. Pass [icon] for a leading icon and [busy] to
// show a spinner + disable while an async action runs.

import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tones.dart';

enum AppButtonVariant { primary, secondary, danger }

class AppButton extends StatelessWidget {
  final String label;
  final VoidCallback? onPressed;
  final AppButtonVariant variant;
  final IconData? icon;
  final bool busy;
  final bool fullWidth;

  /// 64 px high with a large label: the page's one next step.
  final bool big;

  const AppButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.variant = AppButtonVariant.primary,
    this.icon,
    this.busy = false,
    this.fullWidth = false,
    this.big = false,
  });

  const AppButton.secondary({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.busy = false,
    this.fullWidth = false,
  }) : variant = AppButtonVariant.secondary,
       big = false;

  const AppButton.danger({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.busy = false,
    this.fullWidth = false,
  }) : variant = AppButtonVariant.danger,
       big = false;

  /// A comfortable touch target (≥ 48 dp tall) whatever the label length.
  static const Size _minSize = Size(64, 48);

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null && !busy;
    final scheme = Theme.of(context).colorScheme;
    // Label always single-line + ellipsis so a long Thai label (or an enlarged
    // text scale) shrinks gracefully instead of overflowing the button / its
    // enclosing Row.
    final labelText = Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.center,
    );
    // Busy spinner takes the disabled label's colour (secondary keeps its own:
    // it has no fill).
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final spinnerColor =
        variant != AppButtonVariant.secondary
            ? AppTones.of(context).muted
            : isDark
            ? AppColors.white
            : AppColors.navy;
    final child = busy
        ? SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: spinnerColor,
            ),
          )
        : (icon != null
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 18),
                    const SizedBox(width: 8),
                    Flexible(child: labelText),
                  ],
                )
              : labelText);

    final Widget button;
    switch (variant) {
      case AppButtonVariant.primary:
        // Colours (and every disabled one) come from the theme.
        button = FilledButton(
          onPressed: enabled ? onPressed : null,
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
            minimumSize: big ? const Size(64, 64) : _minSize,
            textStyle: big
                ? const TextStyle(
                    fontFamily: 'Sarabun',
                    fontSize: 21,
                    fontWeight: FontWeight.w700,
                  )
                : null,
          ),
          child: child,
        );
        break;
      case AppButtonVariant.secondary:
        final secondaryFg = isDark
            ? AppColors.white
            : AppColors.navy;
        button = OutlinedButton(
          onPressed: enabled ? onPressed : null,
          style: OutlinedButton.styleFrom(
            foregroundColor: secondaryFg,
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
            minimumSize: _minSize,
          ),
          child: child,
        );
        break;
      case AppButtonVariant.danger:
        button = FilledButton(
          onPressed: enabled ? onPressed : null,
          style: FilledButton.styleFrom(
            backgroundColor: scheme.error,
            foregroundColor: scheme.onError,
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
            minimumSize: _minSize,
          ),
          child: child,
        );
        break;
    }

    return fullWidth ? SizedBox(width: double.infinity, child: button) : button;
  }
}
