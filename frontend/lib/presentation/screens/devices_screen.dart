// DevicesScreen — Screen for managing shop terminals/devices (ADR-0004, Slice 21).
// Defined in docs/Backend_design/09_PHASE2_LANES.md §3, §88 and 08_PHASE2_SPEC.md §16.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/intl.dart';

import '../../core/errors/pos_exception.dart';
import '../../core/network/server_error_resolver.dart';
import '../../core/theme/app_breakpoints.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tones.dart';
import '../../data/repositories/devices_repository.dart';
import '../../domain/models/device_model.dart';
import '../blocs/auth_cubit.dart';
import '../widgets/app_button.dart';
import '../widgets/app_card.dart';
import '../widgets/app_text_field.dart';
import '../widgets/device_enrolment_dialog.dart';
import '../widgets/instant_keyboard_inset.dart';

class DevicesScreen extends StatefulWidget {
  const DevicesScreen({super.key});

  @override
  State<DevicesScreen> createState() => _DevicesScreenState();
}

class _DevicesScreenState extends State<DevicesScreen> {
  final DateFormat _dateFormat = DateFormat('dd/MM/yyyy HH:mm');
  List<DeviceModel> _devices = [];
  bool _loading = true;
  String? _error;

  /// The session carries no enrolled device (`did`), so every `/devices`
  /// route answers 403 DEVICE_ROLE_FORBIDDEN (ADR-0004). Shown as what to do
  /// next instead of that generic error and a retry that cannot succeed.
  bool _notEnrolled = false;

  @override
  void initState() {
    super.initState();
    _loadDevices();
  }

  Future<void> _loadDevices() async {
    final auth = context.read<AuthCubit>().state;
    final token = auth is Authenticated ? auth.deviceToken : null;
    if (token == null || token.isEmpty) {
      // No device token: the server would refuse; don't ask it.
      setState(() {
        _notEnrolled = true;
        _loading = false;
        _error = null;
      });
      return;
    }

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final repo = context.read<DevicesRepository>();
      final list = await repo.listDevices();
      if (!mounted) return;
      setState(() {
        _devices = list;
        _notEnrolled = false;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        if (e is PosException && e.code == 'DEVICE_ROLE_FORBIDDEN') {
          // A device token is stored but this session was signed without it.
          _notEnrolled = true;
        } else {
          _error = ServerErrorResolver.resolveCounterError(e);
        }
        _loading = false;
      });
    }
  }

  Future<void> _openCreateDeviceDialog() async {
    final result = await showDialog<({DeviceModel device, String enrolCode})>(
      context: context,
      builder: (ctx) => const _CreateDeviceDialog(),
    );

    if (result != null && mounted) {
      unawaited(_loadDevices());
      _showEnrolCodeDialog(result.device, result.enrolCode);
    }
  }

  void _showEnrolCodeDialog(DeviceModel device, String enrolCode) {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _EnrolCodeDisplayDialog(
        device: device,
        enrolCode: enrolCode,
      ),
    );
  }

  Future<void> _openRetireDialog(DeviceModel device) async {
    final retired = await showDialog<bool>(
      context: context,
      builder: (ctx) => _RetireDeviceDialog(device: device),
    );

    if (retired == true && mounted) {
      unawaited(_loadDevices());
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('ปลดระวางเครื่อง #${device.deviceNo.toString().padLeft(2, '0')} (${device.label}) เรียบร้อยแล้ว'),
          backgroundColor: AppColors.success,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final side = AppBreakpoints.isPhone(MediaQuery.sizeOf(context).width) ? 16.0 : 24.0;
    final authState = context.watch<AuthCubit>().state;
    final currentDeviceToken = authState is Authenticated ? authState.deviceToken : null;
    final currentDeviceRole = authState is Authenticated ? authState.deviceRole : null;

    final posDevices = _devices.where((d) => d.isPos && !d.isRetired).toList();
    final backofficeDevices = _devices.where((d) => d.isBackoffice && !d.isRetired).toList();
    final retiredDevices = _devices.where((d) => d.isRetired).toList();

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      body: RefreshIndicator(
        onRefresh: _loadDevices,
        child: CustomScrollView(
          slivers: [
            // ── Header & Action Banner ──
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(side, 20, side, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Title on top, actions wrap under it: in one Row the
                    // three buttons overflowed any phone and a 2x zoom.
                    Text(
                      'จัดการเครื่อง',
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'จัดการเครื่องขายหน้าร้าน (POS) และเครื่องจัดการทั่วไป (Backoffice)',
                      style: TextStyle(
                        color: theme.colorScheme.onSurface.withValues(alpha: 0.7),
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (!_notEnrolled)
                          AppButton(
                            label: 'ออกรหัสผูกเครื่องใหม่',
                            icon: Icons.add_to_queue,
                            onPressed: _openCreateDeviceDialog,
                          ),
                        AppButton.secondary(
                          label: 'ผูกเครื่องนี้',
                          icon: Icons.qr_code_scanner,
                          // #558: a successful enrol signs this session out
                          // (AuthCubit.enrolDevice) — nothing to reload here.
                          onPressed: () => DeviceEnrolmentDialog.show(context),
                        ),
                        IconButton.outlined(
                          icon: const Icon(Icons.refresh),
                          tooltip: 'รีเฟรชรายการ',
                          onPressed: _loading ? null : _loadDevices,
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),

                    // ── ADR-0004 & F8 Guideline Banner ──
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.05),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.2)),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.info_outline, color: Theme.of(context).colorScheme.primary, size: 22),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'กติกาการใช้งานเครื่อง:',
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 13,
                                    color: Theme.of(context).colorScheme.primary,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '• เครื่องขาย POS อนุญาตให้มีได้ 1 เครื่องต่อร้านค้า (มีสิทธิ์ออกใบเสร็จรับเงิน/ใบลดหนี้ และบันทึกเงินสดหน้าร้าน)\n'
                                  '• หากต้องการเปลี่ยนเครื่องขาย ให้ปลดระวางเครื่องเดิมก่อน จึงจะสามารถออกรหัสผูกเครื่อง POS ใหม่ได้\n'
                                  // agent ร่าง — owner approval
                                  '• หากล้างข้อมูลเบราว์เซอร์ของเครื่อง ต้องออกรหัสผูกเครื่องใหม่ และจะได้เลขเครื่องใหม่เสมอ',
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: theme.colorScheme.onSurface.withValues(alpha: 0.8),
                                    height: 1.45,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),

                    // ── Current Terminal Info Pill ──
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                      decoration: BoxDecoration(
                        color: currentDeviceRole == 'pos'
                            ? AppColors.success.withValues(alpha: 0.1)
                            : (currentDeviceToken != null
                                ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.08)
                                : Colors.amber.withValues(alpha: 0.1)),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: currentDeviceRole == 'pos'
                              ? AppColors.success.withValues(alpha: 0.3)
                              : (currentDeviceToken != null
                                  ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.3)
                                  : Colors.amber.withValues(alpha: 0.4)),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            currentDeviceRole == 'pos'
                                ? Icons.check_circle
                                : (currentDeviceToken != null ? Icons.computer : Icons.warning_amber),
                            color: currentDeviceRole == 'pos'
                                ? AppTones.of(context).success
                                : (currentDeviceToken != null ? Theme.of(context).colorScheme.primary : AppTones.of(context).warning),
                            size: 20,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              currentDeviceRole == 'pos'
                                  // agent ร่าง — owner approval
                                  ? 'เครื่องปัจจุบันนี้: เครื่องขายหน้าร้าน (POS)'
                                  : (currentDeviceToken != null
                                      ? 'เครื่องปัจจุบันนี้: เครื่องจัดการทั่วไป (Backoffice)'
                                      : 'เครื่องปัจจุบันนี้: ยังไม่ได้ผูกกับระบบ (โหมดทั่วไป)'),
                              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                            ),
                          ),
                          if (currentDeviceToken == null)
                            TextButton(
                              onPressed: () => DeviceEnrolmentDialog.show(context),
                              child: const Text('ผูกเครื่องนี้ทันที'),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                ),
              ),
            ),

            // ── Loading or Error State ──
            if (_loading)
              const SliverFillRemaining(
                child: Center(
                  child: CircularProgressIndicator(),
                ),
              )
            else if (_notEnrolled)
              // Not SliverFillRemaining: it measures the text at the full width,
              // not the panel's 560 px, and overflows where little height is left.
              SliverToBoxAdapter(
                child: _NotEnrolledPanel(
                  hasDeviceToken: currentDeviceToken != null && currentDeviceToken.isNotEmpty,
                ),
              )
            else if (_error != null)
              SliverFillRemaining(
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.error_outline, color: AppTones.of(context).danger, size: 48),
                      const SizedBox(height: 12),
                      Text(
                        _error!,
                        style: TextStyle(color: AppTones.of(context).danger, fontSize: 15),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 16),
                      AppButton(
                        label: 'ลองใหม่อีกครั้ง',
                        icon: Icons.refresh,
                        onPressed: _loadDevices,
                      ),
                    ],
                  ),
                ),
              )
            else if (_devices.isEmpty)
              SliverFillRemaining(
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.devices_other, size: 64, color: theme.dividerColor),
                      const SizedBox(height: 16),
                      const Text(
                        'ยังไม่มีเครื่องที่ลงทะเบียนในระบบ',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 8),
                      const Text('กดปุ่ม "ออกรหัสผูกเครื่องใหม่" เพื่อเพิ่มเครื่องเข้าสู่ระบบ'),
                      const SizedBox(height: 16),
                      AppButton(
                        label: 'ออกรหัสผูกเครื่องใหม่',
                        icon: Icons.add,
                        onPressed: _openCreateDeviceDialog,
                      ),
                    ],
                  ),
                ),
              )
            else
              SliverPadding(
                padding: EdgeInsets.symmetric(horizontal: side, vertical: 8),
                sliver: SliverList(
                  delegate: SliverChildListDelegate([
                    // 1. Active POS Terminal
                    // agent ร่าง — owner approval
                    _buildSectionHeader('เครื่องขายหน้าร้าน (POS)', posDevices.length, 1),
                    if (posDevices.isEmpty)
                      _buildEmptyCard('ยังไม่มีเครื่องขายหน้าร้านที่ใช้งานอยู่ กด "ออกรหัสผูกเครื่องใหม่" เพื่อเพิ่ม POS')
                    else
                      for (final dev in posDevices) _buildDeviceCard(dev),

                    const SizedBox(height: 24),

                    // 2. Active Backoffice Terminals
                    // agent ร่าง — owner approval
                    _buildSectionHeader('เครื่องจัดการทั่วไป (Backoffice)', backofficeDevices.length, null),
                    if (backofficeDevices.isEmpty)
                      _buildEmptyCard('ยังไม่มีเครื่อง Backoffice กด "ออกรหัสผูกเครื่องใหม่" เพื่อเพิ่มเครื่องใช้งาน')
                    else
                      for (final dev in backofficeDevices) _buildDeviceCard(dev),

                    if (retiredDevices.isNotEmpty) ...[
                      const SizedBox(height: 24),
                      _buildSectionHeader('เครื่องที่ปลดระวางแล้ว', retiredDevices.length, null),
                      for (final dev in retiredDevices) _buildDeviceCard(dev),
                    ],

                    const SizedBox(height: 48),
                  ]),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildSectionHeader(String title, int count, int? max) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Flexible(
            child: Text(
              title,
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              max != null ? '$count/$max เครื่อง' : '$count เครื่อง',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Theme.of(context).colorScheme.primary),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyCard(String message) {
    return Container(
      padding: const EdgeInsets.all(16),
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: Colors.grey.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.grey.withValues(alpha: 0.2)),
      ),
      child: Center(
        child: Text(
          message,
          style: TextStyle(fontSize: 13, color: AppTones.of(context).muted),
        ),
      ),
    );
  }

  Widget _buildDeviceCard(DeviceModel device) {
    final theme = Theme.of(context);
    final isPos = device.isPos;
    final isRetired = device.isRetired;
    final hasUnsyncedOps = device.unsyncedOps > 0;

    // AppCard already pads 16 — no second Padding; a gap between cards.
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // ── Device Number Badge ──
                Container(
                  constraints: const BoxConstraints(minWidth: 54),
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                  decoration: BoxDecoration(
                    color: isRetired
                        ? Colors.grey.withValues(alpha: 0.2)
                        : Theme.of(context).colorScheme.primary.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: isRetired
                          ? Colors.grey.withValues(alpha: 0.3)
                          : Theme.of(context).colorScheme.primary.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        '#${device.deviceNo.toString().padLeft(2, '0')}',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                          color: isRetired ? AppTones.of(context).muted : Theme.of(context).colorScheme.primary,
                        ),
                      ),
                      Text(
                        isPos ? 'POS' : 'BO',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: isRetired ? AppTones.of(context).muted : Theme.of(context).colorScheme.primary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 14),

                // ── Device Details ──
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Wrap: on a phone the chips drop under the label
                      // instead of overflowing the row.
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            device.label,
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                              decoration: isRetired ? TextDecoration.lineThrough : null,
                              color: isRetired ? AppTones.of(context).muted : null,
                            ),
                          ),
                          _buildRoleChip(device),
                          _buildStatusChip(device),
                        ],
                      ),
                      const SizedBox(height: 6),

                      // Device IDs and Timestamps
                      Text(
                        'Device ID: ${device.id}',
                        style: TextStyle(
                          fontSize: 13,
                          fontFamily: 'monospace',
                          color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                        ),
                      ),
                      const SizedBox(height: 2),
                      if (device.lastSeenAt != null)
                        Text(
                          'ใช้งานล่าสุด: ${_dateFormat.format(device.lastSeenAt!.toLocal())}',
                          style: TextStyle(
                            fontSize: 13,
                            color: theme.colorScheme.onSurface.withValues(alpha: 0.7),
                          ),
                        ),
                      if (device.retiredAt != null)
                        Text(
                          'ปลดระวางเมื่อ: ${_dateFormat.format(device.retiredAt!.toLocal())}',
                          style: TextStyle(fontSize: 13, color: AppTones.of(context).muted),
                        ),
                      if (!device.enrolled && device.enrolExpiresAt != null)
                        Text(
                          device.isEnrolCodeActive
                              ? 'รหัสผูกเครื่องหมดอายุ: ${_dateFormat.format(device.enrolExpiresAt!.toLocal())}'
                              : 'รหัสผูกเครื่องหมดอายุแล้ว',
                          style: TextStyle(
                            fontSize: 13,
                            color: device.isEnrolCodeActive ? AppTones.of(context).warning : AppTones.of(context).danger,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),

            // ── Unsynced Ops Warning Banner ──
            if (hasUnsyncedOps && !isRetired) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: AppColors.error.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: AppColors.error.withValues(alpha: 0.3)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.warning_amber_rounded, color: AppTones.of(context).danger, size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'มีรายการขายค้างส่ง ${device.unsyncedOps} รายการ'
                        '${device.unsyncedReportedAt != null ? ' (รายงานล่าสุด: ${_dateFormat.format(device.unsyncedReportedAt!.toLocal())})' : ''}',
                        style: TextStyle(
                          color: AppTones.of(context).danger,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            // ── Action Button ── its own line under the details (and under
            // any unsent-sales warning, read before retiring), so it never
            // squeezes the label and dates on a phone.
            if (!isRetired) ...[
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerRight,
                child: AppButton.danger(
                  label: 'ปลดเครื่อง',
                  icon: Icons.delete_outline,
                  onPressed: () => _openRetireDialog(device),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildRoleChip(DeviceModel device) {
    final isPos = device.isPos;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        isPos ? 'เครื่องขาย (POS)' : 'Backoffice',
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.bold,
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }

  Widget _buildStatusChip(DeviceModel device) {
    if (device.isRetired) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: Colors.grey.withValues(alpha: 0.15),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(
          'ปลดระวางแล้ว',
          style: TextStyle(fontSize: 13, color: AppTones.of(context).muted, fontWeight: FontWeight.w600),
        ),
      );
    }

    if (!device.enrolled) {
      final active = device.isEnrolCodeActive;
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: active ? Colors.amber.withValues(alpha: 0.15) : AppColors.error.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(
          active ? 'รอผูกเครื่อง' : 'รหัสหมดอายุ',
          style: TextStyle(
            fontSize: 13,
            color: active ? AppTones.of(context).warning : AppTones.of(context).danger,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: AppColors.success.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        'เชื่อมต่อแล้ว',
        style: TextStyle(fontSize: 13, color: AppTones.of(context).success, fontWeight: FontWeight.w600),
      ),
    );
  }
}

/// What a session with no enrolled device can do on this screen (#558).
///
/// - no device token: enrol this browser with a code from one of the shop's
///   enrolled devices — or, when the shop has none left, from the platform
///   admin (#476, `devices:replace`).
/// - a device token, but the session was signed without it (a login from
///   before the enrolment): sign in again so the login carries the device.
class _NotEnrolledPanel extends StatelessWidget {
  const _NotEnrolledPanel({required this.hasDeviceToken});

  final bool hasDeviceToken;

  // เจ้าของโปรเจกต์รับรอง 2026-10-07 (#558), 02_API_SCREENS.md §8.1.1.
  static const String title = 'เบราว์เซอร์นี้ยังไม่ได้ผูกเครื่องกับร้าน';
  static const String howToEnrol =
      'การดูรายการเครื่องและออกรหัสผูกเครื่องต้องทำจากเครื่องที่ผูกกับร้านแล้ว '
      'ขอรหัสผูกเครื่องจากหน้า "จัดการเครื่อง" ของเครื่องที่ผูกไว้แล้ว แล้วกด "ผูกเครื่องนี้"';
  static const String noEnrolledDeviceLeft =
      'หากร้านไม่เหลือเครื่องที่ผูกไว้เลย (เช่น ล้างข้อมูลเบราว์เซอร์หรือเครื่องหาย) '
      'กรุณาติดต่อผู้ดูแลระบบเพื่อขอรหัสผูกเครื่องใหม่';
  static const String signInAgain =
      'เบราว์เซอร์นี้ผูกเครื่องแล้ว แต่การเข้าสู่ระบบครั้งนี้ทำก่อนผูกเครื่อง '
      'กรุณาออกจากระบบแล้วเข้าสู่ระบบใหม่';

  @override
  Widget build(BuildContext context) {
    final children = hasDeviceToken
        ? <Widget>[
            const Text(
              signInAgain,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 16),
            AppButton(
              label: 'ออกจากระบบ',
              icon: Icons.logout,
              onPressed: () => context.read<AuthCubit>().logout(),
            ),
          ]
        : <Widget>[
            const Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            const Text(howToEnrol, textAlign: TextAlign.center),
            const SizedBox(height: 8),
            const Text(noEnrolledDeviceLeft, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            AppButton(
              label: 'ผูกเครื่องนี้',
              icon: Icons.qr_code_scanner,
              onPressed: () => DeviceEnrolmentDialog.show(context),
            ),
          ];
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.phonelink_lock, size: 48, color: Theme.of(context).colorScheme.primary),
              const SizedBox(height: 12),
              ...children,
            ],
          ),
        ),
      ),
    );
  }
}

// ════════════════════════════════════════════════════════════════════════
// Dialog 1: Create Device & Generate Code
// ════════════════════════════════════════════════════════════════════════

class _CreateDeviceDialog extends StatefulWidget {
  const _CreateDeviceDialog();

  @override
  State<_CreateDeviceDialog> createState() => _CreateDeviceDialogState();
}

class _CreateDeviceDialogState extends State<_CreateDeviceDialog> {
  final _labelController = TextEditingController();
  String _role = 'pos';
  bool _busy = false;
  String? _errorMessage;

  @override
  void dispose() {
    _labelController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final label = _labelController.text.trim();
    if (label.isEmpty) {
      setState(() => _errorMessage = 'กรุณากรอกชื่อเรียกเครื่อง');
      return;
    }

    setState(() {
      _busy = true;
      _errorMessage = null;
    });

    try {
      final repo = context.read<DevicesRepository>();
      final result = await repo.createDevice(label: label, role: _role);
      if (!mounted) return;
      Navigator.of(context).pop(result);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _errorMessage = ServerErrorResolver.resolveCounterError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    // iPad keyboard: scroll the field into view above it.
    return InstantKeyboardInset(child: AlertDialog(
      scrollable: true,
      title: Row(
        children: [
          Icon(Icons.add_to_queue, color: Theme.of(context).colorScheme.primary),
          SizedBox(width: 10),
          Flexible(
            child: Text('ออกรหัสผูกเครื่องใหม่', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'เลือกลักษณะการใช้งานของเครื่องที่ต้องการผูก:',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 12),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(
                  value: 'pos',
                  label: Text('เครื่องขาย (POS)'),
                  icon: Icon(Icons.point_of_sale),
                ),
                ButtonSegment(
                  value: 'backoffice',
                  label: Text('Backoffice'),
                  icon: Icon(Icons.computer),
                ),
              ],
              selected: {_role},
              onSelectionChanged:
                  _busy ? null : (s) => setState(() => _role = s.first),
            ),
            const SizedBox(height: 10),
            Text(
              _role == 'pos'
                ? 'สำหรับคิดเงิน เปิดลิ้นชัก พิมพ์ใบเสร็จ และขายสินค้าออฟไลน์ (มีได้ 1 เครื่องต่อร้าน)'
                : 'สำหรับจัดการสต็อก อะไหล่ สั่งซื้อ ดูรายงาน หรือทำเอกสารหลังร้าน',
              style: TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.7)),
            ),
            const SizedBox(height: 16),
            AppTextField(
              label: 'ชื่อเรียกเครื่อง',
              hint: 'เช่น เคาน์เตอร์หน้าร้าน 1, โน้ตบุ๊กหลังร้าน',
              controller: _labelController,
              enabled: !_busy,
            ),
            if (_errorMessage != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppColors.error.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Row(
                  children: [
                    Icon(Icons.error_outline, color: AppTones.of(context).danger, size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _errorMessage!,
                        style: TextStyle(color: AppTones.of(context).danger, fontSize: 13),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('ยกเลิก'),
        ),
        AppButton(
          label: _busy ? 'กำลังสร้างรหัส...' : 'สร้างรหัสผูกเครื่อง',
          onPressed: _busy ? null : _submit,
        ),
      ],
    ));
  }
}

// ════════════════════════════════════════════════════════════════════════
// Dialog 2: Display Generated Enrolment Code
// ════════════════════════════════════════════════════════════════════════

class _EnrolCodeDisplayDialog extends StatelessWidget {
  final DeviceModel device;
  final String enrolCode;

  const _EnrolCodeDisplayDialog({
    required this.device,
    required this.enrolCode,
  });

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.vpn_key, color: AppTones.of(context).success),
          SizedBox(width: 10),
          Flexible(
            child: Text('รหัสผูกเครื่องของคุณ', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Text(
              'สำหรับเครื่อง #${device.deviceNo.toString().padLeft(2, '0')} (${device.label})',
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
              decoration: BoxDecoration(
                color: Colors.grey.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.3)),
              ),
              child: SelectableText(
                enrolCode,
                style: TextStyle(
                  fontSize: 34,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 6,
                  fontFamily: 'monospace',
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
            ),
            const SizedBox(height: 14),
            // One labelled button — the caption used to sit beside a bare
            // icon and was the part people tapped.
            Tooltip(
              message: 'คัดลอกรหัส',
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)),
                icon: const Icon(Icons.copy),
                label: const Text('คัดลอกรหัสผูกเครื่อง'),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: enrolCode));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('คัดลอกรหัสผูกเครื่องเรียบร้อยแล้ว')),
                  );
                },
              ),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.amber.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Icon(Icons.timer_outlined, color: AppTones.of(context).warning, size: 20),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      // #462 เจ้าของโปรเจกต์รับรอง 2026-10-07 — เดิม "6 หลัก" ไม่ตรงกับโค้ด 8 ตัวอักษร hex ที่ server ออกจริง
                      // (devices.service.ts createIn)
                      'นำรหัส 8 ตัวอักษรนี้ไปกรอกที่หน้าผูกเครื่องของเบราว์เซอร์เป้าหมาย รหัสนี้มีอายุ 15 นาที',
                      style: TextStyle(fontSize: 13, height: 1.4),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        AppButton(
          label: 'รับทราบ / ปิดหน้าต่าง',
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }
}

// ════════════════════════════════════════════════════════════════════════
// Dialog 3: Retire Device with Physical Cash & Force Option
// ════════════════════════════════════════════════════════════════════════

class _RetireDeviceDialog extends StatefulWidget {
  final DeviceModel device;

  const _RetireDeviceDialog({required this.device});

  @override
  State<_RetireDeviceDialog> createState() => _RetireDeviceDialogState();
}

class _RetireDeviceDialogState extends State<_RetireDeviceDialog> {
  final _cashController = TextEditingController();
  final _noteController = TextEditingController();
  bool _force = false;
  bool _busy = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    // If device has unsynced ops, pre-check force option
    if (widget.device.unsyncedOps > 0) {
      _force = true;
    }
  }

  @override
  void dispose() {
    _cashController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final cashText = _cashController.text.trim();
    double? physicalCash;
    if (cashText.isNotEmpty) {
      physicalCash = double.tryParse(cashText);
      if (physicalCash == null || physicalCash < 0) {
        setState(() => _errorMessage = 'ยอดเงินสดต้องเป็นตัวเลขที่ถูกต้องและไม่ติดลบ');
        return;
      }
    }

    if (_force && _noteController.text.trim().isEmpty) {
      setState(() => _errorMessage = 'กรุณาระบุเหตุผลในการบังคับปลดเครื่อง');
      return;
    }

    setState(() {
      _busy = true;
      _errorMessage = null;
    });

    try {
      final repo = context.read<DevicesRepository>();
      await repo.retireDevice(
        deviceId: widget.device.id,
        physicalCash: physicalCash,
        force: _force ? true : null,
        note: _force ? _noteController.text.trim() : null,
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      final msg = ServerErrorResolver.resolveCounterError(e);
      setState(() {
        _busy = false;
        _errorMessage = msg;
        // If server complained about unsynced ops, enable force toggle
        if (e is PosException && e.code == 'DEVICE_HAS_UNSYNCED_OPS') {
          _force = true;
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final device = widget.device;

    // iPad keyboard: keep the focused field in view above it.
    return InstantKeyboardInset(child: AlertDialog(
      title: Row(
        children: [
          Icon(Icons.warning_amber_rounded, color: AppTones.of(context).danger),
          const SizedBox(width: 10),
          Flexible(
            child: Text('ปลดระวางเครื่อง #${device.deviceNo.toString().padLeft(2, '0')}',
                style: const TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'คุณแน่ใจหรือไม่ว่าต้องการปลดระวางเครื่อง "${device.label}"?',
                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              Text(
                'เมื่อปลดระวางแล้ว เครื่องนี้จะไม่สามารถเข้าสู่ระบบหรือทำรายการขายได้อีก '
                'หากต้องการเชื่อมต่อใหม่ในอนาคต จะต้องออกรหัสผูกเครื่องใหม่และได้เลขเครื่องใหม่ (กฎ F8)',
                style: TextStyle(fontSize: 13, color: AppTones.of(context).muted, height: 1.4),
              ),
              const SizedBox(height: 16),

              // If POS device, prompt for physical cash in case drawer is open
              if (device.isPos) ...[
                AppTextField.numeric(
                  label: 'ยอดเงินสดนับจริงในลิ้นชัก (บาท)',
                  hint: 'กรอกเฉพาะกรณีมีกะเปิดค้างอยู่บนเครื่องนี้',
                  controller: _cashController,
                  enabled: !_busy,
                ),
                const SizedBox(height: 12),
              ],

              // Warning and Force Retire option
              if (device.unsyncedOps > 0 || _force) ...[
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.error.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: AppColors.error.withValues(alpha: 0.3)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.error_outline, color: AppTones.of(context).danger, size: 18),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              device.unsyncedOps > 0
                                  ? 'เครื่องนี้ยังมีรายการขายค้างส่ง ${device.unsyncedOps} รายการ'
                                  : 'บังคับปลดระวางเครื่อง',
                              style: TextStyle(
                                color: AppTones.of(context).danger,
                                fontWeight: FontWeight.bold,
                                fontSize: 13,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      const Text(
                        'หากไม่สามารถต่อเน็ตเพื่อส่งรายการค้างได้ สามารถเลือก "บังคับปลดเครื่อง" '
                        // agent ร่าง — owner approval
                        'ระบบจะปิดเครื่องและส่งเรื่องไปยังหน้า "รอเจ้าของ"',
                        style: TextStyle(fontSize: 13, height: 1.4),
                      ),
                      InkWell(
                        onTap: _busy ? null : () => setState(() => _force = !_force),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Row(
                            children: [
                              Checkbox(
                                value: _force,
                                onChanged: _busy ? null : (v) => setState(() => _force = v ?? false),
                                activeColor: AppTones.of(context).danger,
                              ),
                              const SizedBox(width: 4),
                              const Expanded(
                                child: Text(
                                  'ยืนยันบังคับปลดเครื่องแม้มีรายการค้าง',
                                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (_force)
                        AppTextField(
                          label: 'เหตุผลในการบังคับปลดเครื่อง (จำเป็น)',
                          hint: 'เช่น เครื่องเสียหายเปิดไม่ติด, ลงวินโดว์ใหม่',
                          controller: _noteController,
                          enabled: !_busy,
                        ),
                    ],
                  ),
                ),
              ],

              if (_errorMessage != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppColors.error.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.error_outline, color: AppTones.of(context).danger, size: 18),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _errorMessage!,
                          style: TextStyle(color: AppTones.of(context).danger, fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: const Text('ยกเลิก'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(context).colorScheme.error,
            foregroundColor: Theme.of(context).colorScheme.onError,
          ),
          onPressed: _busy ? null : _submit,
          child: Text(_busy ? 'กำลังปลดเครื่อง...' : 'ยืนยันปลดระวางเครื่อง'),
        ),
      ],
    ));
  }
}
