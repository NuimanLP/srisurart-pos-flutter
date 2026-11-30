// AppShell — the persistent topbar + nav frame around every routed screen.
//
// Ports the POS.html shell: a navy topbar with a 3px orange bottom border
// (shop name on the left, who is signed in + date on the right; the theme
// toggle moved to ตั้งค่า → ธีม on 2026-11-30), plus
// the 11-destination nav. NavigationRail on wide (>=1000px); a Drawer on narrow.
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
import '../../data/repositories/settings_repository.dart';
import '../../data/sync/sync_facade.dart';
import '../blocs/auth_cubit.dart';
import 'password_changed_banner.dart';
import 'thai_format.dart';

class _NavDest {
  final String path;
  final IconData icon;
  final String label;
  const _NavDest(this.path, this.icon, this.label);
}

// Order + Thai labels match the POS.html nav.
const List<_NavDest> _destinations = [
  _NavDest(AppRoutes.checkout, Icons.point_of_sale, 'ขายสินค้า'),
  _NavDest(AppRoutes.products, Icons.inventory_2, 'สินค้า/สต็อก'),
  _NavDest(AppRoutes.purchaseOrders, Icons.shopping_cart, 'สั่งซื้อ'),
  _NavDest(AppRoutes.vehicleSearch, Icons.directions_car, 'ค้นหารุ่น'),
  _NavDest(AppRoutes.customers, Icons.people, 'ลูกค้า'),
  _NavDest(AppRoutes.mechanics, Icons.build, 'ช่าง'),
  _NavDest(AppRoutes.returns, Icons.assignment_return, 'คืนสินค้า'),
  _NavDest(AppRoutes.quotes, Icons.description, 'ใบเสนอราคา'),
  _NavDest(AppRoutes.reports, Icons.bar_chart, 'รายงาน'),
  _NavDest(AppRoutes.settings, Icons.settings, 'ตั้งค่า'),
  _NavDest(AppRoutes.cashDrawer, Icons.account_balance_wallet, 'ลิ้นชัก'),
  _NavDest(AppRoutes.ownerReview, Icons.verified_user_outlined, 'รอเจ้าของ'),
];

class _NavIcon extends StatelessWidget {
  final _NavDest destination;
  final Color? color;

  const _NavIcon({required this.destination, this.color});

  @override
  Widget build(BuildContext context) {
    final iconWidget = Icon(destination.icon, color: color);
    if (destination.path != AppRoutes.ownerReview) {
      return iconWidget;
    }

    SyncFacade? syncFacade;
    try {
      syncFacade = context.read<SyncFacade>();
    } catch (_) {
      syncFacade = null;
    }

    if (syncFacade == null) {
      return iconWidget;
    }

    return StreamBuilder<List<OutboxOpView>>(
      stream: syncFacade.needsOwner,
      builder: (context, snapshot) {
        final count = snapshot.data?.length ?? 0;
        if (count > 0) {
          return Badge.count(
            count: count,
            backgroundColor: AppColors.error,
            child: iconWidget,
          );
        }
        return iconWidget;
      },
    );
  }
}

class AppShell extends StatelessWidget {
  final Widget child;
  const AppShell({super.key, required this.child});

  // #465(b): `/devices` (and any future route reachable outside the rail/
  // drawer, e.g. opened from Settings) is not one of the 12 [_destinations],
  // so `indexWhere` returns -1. Returning `null` here (instead of the old
  // `idx < 0 ? 0 : idx` fallback) means "no menu item matches" — the rail and
  // drawer accept a null `selectedIndex`/no `selected` match, so nothing gets
  // wrongly highlighted (it used to fall back to index 0, "ขายสินค้า").
  int? _selectedIndex(BuildContext context) {
    final loc = GoRouterState.of(context).uri.path;
    final idx = _destinations.indexWhere(
      (d) =>
          d.path == AppRoutes.checkout ? loc == d.path : loc.startsWith(d.path),
    );
    return idx < 0 ? null : idx;
  }

  /// Topbar title for the current route: the matched destination's label, or
  /// a route-specific fallback for a route outside [_destinations] (#465b).
  /// Reuses `DevicesScreen`'s own heading text verbatim — never invents new
  /// Thai copy for a title bar.
  String _title(BuildContext context, int? selected) {
    if (selected != null) return _destinations[selected].label;
    final loc = GoRouterState.of(context).uri.path;
    if (loc.startsWith(AppRoutes.devices)) {
      return 'จัดการเครื่อง (Device Management)';
    }
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final selected = _selectedIndex(context);
    final title = _title(context, selected);
    // Persistent NavigationRail from tablet width up; Drawer below. Lowered
    // from 1000 to AppBreakpoints.rail (760) so iPad portrait gets the Rail.
    final wide = MediaQuery.sizeOf(context).width >= AppBreakpoints.rail;

    if (wide) {
      return Scaffold(
        body: Column(
          children: [
            _TopBar(title: title),
            const SyncAlertBanner(),
            const PasswordChangedBanner(),
            Expanded(
              child: Row(
                children: [
                  _Rail(selected: selected),
                  const VerticalDivider(width: 1),
                  Expanded(child: child),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Scaffold(
      drawer: _NavDrawer(selected: selected),
      body: Column(
        children: [
          _TopBar(title: title, showMenu: true),
          const SyncAlertBanner(),
          const PasswordChangedBanner(),
          Expanded(child: child),
        ],
      ),
    );
  }
}

class _Rail extends StatelessWidget {
  final int? selected;
  const _Rail({required this.selected});

  @override
  Widget build(BuildContext context) {
    // #465a: at some viewport heights (e.g. 1440x900) 12 destinations at
    // `labelType.all` don't fit, and the rail overflowed by a few px. The
    // previous `SingleChildScrollView(child: ConstrainedBox(minHeight:
    // MediaQuery.height - 68, child: IntrinsicHeight(NavigationRail(...))))`
    // both (a) guessed the topbar's real height with a bare `- 68` that never
    // accounted for safe-area top padding, the topbar's own border, or the
    // sync/password-changed banners, and (b) leaned on `IntrinsicHeight`,
    // which Flutter's own docs call unreliable for a RenderFlex with
    // Flexible/Expanded descendants — NavigationRail's internals use
    // `Flexible` for the destination list, so its speculative intrinsic-size
    // pass could under-report the real height needed, and the *actual* layout
    // pass would then overflow inside NavigationRail itself.
    //
    // `NavigationRail.scrollable` is the supported fix for "the destinations
    // don't fit": it scrolls just the destination list internally, sized
    // against the real height the parent Row gives it — no guessing, no
    // IntrinsicHeight. The rail still fills the full available height (its
    // outer Column defaults to `mainAxisSize.max`), so the navy background
    // still reaches the bottom when there IS enough room.
    return NavigationRail(
      selectedIndex: selected,
      labelType: NavigationRailLabelType.all,
      scrollable: true,
      backgroundColor: AppColors.navyDeep,
      // Brand-tinted pill behind the current page's icon (the seeded M3
      // default was a pale pill that clashed with the navy rail).
      indicatorColor: AppColors.orange.withValues(alpha: 0.22),
      selectedIconTheme: const IconThemeData(color: AppColors.orange),
      selectedLabelTextStyle: const TextStyle(
        color: AppColors.orange,
        fontWeight: FontWeight.w700,
      ),
      unselectedIconTheme: const IconThemeData(color: AppColors.gray300),
      unselectedLabelTextStyle: const TextStyle(color: AppColors.gray300),
      onDestinationSelected: (i) => context.go(_destinations[i].path),
      destinations: [
        for (final d in _destinations)
          NavigationRailDestination(
            icon: _NavIcon(destination: d),
            label: Text(d.label),
          ),
      ],
    );
  }
}

class _NavDrawer extends StatelessWidget {
  final int? selected;
  const _NavDrawer({required this.selected});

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
            for (var i = 0; i < _destinations.length; i++)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
                child: ListTile(
                  // Current page = orange text + a tinted, rounded tile, so it
                  // stands out at a glance; hover/press tinted for the navy.
                  minTileHeight: 52,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  selectedTileColor: AppColors.orange.withValues(alpha: 0.16),
                  hoverColor: AppColors.white.withValues(alpha: 0.06),
                  focusColor: AppColors.white.withValues(alpha: 0.12),
                  splashColor: AppColors.orange.withValues(alpha: 0.2),
                  leading: _NavIcon(
                    destination: _destinations[i],
                    color: i == selected ? AppColors.orange : AppColors.gray300,
                  ),
                  title: Text(
                    _destinations[i].label,
                    style: TextStyle(
                      color: i == selected ? AppColors.orange : AppColors.gray300,
                      fontWeight: i == selected
                          ? FontWeight.w700
                          : FontWeight.w400,
                    ),
                  ),
                  selected: i == selected,
                  onTap: () {
                    Navigator.pop(context);
                    context.go(_destinations[i].path);
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _TopBar extends StatefulWidget {
  final String title;
  final bool showMenu;
  const _TopBar({required this.title, this.showMenu = false});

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
      constraints: BoxConstraints(minHeight: 68 + topPadding),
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
            child: StreamBuilder(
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
        fg = AppColors.successLight;
        icon = Icons.cloud_done;
        label = 'ออนไลน์';
        break;
      case SyncStatus.degraded:
        bg = AppColors.warning.withValues(alpha: 0.15);
        border = AppColors.warning.withValues(alpha: 0.4);
        fg = AppColors.warning;
        icon = Icons.cloud_off;
        label = remaining > 0
            ? 'ออฟไลน์ (ขายสำรอง) · ค้าง $remaining'
            : 'ออฟไลน์ (ขายสำรอง)';
        break;
      case SyncStatus.syncing:
        bg = AppColors.steelBlue.withValues(alpha: 0.15);
        border = AppColors.steelBlue.withValues(alpha: 0.4);
        fg = AppColors.steelBlue;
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
    // 40 px target around it (the topbar is 68 px, so it still fits).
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
