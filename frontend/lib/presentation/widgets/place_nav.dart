// The menu's five places (UX stage D) and the switcher that reaches the
// screens grouped in one of them.
//
// A place only groups routes that already exist: each screen keeps its own
// path, so old links, `?from=` and the browser's back button work as before.
// AppShell draws the menu from [navPlaces]. [PlaceNav] is the way between the
// screens of a place: a [PlaceSwitcher], or in a place without one a button
// back to its first screen. AppShell draws it, except on a wide window over a
// screen with [NavScreen.ownControls], whose PageControls has it in its row.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';

import '../../core/router/app_router.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tones.dart';
import '../../data/repositories/shifts_repository.dart';
import '../../data/sync/sync_facade.dart';
import '../blocs/review_count_cubit.dart';
import 'device_role_banner.dart';
import 'hue_icon.dart';
import 'page_controls.dart';

class NavScreen {
  final String path;
  final String label;

  /// The screen's own PageControls draws [PlaceNav] on a wide window.
  final bool ownControls;
  const NavScreen(this.path, this.label, {this.ownControls = false});

  bool matches(String location) =>
      path == AppRoutes.checkout ? location == path : location.startsWith(path);
}

class NavPlace {
  final IconData icon;

  /// Of its icon, in the menu and at the head of its pages.
  final Hue hue;
  final String label;

  /// The first one is where the menu opens the place.
  final List<NavScreen> screens;

  /// False: the first screen has its own buttons to the others, and they have
  /// one back.
  final bool switcher;
  const NavPlace(
    this.icon,
    this.hue,
    this.label,
    this.screens, {
    this.switcher = true,
  });

  String get home => screens.first.path;
  bool contains(String location) => screens.any((s) => s.matches(location));

  /// Work waiting for the owner is counted on this place's menu icon.
  bool get hasOwnerReview => contains(AppRoutes.ownerReview);
}

// Place names are from the UX plan 2026-12-25; the screens inside keep the
// labels they had in the old menu.
const List<NavPlace> navPlaces = [
  // agent ร่าง — owner approval
  NavPlace(Icons.point_of_sale_outlined, AppColors.selling, 'ขาย', [
    NavScreen(AppRoutes.checkout, 'ขายสินค้า'),
    NavScreen(AppRoutes.vehicleSearch, 'ค้นหารุ่น'),
  ], switcher: false),
  // agent ร่าง — owner approval
  NavPlace(Icons.receipt_long_outlined, AppColors.papers, 'บิล', [
    NavScreen(AppRoutes.bills, 'บิลทั้งหมด', ownControls: true),
    NavScreen(AppRoutes.returns, 'คืนสินค้า', ownControls: true),
    NavScreen(AppRoutes.quotes, 'ใบเสนอราคา', ownControls: true),
  ]),
  // agent ร่าง — owner approval
  NavPlace(Icons.inventory_2_outlined, AppColors.goods, 'สินค้า', [
    NavScreen(AppRoutes.products, 'สินค้า/สต็อก'),
    NavScreen(AppRoutes.purchaseOrders, 'สั่งซื้อ', ownControls: true),
  ], switcher: false),
  // Opens on ช่าง: only mechanics can owe the shop money.
  // agent ร่าง — owner approval
  NavPlace(Icons.people_outlined, AppColors.people, 'ลูกค้า·ช่าง', [
    NavScreen(AppRoutes.mechanics, 'ช่าง', ownControls: true),
    NavScreen(AppRoutes.customers, 'ลูกค้า', ownControls: true),
  ]),
  // agent ร่าง — owner approval
  NavPlace(Icons.storefront_outlined, AppColors.shop, 'ร้านวันนี้', [
    NavScreen(AppRoutes.cashDrawer, 'ลิ้นชัก', ownControls: true),
    NavScreen(AppRoutes.reports, 'รายงาน', ownControls: true),
    // agent ร่าง — owner approval
    NavScreen(AppRoutes.salesTax, 'ภาษีขาย', ownControls: true),
    NavScreen(AppRoutes.ownerReview, 'รอเจ้าของ', ownControls: true),
  ]),
];

/// Kept apart, at the bottom of the menu.
const NavPlace navSettings = NavPlace(
  Icons.settings_outlined,
  AppColors.setup,
  'ตั้งค่า',
  [NavScreen(AppRoutes.settings, 'ตั้งค่า')],
);

/// The place of the page [context] is on; null in a dialog and in screen tests.
/// By the name go_router gives the page: its path. Not GoRouterState.of(context):
/// that loops for ever (go_router 17.3) in a page that is first built up after it
/// was left, when its data comes during the way out.
NavPlace? placeOf(BuildContext context) {
  final location = ModalRoute.settingsOf(context)?.name;
  return location == null
      ? null
      : [
          ...navPlaces,
          navSettings,
        ].where((p) => p.contains(location)).firstOrNull;
}

/// Opens [place] from the menu. Tapping the place you are already in does
/// nothing, as in the old menu — it must not throw away a half-typed form.
void openPlace(BuildContext context, NavPlace place, String location) {
  if (!place.contains(location)) context.go(place.home);
}

/// [child] with the number of items on the รอเจ้าของ screen, when there are any:
/// refused or stuck outbox items plus the รอตรวจ tab ([ReviewCountCubit]).
class OwnerCountBadge extends StatelessWidget {
  final Widget child;

  /// Null = Material's own, which covers the last 12 px of [child]: fine on an
  /// icon, not on a word.
  final Offset? offset;
  const OwnerCountBadge({super.key, required this.child, this.offset});

  @override
  Widget build(BuildContext context) {
    SyncFacade? syncFacade;
    try {
      syncFacade = context.read<SyncFacade>();
    } catch (_) {
      syncFacade = null;
    }
    var toReview = 0;
    try {
      toReview = context.watch<ReviewCountCubit>().state;
    } on ProviderNotFoundException {
      // Screen tests.
    }

    return StreamBuilder<List<OutboxOpView>>(
      stream: syncFacade?.needsOwner,
      builder: (context, snapshot) {
        final count = (snapshot.data?.length ?? 0) + toReview;
        if (count == 0) return child;
        return Badge.count(
          count: count,
          offset: offset,
          backgroundColor: AppColors.error,
          textColor: AppColors.white, // the dark theme's default is dark
          child: child,
        );
      },
    );
  }
}

/// The way to the other screens of the place [location] is in.
class PlaceNav extends StatelessWidget {
  final NavPlace place;
  final String location;

  /// On the phone's navy bar, where little height is left.
  final bool onNavy;
  const PlaceNav({
    super.key,
    required this.place,
    required this.location,
    this.onNavy = false,
  });

  /// Null where there is nothing to go to: a place of one screen, the first
  /// screen of a place without a switcher, a route outside the menu.
  ///
  /// Without [location] it is the page [context] is on, as in [placeOf].
  static PlaceNav? maybeOf(
    BuildContext context, {
    Key? key,
    String? location,
    bool onNavy = false,
  }) {
    if (GoRouter.maybeOf(context) == null) return null; // screen tests
    location ??= ModalRoute.settingsOf(context)?.name;
    if (location == null) return null;
    final place = navPlaces.where((p) => p.contains(location!)).firstOrNull;
    if (place == null) return null;
    if (!place.switcher && place.screens.first.matches(location)) return null;
    return PlaceNav(key: key, place: place, location: location, onNavy: onNavy);
  }

  @override
  Widget build(BuildContext context) {
    if (place.switcher) {
      return PlaceSwitcher(place: place, location: location, onNavy: onNavy);
    }
    return Align(
      alignment: Alignment.centerLeft,
      widthFactor: 1,
      heightFactor: 1,
      child: PageChip(
        key: const Key('place-back'),
        onNavy: onNavy,
        onTap: () => context.go(place.home),
        child: Row(
          spacing: 6,
          children: [
            const Icon(Icons.arrow_back),
            HueIcon(place.icon, place.hue),
            Text(place.screens.first.label),
          ],
        ),
      ),
    );
  }
}

/// One row of buttons, one per screen of [place]; scrolls sideways on a phone.
class PlaceSwitcher extends StatefulWidget {
  final NavPlace place;
  final String location;

  final bool onNavy;
  const PlaceSwitcher({
    super.key,
    required this.place,
    required this.location,
    this.onNavy = false,
  });

  @override
  State<PlaceSwitcher> createState() => _PlaceSwitcherState();
}

class _PlaceSwitcherState extends State<PlaceSwitcher> {
  // One per button, not one for "the selected": a key that moved would rebuild
  // the buttons and drop the shift state they show.
  final _keys = <String, GlobalKey>{};

  /// Once someone scrolls the row it stays where they put it, until the next
  /// screen.
  bool _userScrolled = false;

  @override
  void didUpdateWidget(PlaceSwitcher old) {
    super.didUpdateWidget(old);
    if (old.location != widget.location) {
      _userScrolled = false;
      _showSelected();
    }
  }

  /// A link or a banner can open a screen whose button is off the phone's edge.
  void _showSelected() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted || _userScrolled) return;
    final selected = widget.place.screens
        .where((s) => s.matches(widget.location))
        .firstOrNull;
    final ctx = _keys[selected?.path]?.currentContext;
    if (ctx != null) Scrollable.ensureVisible(ctx, alignment: 0.5);
  });

  @override
  Widget build(BuildContext context) {
    // The shift state arrives after the first layout and widens the row.
    return NotificationListener<Notification>(
      onNotification: (n) {
        if (n is UserScrollNotification) {
          if (n.direction != ScrollDirection.idle) _userScrolled = true;
        } else if (n is ScrollMetricsNotification) {
          _showSelected();
        }
        return false;
      },
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          spacing: widget.onNavy ? 0 : 8,
          children: [
            for (final s in widget.place.screens)
              _button(context, s, s.matches(widget.location)),
          ],
        ),
      ),
    );
  }

  Widget _button(BuildContext context, NavScreen screen, bool selected) {
    final label = Text(screen.label);
    return KeyedSubtree(
      key: _keys.putIfAbsent(screen.path, GlobalKey.new),
      child: PageChip(
        key: Key('place-switch-${screen.path}'),
        selected: selected,
        onNavy: widget.onNavy,
        onTap: selected ? null : () => context.go(screen.path),
        child: Row(
          spacing: 8,
          children: [
            if (selected) HueIcon(widget.place.icon, widget.place.hue),
            switch (screen.path) {
              AppRoutes.ownerReview => OwnerCountBadge(
                offset: const Offset(17, -4),
                child: label,
              ),
              AppRoutes.cashDrawer => Row(
                children: [
                  label,
                  _ShiftStatus(plain: widget.onNavy || selected),
                ],
              ),
              _ => label,
            },
          ],
        ),
      ),
    );
  }
}

/// " · เปิดกะอยู่" / " · ยังไม่เปิดกะ" after the drawer's label, so the state shows on
/// every screen of the place and the tap that opens or closes the shift is
/// the same button.
class _ShiftStatus extends StatefulWidget {
  /// In the colour of the button it is on, else the state's own.
  final bool plain;
  const _ShiftStatus({required this.plain});

  @override
  State<_ShiftStatus> createState() => _ShiftStatusState();
}

class _ShiftStatusState extends State<_ShiftStatus> {
  late final Stream<bool> _open = context
      .read<ShiftsRepository>()
      .watchShiftOpen();

  @override
  Widget build(BuildContext context) {
    // A back-office session does not know the till's shift: say nothing.
    if (isNotPosSession(context)) return const SizedBox.shrink();
    return StreamBuilder<bool>(
      stream: _open,
      builder: (context, snap) {
        final open = snap.data;
        if (open == null) return const SizedBox.shrink();
        final tones = AppTones.of(context);
        return Text(
          // agent ร่าง — owner approval
          open ? ' · เปิดกะอยู่' : ' · ยังไม่เปิดกะ',
          style: TextStyle(
            color: widget.plain ? null : (open ? tones.success : tones.warning),
            fontSize: 15,
          ),
        );
      },
    );
  }
}
