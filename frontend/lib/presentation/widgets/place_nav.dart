// The menu's five places (UX stage D) and the switcher that reaches the
// screens grouped in one of them.
//
// A place only groups routes that already exist: each screen keeps its own
// path, so old links, `?from=` and the browser's back button work as before.
// AppShell draws the menu from [navPlaces] and puts a [PlaceSwitcher] at the
// top of a place that has more than one screen.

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

class NavScreen {
  final String path;
  final String label;
  const NavScreen(this.path, this.label);

  bool matches(String location) =>
      path == AppRoutes.checkout ? location == path : location.startsWith(path);
}

class NavPlace {
  final IconData icon;
  final String label;

  /// The first one is where the menu opens the place.
  final List<NavScreen> screens;
  const NavPlace(this.icon, this.label, this.screens);

  String get home => screens.first.path;
  bool contains(String location) => screens.any((s) => s.matches(location));

  /// Work waiting for the owner is counted on this place's menu icon.
  bool get hasOwnerReview => contains(AppRoutes.ownerReview);
}

// Place names are from the UX plan 2026-12-25; the screens inside keep the
// labels they had in the old menu.
const List<NavPlace> navPlaces = [
  // agent ร่าง — owner approval
  NavPlace(Icons.point_of_sale, 'ขาย', [
    NavScreen(AppRoutes.checkout, 'ขายสินค้า'),
    NavScreen(AppRoutes.vehicleSearch, 'ค้นหารุ่น'),
  ]),
  // agent ร่าง — owner approval
  NavPlace(Icons.receipt_long, 'บิล', [
    NavScreen(AppRoutes.bills, 'บิลทั้งหมด'),
    NavScreen(AppRoutes.returns, 'คืนสินค้า'),
    NavScreen(AppRoutes.quotes, 'ใบเสนอราคา'),
  ]),
  // agent ร่าง — owner approval
  NavPlace(Icons.inventory_2, 'สินค้า', [
    NavScreen(AppRoutes.products, 'สินค้า/สต็อก'),
    NavScreen(AppRoutes.purchaseOrders, 'สั่งซื้อ'),
  ]),
  // Opens on ช่าง: only mechanics can owe the shop money.
  // agent ร่าง — owner approval
  NavPlace(Icons.people, 'ลูกค้า·ช่าง', [
    NavScreen(AppRoutes.mechanics, 'ช่าง'),
    NavScreen(AppRoutes.customers, 'ลูกค้า'),
  ]),
  // agent ร่าง — owner approval
  NavPlace(Icons.storefront, 'ร้านวันนี้', [
    NavScreen(AppRoutes.cashDrawer, 'ลิ้นชัก'),
    NavScreen(AppRoutes.reports, 'รายงาน'),
    NavScreen(AppRoutes.salesTax, 'ภาษีขาย'), // agent ร่าง — owner approval
    NavScreen(AppRoutes.ownerReview, 'รอเจ้าของ'),
  ]),
];

/// Kept apart, at the bottom of the menu.
const NavPlace navSettings = NavPlace(Icons.settings, 'ตั้งค่า', [
  NavScreen(AppRoutes.settings, 'ตั้งค่า'),
]);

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

/// One row of buttons, one per screen of [place]; scrolls sideways on a phone.
class PlaceSwitcher extends StatefulWidget {
  final NavPlace place;
  final String location;

  /// On the navy top bar (little height left) instead of its own strip.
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
        padding: EdgeInsets.symmetric(horizontal: widget.onNavy ? 0 : 12),
        child: Row(
          children: [
            for (final s in widget.place.screens)
              _button(context, s, s.matches(widget.location)),
          ],
        ),
      ),
    );
  }

  Widget _button(BuildContext context, NavScreen screen, bool selected) {
    final scheme = Theme.of(context).colorScheme;
    final fill = widget.onNavy
        ? AppColors.white.withValues(alpha: 0.16)
        : scheme.primary;
    final color = widget.onNavy
        ? (selected ? AppColors.white : AppColors.gray300)
        : (selected ? scheme.onPrimary : scheme.onSurface);
    final label = Text(
      screen.label,
      style: TextStyle(
        color: color,
        fontSize: 15,
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
      ),
    );

    return Semantics(
      key: _keys.putIfAbsent(screen.path, GlobalKey.new),
      button: true,
      selected: selected,
      child: InkWell(
        key: Key('place-switch-${screen.path}'),
        borderRadius: BorderRadius.circular(999),
        onTap: selected ? null : () => context.go(screen.path),
        // The pill is 36 px; the box around it gives the finger 48.
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: Container(
              constraints: const BoxConstraints(minHeight: 36),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              decoration: BoxDecoration(
                color: selected ? fill : null,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (screen.path == AppRoutes.ownerReview)
                    OwnerCountBadge(offset: const Offset(17, -4), child: label)
                  else
                    label,
                  if (screen.path == AppRoutes.cashDrawer)
                    _ShiftStatus(
                      plainColor: widget.onNavy || selected ? color : null,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// " · เปิดกะอยู่" / " · ยังไม่เปิดกะ" after the drawer's label, so the state shows on
/// every screen of the place and the tap that opens or closes the shift is
/// the same button.
class _ShiftStatus extends StatefulWidget {
  /// Null on the page's own surface, where the state gets its own colour.
  final Color? plainColor;
  const _ShiftStatus({required this.plainColor});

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
            color: widget.plainColor ?? (open ? tones.success : tones.warning),
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        );
      },
    );
  }
}
