// AppShell — the persistent topbar + nav frame around every routed screen.
//
// Ports the POS.html shell: a navy topbar with a 3px orange bottom border
// (shop name on the left, who is signed in + date on the right; the theme
// toggle moved to ตั้งค่า → ธีม on 2026-11-30), plus the menu: five places and
// ตั้งค่า apart at the bottom (UX stage D, place_nav.dart). NavigationRail on
// wide (>=760px); a Drawer on narrow.
// The router passes the active child via the `child` parameter (ShellRoute).
// The active route is highlighted via GoRouterState.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../core/router/app_router.dart';
import '../../core/theme/app_breakpoints.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tones.dart';
import '../../data/repositories/settings_repository.dart';
import '../../data/sync/sync_facade.dart';
import '../blocs/auth_cubit.dart';
import '../blocs/review_count_cubit.dart';
import 'password_changed_banner.dart';
import 'place_nav.dart';
import 'thai_format.dart';

/// The place's icon, with the owner count on the place that holds that list.
Widget _placeIcon(NavPlace place, {Color? color}) {
  final icon = Icon(place.icon, color: color);
  return place.hasOwnerReview ? OwnerCountBadge(child: icon) : icon;
}

class AppShell extends StatefulWidget {
  final Widget child;
  const AppShell({super.key, required this.child});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  bool? _inOwnerPlace;

  /// The switcher moves between the top bar and its strip as the keyboard opens
  /// and closes; the key keeps its scroll position and a tap in progress.
  final _switcherKey = GlobalKey();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final location = GoRouterState.of(context).uri.path;
    final now = navPlaces.any((p) => p.hasOwnerReview && p.contains(location));
    final before = _inOwnerPlace;
    _inOwnerPlace = now;
    // The shell is built once per sign-in, so null is app open / login.
    if (before == null || (now && !before)) {
      _refreshReviewCount(newSession: before == null);
    }
  }

  /// The รอตรวจ part of the menu's owner count.
  void _refreshReviewCount({required bool newSession}) {
    try {
      // The Drift build never signs in and has no server to ask.
      if (context.read<AuthCubit>().state is! Authenticated) return;
      unawaited(
        context.read<ReviewCountCubit>().refresh(newSession: newSession),
      );
    } on ProviderNotFoundException {
      // Screen tests.
    }
  }

  @override
  Widget build(BuildContext context) {
    final location = GoRouterState.of(context).uri.path;
    // Null on ตั้งค่า and on a route outside the menu (`/devices`, #465b).
    final place = navPlaces.where((p) => p.contains(location)).firstOrNull;
    final size = MediaQuery.sizeOf(context);
    // Persistent NavigationRail from tablet width up; Drawer below. Lowered
    // from 1000 to AppBreakpoints.rail (760) so iPad portrait gets the Rail.
    final wide = size.width >= AppBreakpoints.rail;

    // A laptop at 2x-3x zoom is ~320-384 px tall, and an on-screen keyboard
    // takes half an iPad: there the switcher takes the shop name's room in the
    // top bar instead of a strip of its own.
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    final inTopBar = place != null && (size.height < 480 || keyboardOpen);
    final switcher = place == null
        ? null
        : PlaceSwitcher(
            key: _switcherKey,
            place: place,
            location: location,
            onNavy: inTopBar,
          );
    final content = Column(
      children: [
        if (switcher != null && !inTopBar) _SwitcherStrip(child: switcher),
        // Its own semantics boundary: a page's modal barrier hides everything
        // painted before it from a screen reader, which was the whole menu.
        Expanded(child: Semantics(container: true, child: widget.child)),
      ],
    );
    final topBar = _TopBar(
      showMenu: !wide,
      switcher: inTopBar ? switcher : null,
    );

    if (wide) {
      return Scaffold(
        body: Column(
          children: [
            topBar,
            const SyncAlertBanner(),
            const PasswordChangedBanner(),
            Expanded(
              child: Row(
                children: [
                  _Rail(location: location),
                  const VerticalDivider(width: 1),
                  Expanded(child: content),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Scaffold(
      drawer: _NavDrawer(location: location),
      body: Column(
        children: [
          topBar,
          const SyncAlertBanner(),
          const PasswordChangedBanner(),
          Expanded(child: content),
        ],
      ),
    );
  }
}

class _SwitcherStrip extends StatelessWidget {
  final Widget child;
  const _SwitcherStrip({required this.child});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // Material, not a Container colour: the buttons' ink draws on it.
    return Material(
      color: theme.colorScheme.surface,
      child: Container(
        width: double.infinity,
        alignment: Alignment.centerLeft,
        height: 49,
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: theme.dividerColor)),
        ),
        child: child,
      ),
    );
  }
}

class _Rail extends StatelessWidget {
  final String location;
  const _Rail({required this.location});

  static const _width = 88.0;
  static final _indicator = AppColors.orange.withValues(alpha: 0.22);

  // From the theme: NavigationRail uses the style as it is, and one without
  // the bundled Thai font waits for a fallback from the network.
  static TextStyle _labelStyle(BuildContext context, bool selected) =>
      Theme.of(context).textTheme.labelMedium!.copyWith(
        color: selected ? AppColors.orange : AppColors.gray300,
        fontSize: 14,
        fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
      );

  @override
  Widget build(BuildContext context) {
    final selected = navPlaces.indexWhere((p) => p.contains(location));
    // The five places and ตั้งค่า fit both iPad orientations. `scrollable` is
    // for a much shorter window (#465a): the places scroll, ตั้งค่า stays.
    return NavigationRail(
      selectedIndex: selected < 0 ? null : selected,
      labelType: NavigationRailLabelType.all,
      minWidth: _width,
      scrollable: true,
      backgroundColor: AppColors.navyDeep,
      // Brand-tinted pill behind the current page's icon (the seeded M3
      // default was a pale pill that clashed with the navy rail).
      indicatorColor: _indicator,
      selectedIconTheme: const IconThemeData(color: AppColors.orange),
      selectedLabelTextStyle: _labelStyle(context, true),
      unselectedIconTheme: const IconThemeData(color: AppColors.gray300),
      unselectedLabelTextStyle: _labelStyle(context, false),
      onDestinationSelected: (i) => openPlace(context, navPlaces[i], location),
      destinations: [
        for (final p in navPlaces)
          NavigationRailDestination(
            icon: _placeIcon(p),
            label: Text(p.label),
            padding: const EdgeInsets.symmetric(vertical: 4),
          ),
      ],
      trailingAtBottom: true,
      trailing: _settings(context),
    );
  }

  Widget _settings(BuildContext context) {
    final selected = navSettings.contains(location);
    return Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        onTap: () => openPlace(context, navSettings, location),
        child: SizedBox(
          width: _width,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Column(
              children: [
                Container(
                  width: 56,
                  height: 32,
                  decoration: BoxDecoration(
                    color: selected ? _indicator : null,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Icon(
                    navSettings.icon,
                    color: selected ? AppColors.orange : AppColors.gray300,
                  ),
                ),
                const SizedBox(height: 4),
                Text(navSettings.label, style: _labelStyle(context, selected)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _NavDrawer extends StatelessWidget {
  final String location;
  const _NavDrawer({required this.location});

  @override
  Widget build(BuildContext context) {
    return Drawer(
      backgroundColor: AppColors.navyDeep,
      child: SafeArea(
        child: ListView(
          children: [
            // Compact brand strip (was a ~160 px DrawerHeader): under 2x–3x
            // zoom the menu items, not the header, should fill the drawer.
            Container(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 14),
              margin: const EdgeInsets.only(bottom: 8),
              decoration: const BoxDecoration(
                border: Border(
                  bottom: BorderSide(color: AppColors.orange, width: 3),
                ),
              ),
              child: const Text(
                'Srisurart POS',
                style: TextStyle(
                  color: AppColors.white,
                  fontWeight: FontWeight.w800,
                  fontSize: 22,
                ),
              ),
            ),
            for (final p in navPlaces) _tile(context, p),
            const Divider(color: Colors.white24, indent: 16, endIndent: 16),
            _tile(context, navSettings),
          ],
        ),
      ),
    );
  }

  Widget _tile(BuildContext context, NavPlace place) {
    final selected = place.contains(location);
    final color = selected ? AppColors.orange : AppColors.gray300;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      child: ListTile(
        // Current page = orange text + a tinted, rounded tile, so it
        // stands out at a glance; hover/press tinted for the navy.
        minTileHeight: 52,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        selectedTileColor: AppColors.orange.withValues(alpha: 0.16),
        hoverColor: AppColors.white.withValues(alpha: 0.06),
        focusColor: AppColors.white.withValues(alpha: 0.12),
        splashColor: AppColors.orange.withValues(alpha: 0.2),
        leading: _placeIcon(place, color: color),
        title: Text(
          place.label,
          style: TextStyle(
            color: color,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
          ),
        ),
        selected: selected,
        onTap: () {
          Navigator.pop(context);
          openPlace(context, place, location);
        },
      ),
    );
  }
}

class _TopBar extends StatefulWidget {
  final bool showMenu;

  /// Shown instead of the shop name where little height is left.
  final Widget? switcher;
  const _TopBar({required this.showMenu, this.switcher});

  @override
  State<_TopBar> createState() => _TopBarState();
}

/// Who is signed in, for the header: the display name, else the username.
/// Null when nobody is (the Drift build never signs in), so the header keeps
/// the settings' cashier name, else "Cashier".
String? _signedInName(BuildContext context) {
  AuthState? state;
  try {
    state = context.watch<AuthCubit>().state;
  } on ProviderNotFoundException {
    return null; // no AuthCubit above (screen tests)
  }
  if (state is! Authenticated) return null;
  final display = state.user.displayName?.trim() ?? '';
  return display.isNotEmpty ? display : state.user.username;
}

class _TopBarState extends State<_TopBar> {
  late DateTime _now;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _now = DateTime.now();
    // Live clock. Tick every second but only rebuild when the displayed
    // minute (or day) actually changes, so we don't rebuild the topbar's
    // StreamBuilders 60×/minute just to show HH:mm.
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      final next = DateTime.now();
      if (next.minute != _now.minute || next.day != _now.day) {
        setState(() => _now = next);
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.read<SettingsRepository>().watchSettings();
    final now = _now;

    final topPadding = MediaQuery.of(context).padding.top;
    // Phone width (or a phone-sized logical screen under whole-screen zoom):
    // the fixed-width right cluster used to overflow the row at 390 px. Slim
    // it down there — the SyncAlertBanner right below still spells out an
    // offline / needs-owner state in full.
    final narrow = MediaQuery.sizeOf(context).width < AppBreakpoints.compact;

    return Container(
      key: const Key('app-shell-top-bar'),
      constraints: BoxConstraints(minHeight: 56 + topPadding),
      decoration: const BoxDecoration(
        color: AppColors.navyDeep,
        border: Border(bottom: BorderSide(color: AppColors.orange, width: 3)),
      ),
      padding: EdgeInsets.only(top: topPadding, left: 16, right: 16),
      child: Row(
        children: [
          if (widget.showMenu)
            Builder(
              builder: (ctx) => IconButton(
                icon: const Icon(Icons.menu, color: AppColors.white),
                onPressed: () => Scaffold.of(ctx).openDrawer(),
              ),
            ),
          Expanded(
            child: widget.switcher ?? StreamBuilder(
              stream: settings,
              builder: (context, snap) {
                final shopName = snap.data?.shopName ?? 'Srisurart';
                final shopEN = snap.data?.shopNameEN;
                return Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      shopName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.white,
                        fontWeight: FontWeight.w800,
                        fontSize: 18,
                        letterSpacing: 0.04,
                      ),
                    ),
                    if (shopEN != null && shopEN.isNotEmpty)
                      Text(
                        shopEN,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AppColors.steelBlue,
                          fontSize: 11,
                          letterSpacing: 0.06,
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
          const SizedBox(width: 8),
          SyncStatusIndicator(
            compact: narrow,
            crowded: MediaQuery.sizeOf(context).width < AppBreakpoints.expanded,
          ),
          // Dark mode lives in ตั้งค่า → ธีม now (owner 2026-11-30).
          SizedBox(width: narrow ? 0 : 8),
          // Fixed-size (NOT Flexible): a Flexible here would share the Row's
          // free space 50/50 with the Expanded shop name and float the cluster
          // to the topbar's centre. As a plain ConstrainedBox the Expanded shop
          // name absorbs all the slack and this stays pinned to the right edge;
          // maxWidth + ellipsis still keep a long cashier name from overflowing.
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: narrow ? 112 : 220),
            child: StreamBuilder(
              stream: settings,
              builder: (context, snap) {
                final cashier = _signedInName(context) ?? snap.data?.cashierName;
                final fullDate = '${DateFormat('EEE', 'th').format(now)} '
                    '${thaiDate(now)} · ${thaiTime(now)}';
                const dateStyle = TextStyle(
                  color: Colors.white70,
                  fontSize: 12,
                );
                return Container(
                  padding: const EdgeInsets.only(left: 12),
                  decoration: const BoxDecoration(
                    border: Border(left: BorderSide(color: Colors.white24)),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        (cashier == null || cashier.isEmpty)
                            ? 'Cashier'
                            : cashier,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AppColors.white,
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                        ),
                      ),
                      if (narrow)
                        // Phone bar shows the time only; the full day + date
                        // stays one long-press / hover away, and is what a
                        // screen reader announces.
                        Tooltip(
                          message: fullDate,
                          child: Text(
                            thaiTime(now),
                            semanticsLabel: fullDate,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: dateStyle,
                          ),
                        )
                      else
                        Text(
                          fullDate,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: dateStyle,
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Status pill / indicator for POS connection and sync status.
///
/// Implements Slice 19 (#195 FE) per docs/Backend_design/02_API_SCREENS.md §8.1.1:
/// - [SyncStatus.online] -> 'ออนไลน์'
/// - [SyncStatus.degraded] -> 'ออฟไลน์ (ขายสำรอง)'
/// - [SyncStatus.syncing] -> 'กำลังส่งข้อมูล...'
/// - If [SyncFacade.needsOwner] is non-empty, displays a 'รอตรวจสอบ ($count)' badge.
class SyncStatusIndicator extends StatelessWidget {
  const SyncStatusIndicator({
    super.key,
    this.compact = false,
    this.crowded = false,
  });

  /// Icon (+ count) only, the full label in a tooltip — for a phone-width
  /// topbar where the worded pill would overflow the row.
  final bool compact;

  /// A mid-width bar (tablet / zoomed laptop): when the owner badge is also
  /// shown, the worded offline/sending pill drops to icon + count so both fit
  /// (the banner below the bar still words the state). The badge keeps its
  /// words — it is the one the counter acts on.
  final bool crowded;

  @override
  Widget build(BuildContext context) {
    SyncFacade? syncFacade;
    try {
      syncFacade = context.read<SyncFacade>();
    } catch (_) {
      syncFacade = null;
    }

    if (syncFacade == null) {
      return const SizedBox.shrink();
    }

    return StreamBuilder<SyncStatus>(
      stream: syncFacade.status,
      initialData: SyncStatus.online,
      builder: (context, statusSnap) {
        final status = statusSnap.data ?? SyncStatus.online;
        return StreamBuilder<int>(
          stream: syncFacade!.outboxRemaining,
          initialData: 0,
          builder: (context, remainingSnap) {
            final remaining = remainingSnap.data ?? 0;
            return StreamBuilder<List<OutboxOpView>>(
              stream: syncFacade!.needsOwner,
              initialData: const [],
              builder: (context, ownerSnap) {
                final needsOwnerList = ownerSnap.data ?? const [];
                final needsOwnerCount = needsOwnerList.length;

                return Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _buildStatusPill(
                      context,
                      status,
                      remaining,
                      iconOnly: compact ||
                          (crowded &&
                              needsOwnerCount > 0 &&
                              status != SyncStatus.online),
                    ),
                    if (needsOwnerCount > 0) ...[
                      SizedBox(width: compact ? 2 : 8),
                      _buildNeedsOwnerBadge(context, needsOwnerCount),
                    ],
                  ],
                );
              },
            );
          },
        );
      },
    );
  }

  Widget _buildStatusPill(
      BuildContext context, SyncStatus status, int remaining,
      {bool iconOnly = false}) {
    final Color bg;
    final Color border;
    final Color fg;
    final IconData icon;
    final String label;
    bool isSpinning = false;

    switch (status) {
      case SyncStatus.online:
        bg = AppColors.successLight.withValues(alpha: 0.15);
        border = AppColors.successLight.withValues(alpha: 0.4);
        // The top bar is navy in both themes.
        fg = AppTones.dark.success;
        icon = Icons.cloud_done;
        label = 'ออนไลน์';
        break;
      case SyncStatus.degraded:
        bg = AppColors.warning.withValues(alpha: 0.15);
        border = AppColors.warning.withValues(alpha: 0.4);
        fg = AppTones.dark.warning;
        icon = Icons.cloud_off;
        label = remaining > 0
            ? 'ออฟไลน์ (ขายสำรอง) · ค้าง $remaining'
            : 'ออฟไลน์ (ขายสำรอง)';
        break;
      case SyncStatus.syncing:
        bg = AppColors.steelBlue.withValues(alpha: 0.15);
        border = AppColors.steelBlue.withValues(alpha: 0.4);
        fg = AppTones.dark.muted;
        icon = Icons.sync;
        isSpinning = true;
        label = remaining > 0
            ? 'กำลังส่งข้อมูล... ($remaining)'
            : 'กำลังส่งข้อมูล...';
        break;
    }

    if (iconOnly) {
      // Same colours and icon, no words: the label moves to the tooltip and
      // the screen-reader label. A pending count stays visible.
      return Tooltip(
        message: label,
        child: Semantics(
          label: label,
          excludeSemantics: true,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: border),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isSpinning)
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      valueColor: AlwaysStoppedAnimation<Color>(fg),
                    ),
                  )
                else
                  Icon(icon, size: 16, color: fg),
                if (remaining > 0 && status != SyncStatus.online) ...[
                  const SizedBox(width: 4),
                  Text(
                    '$remaining',
                    style: TextStyle(
                      color: fg,
                      fontWeight: FontWeight.w700,
                      fontSize: 12,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isSpinning)
            SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                valueColor: AlwaysStoppedAnimation<Color>(fg),
              ),
            )
          else
            Icon(icon, size: 14, color: fg),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              color: fg,
              fontWeight: FontWeight.w700,
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNeedsOwnerBadge(BuildContext context, int count) {
    final label = 'รอตรวจสอบ ($count)';
    // The pill itself is ~22 px tall; the InkWell's box gives the finger a
    // 40 px target around it (the topbar is 56 px, so it still fits).
    final badge = InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: () => context.go(AppRoutes.ownerReview),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 40, minWidth: 40),
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 7 : 10,
              vertical: compact ? 5 : 4,
            ),
            decoration: BoxDecoration(
              color: AppColors.error.withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: AppColors.errorTextOnDark.withValues(alpha: 0.6),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Light red: the plain error red on the navy bar was ~2:1.
                const Icon(
                  Icons.assignment_late_outlined,
                  size: 14,
                  color: AppColors.errorTextOnDark,
                ),
                const SizedBox(width: 4),
                Text(
                  compact ? '$count' : label,
                  semanticsLabel: label,
                  style: const TextStyle(
                    color: AppColors.errorTextOnDark,
                    fontWeight: FontWeight.w700,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return compact ? Tooltip(message: label, child: badge) : badge;
  }
}

/// Alert banner displayed directly below the top bar when the POS is degraded
/// or when there are outbox ops or review items requiring owner attention.
class SyncAlertBanner extends StatelessWidget {
  const SyncAlertBanner({super.key});

  @override
  Widget build(BuildContext context) {
    SyncFacade? syncFacade;
    try {
      syncFacade = context.read<SyncFacade>();
    } catch (_) {
      syncFacade = null;
    }

    if (syncFacade == null) {
      return const SizedBox.shrink();
    }

    return StreamBuilder<SyncStatus>(
      stream: syncFacade.status,
      initialData: SyncStatus.online,
      builder: (context, statusSnap) {
        final status = statusSnap.data ?? SyncStatus.online;
        return StreamBuilder<List<OutboxOpView>>(
          stream: syncFacade!.needsOwner,
          initialData: const [],
          builder: (context, ownerSnap) {
            final needsOwnerList = ownerSnap.data ?? const [];
            final needsOwnerCount = needsOwnerList.length;

            final isDegraded = status == SyncStatus.degraded;
            final hasNeedsOwner = needsOwnerCount > 0;

            if (!isDegraded && !hasNeedsOwner) {
              return const SizedBox.shrink();
            }

            final isDark = Theme.of(context).brightness == Brightness.dark;
            final degradedBg =
                isDark ? AppColors.warningBannerDark : AppColors.warningBanner;
            final degradedFg =
                isDark ? AppColors.warningTextOnDark : AppColors.warningText;
            final ownerBg =
                isDark ? AppColors.errorBannerDark : AppColors.errorBanner;
            final ownerFg =
                isDark ? AppColors.errorTextOnDark : AppColors.errorText;

            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isDegraded)
                  Container(
                    width: double.infinity,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                    color: degradedBg,
                    child: Row(
                      children: [
                        Icon(Icons.wifi_off, size: 18, color: degradedFg),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'ออฟไลน์ (ขายสำรอง) — ระบบจะบันทึกรายการขายในเครื่อง และส่งข้อมูลไปยังเซิร์ฟเวอร์โดยอัตโนมัติเมื่อเชื่อมต่ออินเทอร์เน็ต',
                            style: TextStyle(
                              color: degradedFg,
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                if (hasNeedsOwner)
                  Material(
                    color: ownerBg,
                    child: InkWell(
                      onTap: () => context.go(AppRoutes.ownerReview),
                      child: Container(
                        width: double.infinity,
                        // The whole strip is the tap target: keep it finger-high.
                        constraints: const BoxConstraints(minHeight: 48),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 6),
                        child: Row(
                          children: [
                            Icon(Icons.report_problem_outlined,
                                size: 18, color: ownerFg),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'มีรายการรอเจ้าของร้านตรวจสอบ ($needsOwnerCount รายการ) — กดที่นี่เพื่อเข้าหน้าตรวจรายการ',
                                style: TextStyle(
                                  color: ownerFg,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            Text(
                              'ดูรายการ ›',
                              style: TextStyle(
                                color: ownerFg,
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }
}
