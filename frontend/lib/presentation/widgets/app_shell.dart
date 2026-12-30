// AppShell — the persistent frame around every routed screen: the menu's five
// places with ตั้งค่า apart at the bottom (place_nav.dart). A wide window (>=760)
// has them in a navy rail as high as the window, with the connection state at
// its foot; a narrow one has a slim navy bar with a menu button and a Drawer.
// The router passes the active child via the `child` parameter (ShellRoute).

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';

import '../../core/router/app_router.dart';
import '../../core/theme/app_breakpoints.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tones.dart';
import '../../data/repositories/settings_repository.dart';
import '../../data/sync/sync_facade.dart';
import '../blocs/auth_cubit.dart';
import '../blocs/review_count_cubit.dart';
import 'credit_not_deducted_banner.dart';
import 'password_changed_banner.dart';
import 'place_nav.dart';

/// The place's icon beside text in [color], with the owner count on the place that holds that list.
Widget _placeIcon(NavPlace place, {required Color color, double? size}) {
  final icon = Icon(place.icon, color: place.hue.beside(color), size: size);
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

  /// On a phone the switcher moves between the top bar and the page as the
  /// keyboard opens and closes; the key keeps its scroll position and a tap in
  /// progress.
  final _placeNavKey = GlobalKey();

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
    final size = MediaQuery.sizeOf(context);
    // Rail from tablet width up; Drawer below. AppBreakpoints.rail (760) so
    // that iPad portrait gets the rail.
    final wide = size.width >= AppBreakpoints.rail;

    // A laptop at 2x-3x zoom is ~320-384 px tall, and an on-screen keyboard
    // takes half a phone: there the switcher takes the page name's room in the
    // top bar instead of a strip of its own.
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    final inTopBar = !wide && (size.height < 480 || keyboardOpen);
    final ownControls = navPlaces
        .expand((p) => p.screens)
        .any((s) => s.ownControls && s.matches(location));
    final placeNav = wide && ownControls
        ? null
        : PlaceNav.maybeOf(
            context,
            key: _placeNavKey,
            location: location,
            onNavy: inTopBar,
          );
    final page = Column(
      children: [
        const SyncAlertBanner(),
        const CreditNotDeductedBanner(),
        const PasswordChangedBanner(),
        if (placeNav != null && !inTopBar)
          Padding(
            padding: wide
                ? const EdgeInsets.fromLTRB(14, 10, 14, 4)
                : const EdgeInsets.fromLTRB(10, 8, 10, 0),
            child: Align(alignment: Alignment.centerLeft, child: placeNav),
          ),
        // Its own semantics boundary: a page's modal barrier hides everything
        // painted before it from a screen reader, which was the whole menu.
        Expanded(child: Semantics(container: true, child: widget.child)),
      ],
    );

    if (wide) {
      return Scaffold(
        body: Row(
          children: [
            _Rail(location: location),
            Expanded(child: SafeArea(bottom: false, child: page)),
          ],
        ),
      );
    }

    return Scaffold(
      drawer: _NavDrawer(location: location),
      body: Column(
        children: [
          _TopBar(location: location, placeNav: inTopBar ? placeNav : null),
          Expanded(child: page),
        ],
      ),
    );
  }
}

class _Rail extends StatelessWidget {
  final String location;
  const _Rail({required this.location});

  @override
  Widget build(BuildContext context) {
    return Material(
      key: const Key('app-shell-rail'),
      color: AppColors.navyDeep,
      child: SafeArea(
        right: false,
        child: SizedBox(
          width: 92,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 10, 8, 10),
            child: Column(
              children: [
                // Fits both iPad orientations; in a much shorter window
                // (#465a) the places scroll and ตั้งค่า stays.
                Expanded(
                  child: SingleChildScrollView(
                    child: Column(
                      children: [for (final p in navPlaces) _item(context, p)],
                    ),
                  ),
                ),
                const SyncStatusIndicator(),
                _item(context, navSettings),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _item(BuildContext context, NavPlace place) {
    final selected = place.contains(location);
    final color = selected ? AppColors.navy : AppColors.gray300;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected ? AppColors.white : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => openPlace(context, place, location),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 11),
            child: Column(
              spacing: 3,
              children: [
                _placeIcon(place, color: color, size: 28),
                // Smaller rather than cut at the largest text.
                SizedBox(
                  width: double.infinity,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      place.label,
                      style: TextStyle(
                        color: color,
                        fontSize: 15,
                        height: 1.35,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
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
    final color = selected ? AppColors.navy : AppColors.gray300;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      child: ListTile(
        minTileHeight: 52,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        selectedTileColor: AppColors.white,
        hoverColor: AppColors.white.withValues(alpha: 0.06),
        focusColor: AppColors.white.withValues(alpha: 0.12),
        leading: _placeIcon(place, color: color),
        title: Text(
          place.label,
          style: TextStyle(color: color, fontWeight: FontWeight.w600),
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

/// Who is signed in: the display name, else the username. Null when nobody is
/// (the Drift build never signs in); then it is the settings' cashier name.
String? _signedInName(BuildContext context) {
  AuthState? state;
  try {
    state = context.read<AuthCubit>().state;
  } on ProviderNotFoundException {
    return null; // no AuthCubit above (screen tests)
  }
  if (state is! Authenticated) return null;
  final display = state.user.displayName?.trim() ?? '';
  return display.isNotEmpty ? display : state.user.username;
}

/// Phone and narrow windows: menu button, the place (or the shop's name
/// outside the menu), connection state.
class _TopBar extends StatelessWidget {
  final String location;

  /// Shown instead of the name where little height is left.
  final Widget? placeNav;
  const _TopBar({required this.location, this.placeNav});

  @override
  Widget build(BuildContext context) {
    final place = [
      ...navPlaces,
      navSettings,
    ].where((p) => p.contains(location)).firstOrNull;
    Widget name(String text) => Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(
        color: AppColors.white,
        fontWeight: FontWeight.w700,
        fontSize: 18,
      ),
    );
    return Material(
      key: const Key('app-shell-top-bar'),
      color: AppColors.navyDeep,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            children: [
              IconButton(
                tooltip: 'เปิดเมนู', // agent ร่าง — owner approval
                icon: const Icon(Icons.menu, color: AppColors.white),
                onPressed: () => Scaffold.of(context).openDrawer(),
              ),
              const SizedBox(width: 4),
              Expanded(
                child:
                    placeNav ??
                    (place != null
                        ? Row(
                            spacing: 8,
                            children: [
                              Icon(place.icon, color: place.hue.bright),
                              Expanded(child: name(place.label)),
                            ],
                          )
                        : StreamBuilder(
                            stream: context
                                .read<SettingsRepository>()
                                .watchSettings(),
                            builder: (_, snap) =>
                                name(snap.data?.shopName ?? ''),
                          )),
              ),
              const SyncStatusIndicator(compact: true),
            ],
          ),
        ),
      ),
    );
  }
}

/// The connection state (#195 FE, 02_API_SCREENS.md §8.1.1): a dot and a word
/// at the foot of the rail, an icon ([compact]) in the phone's bar, with the
/// number still to send. A tap says it in full, with the shop's name and who is
/// signed in.
class SyncStatusIndicator extends StatelessWidget {
  const SyncStatusIndicator({super.key, this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    final SyncFacade syncFacade;
    try {
      syncFacade = context.read<SyncFacade>();
    } catch (_) {
      return const SizedBox.shrink();
    }
    return StreamBuilder<SyncStatus>(
      stream: syncFacade.status,
      initialData: SyncStatus.online,
      builder: (context, statusSnap) => StreamBuilder<int>(
        stream: syncFacade.outboxRemaining,
        initialData: 0,
        builder: (context, remainingSnap) => _state(
          context,
          statusSnap.data ?? SyncStatus.online,
          remainingSnap.data ?? 0,
        ),
      ),
    );
  }

  Widget _state(BuildContext context, SyncStatus status, int remaining) {
    // The rail and the bar are navy in both themes.
    final (
      Color color,
      IconData icon,
      String word,
      String full,
    ) = switch (status) {
      SyncStatus.online => (
        AppTones.dark.success,
        Icons.cloud_done_outlined,
        'ออนไลน์',
        'ออนไลน์',
      ),
      SyncStatus.degraded => (
        AppTones.dark.warning,
        Icons.cloud_off,
        'ออฟไลน์', // agent ร่าง — owner approval
        remaining > 0
            ? 'ออฟไลน์ (ขายสำรอง) · ค้าง $remaining'
            : 'ออฟไลน์ (ขายสำรอง)',
      ),
      SyncStatus.syncing => (
        AppTones.dark.muted,
        Icons.sync,
        'กำลังส่ง', // agent ร่าง — owner approval
        remaining > 0 ? 'กำลังส่งข้อมูล... ($remaining)' : 'กำลังส่งข้อมูล...',
      ),
    };
    final waiting = status != SyncStatus.online && remaining > 0;
    final style = TextStyle(
      color: color,
      fontSize: 13,
      height: 1.35,
      fontWeight: FontWeight.w600,
    );
    return Semantics(
      button: true,
      label: full,
      excludeSemantics: true,
      child: InkWell(
        key: const Key('sync-state'),
        borderRadius: BorderRadius.circular(8),
        onTap: () => _showDetails(context, icon, full),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          child: compact
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  spacing: 4,
                  children: [
                    Icon(icon, size: 22, color: color),
                    if (waiting) Text('$remaining', style: style),
                  ],
                )
              : Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Row(
                        spacing: 5,
                        children: [
                          CircleAvatar(radius: 4, backgroundColor: color),
                          Text(word, style: style),
                        ],
                      ),
                    ),
                    if (waiting) Text('ค้าง $remaining', style: style),
                  ],
                ),
        ),
      ),
    );
  }

  void _showDetails(BuildContext context, IconData icon, String full) {
    final settings = context.read<SettingsRepository>().watchSettings();
    final signedIn = _signedInName(context);
    showDialog<void>(
      context: context,
      builder: (ctx) => StreamBuilder(
        stream: settings,
        builder: (ctx, snap) => AlertDialog(
          title: Text(snap.data?.shopName ?? ''),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 12,
            children: [
              for (final (icon, text) in [
                (icon, full),
                (
                  Icons.person_outline,
                  signedIn ?? snap.data?.cashierName ?? '',
                ),
              ])
                Row(
                  spacing: 12,
                  children: [
                    Icon(icon),
                    Expanded(
                      child: Text(text, style: const TextStyle(fontSize: 17)),
                    ),
                  ],
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('ปิด'),
            ),
          ],
        ),
      ),
    );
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
            final degradedBg = isDark
                ? AppColors.warningBannerDark
                : AppColors.warningBanner;
            final degradedFg = isDark
                ? AppColors.warningTextOnDark
                : AppColors.warningText;
            final ownerBg = isDark
                ? AppColors.errorBannerDark
                : AppColors.errorBanner;
            final ownerFg = isDark
                ? AppColors.errorTextOnDark
                : AppColors.errorText;

            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isDegraded)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 6,
                    ),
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
                          horizontal: 16,
                          vertical: 6,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.report_problem_outlined,
                              size: 18,
                              color: ownerFg,
                            ),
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
