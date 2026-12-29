// The one row of controls at the top of a page: the place's switcher, the
// page's search box, its actions (PageControls), and the square buttons in it
// (PageChip).

import 'package:flutter/material.dart';

import '../../core/theme/app_breakpoints.dart';
import '../../core/theme/app_colors.dart';
import 'place_nav.dart';

enum ChipTone { plain, low, out }

/// A 48 px button on the page: a filter, a screen of the place, a menu.
/// Navy when [selected], else white; [tone] is for the low and out-of-stock
/// filters only. Without [onTap] and not selected it is off: grey.
///
///   PageChip(selected: _all, onTap: _showAll, child: Text('ทั้งหมด 1,248'))
///   PageChip(onTap: _menu, trailing: Icons.expand_more, child: Text('งานสต็อก'))
class PageChip extends StatelessWidget {
  const PageChip({
    super.key,
    this.selected = false,
    this.tone = ChipTone.plain,
    this.onNavy = false,
    this.trailing,
    required this.onTap,
    required this.child,
  });

  final bool selected;
  final ChipTone tone;

  /// On the phone's navy bar: the selected one is white, the others bare.
  final bool onNavy;
  final IconData? trailing;
  final VoidCallback? onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final (Color? fill, Color ink) = onNavy
        ? (selected
              ? (AppColors.white, AppColors.navy)
              : (null, AppColors.gray300))
        : selected
        ? (scheme.primary, scheme.onPrimary)
        : switch (tone) {
            ChipTone.plain => (
              scheme.surface,
              onTap == null ? scheme.outline : scheme.onSurface,
            ),
            ChipTone.low => (AppColors.low, AppColors.onLow),
            ChipTone.out => (
              scheme.surface,
              dark ? AppColors.errorTextOnDark : AppColors.errorText,
            ),
          };
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: fill ?? Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 15),
              child: DefaultTextStyle.merge(
                style: TextStyle(
                  color: ink,
                  fontSize: 17,
                  height: 1.35,
                  fontWeight: FontWeight.w600,
                ),
                child: IconTheme.merge(
                  data: IconThemeData(color: ink, size: 20),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      child,
                      if (trailing != null) ...[
                        const SizedBox(width: 5),
                        Icon(trailing),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// [PlaceNav] (where the place has one), [search] and [actions] in one row
/// from about 900 px; narrower, the switcher gets its own row, and on a phone
/// the actions too. A page that uses it sets `ownControls` on its `NavScreen`,
/// or the shell would draw the switcher as well.
///
///   PageControls(search: SearchField(…), actions: [AppButton(…)])
class PageControls extends StatelessWidget {
  const PageControls({super.key, this.search, this.actions = const []});

  final Widget? search;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    // Narrow windows: the shell draws the switcher (it goes into the top bar
    // while the keyboard is open).
    final nav = MediaQuery.sizeOf(context).width >= AppBreakpoints.rail
        ? PlaceNav.maybeOf(context)
        : null;
    Widget row(List<Widget> children) => Row(spacing: 10, children: children);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
      child: LayoutBuilder(
        builder: (context, box) {
          final width =
              box.maxWidth / MediaQuery.textScalerOf(context).scale(1);
          if (width >= 900) {
            return row([
              if (search != null) ...[
                ?nav,
                Expanded(child: search!),
              ] else
                // Bounded, so that the switcher scrolls rather than overflow.
                Expanded(
                  child: Align(alignment: Alignment.centerLeft, child: nav),
                ),
              ...actions,
            ]);
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 10,
            children: [
              ?nav,
              if (width >= AppBreakpoints.compact && search != null)
                row([Expanded(child: search!), ...actions])
              else ...[
                ?search,
                if (actions.isNotEmpty)
                  Wrap(spacing: 10, runSpacing: 10, children: actions),
              ],
            ],
          );
        },
      ),
    );
  }
}
