// SettingsScreen — Settings hub (ported from pos/SettingsScreen.jsx + ExportCSV.jsx).
//
// Sub-tabs:
//   ⚙ ทั่วไป       — shop info form → SettingsRepository.updateSettings
//   บัญชีรับเงิน QR — the shop's QR payment accounts (PaymentAccountsSection,
//                     widgets/payment_accounts_settings.dart; owner 2026-10-10)
//   🎨 ธีม          — dark/light toggle via ThemeModeCubit
//   💾 สำรอง/กู้คืน — backup (snapshotRepo.exportSnapshot → .json file) /
//                     restore (importLegacyBackup; reload after) — on the API
//                     build the file goes to the server instead
//                     (OwnerImportRepository, POST /backup/import)
//   📤 ส่งออก CSV   — sales summary / sales detail / inventory CSV exporters
//                     (ALWAYS via csvSafe), ported from ExportCSV.jsx.
//
// File save: no share_plus dep. On native, exports are written to the app
// documents directory and the saved path is shown to the user; on the web a
// browser download is triggered (see core/utils/file_export.dart).
// Restore picks the exported .json with file_picker (web incl. iPad Safari,
// Android, iOS) and validates it via core/utils/backup_file.dart.

import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';

import '../../core/network/server_error_resolver.dart';
import '../../core/router/app_router.dart';
import '../../core/theme/app_breakpoints.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tones.dart';
import '../../core/utils/backup_file.dart';
import '../../core/utils/backup_pick_options.dart';
import '../../core/utils/csv_safe.dart';
import '../../core/utils/dates.dart';
import '../../core/utils/file_export.dart';
import '../../core/utils/money.dart';
import '../../core/utils/tax_identity.dart';
import '../../data/db/database.dart';
import '../../data/repositories/customers_repository.dart';
import '../../data/repositories/offline_pin_repository.dart';
import '../../data/repositories/owner_import_repository.dart';
import '../../data/repositories/products_repository.dart';
import '../../data/repositories/sales_repository.dart';
import '../../data/repositories/settings_repository.dart';
import '../../data/repositories/snapshot_repository.dart';
import '../../data/repositories/suppliers_repository.dart';
import '../../domain/models/aggregates.dart';
import '../blocs/auth_cubit.dart';
import '../widgets/app_button.dart';
import '../widgets/app_card.dart';
import '../widgets/app_text_field.dart';
import '../widgets/device_enrolment_dialog.dart';
import '../widgets/font_scale_controller.dart';
import '../widgets/login_dialog.dart';
import '../widgets/offline_pin_setup_dialog.dart';
import '../widgets/payment_accounts_settings.dart';
import '../widgets/sales_tax_report_section.dart';
import '../widgets/sync_status_builder.dart';
import '../widgets/thai_format.dart';
import '../widgets/theme_controller.dart';
import '../blocs/ui_zoom_cubit.dart';

// Week-boundary key (today − 7d, yyyy-MM-dd) — matches the db.js slice.
// todayKey()/monthKey() come from core/utils/dates.dart.
String _weekStr() => dateKey(DateTime.now().subtract(const Duration(days: 7)));

/// "File saved" dialog shared by the backup + CSV export tabs. [path] is null
/// on the web (the browser handled the download); native shows the saved
/// filesystem path with a copy-to-clipboard action.
Future<void> _showSavedFileDialog(
  BuildContext context, {
  required String title,
  required String? path,
  required String filename,
}) async {
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: path == null
            ? [
                Text('ดาวน์โหลดไฟล์ "$filename" แล้ว'),
                const SizedBox(height: 8),
                const Text(
                  'ดูในโฟลเดอร์ดาวน์โหลดของเบราว์เซอร์',
                  style: TextStyle(fontSize: 12),
                ),
              ]
            : [
                const Text('บันทึกไฟล์ไว้ที่:'),
                const SizedBox(height: 8),
                SelectableText(
                  path,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                ),
              ],
      ),
      actions: [
        if (path != null)
          TextButton(
            onPressed: () => Clipboard.setData(ClipboardData(text: path)),
            child: const Text('คัดลอกที่อยู่'),
          ),
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('ตกลง'),
        ),
      ],
    ),
  );
}

// ── CSV builder (BOM + csvSafe + quote-escape) — matches downloadCSV ──
String _buildCsv(List<List<dynamic>> rows) {
  const bom = '﻿';
  final body = rows
      .map((r) {
        return r
            .map((cell) {
              final str = csvSafe(cell);
              if (str.contains(',') ||
                  str.contains('"') ||
                  str.contains('\n')) {
                return '"${str.replaceAll('"', '""')}"';
              }
              return str;
            })
            .join(',');
      })
      .join('\r\n');
  return bom + body;
}

/// Saves [rows] as a CSV file and says where it went; an error goes to a
/// snackbar.
Future<void> _downloadCsv(
  BuildContext context,
  List<List<dynamic>> rows,
  String filename, {
  VoidCallback? onSaved,
}) async {
  try {
    final csv = _buildCsv(rows);
    final path = await exportTextFile(filename: filename, content: csv);
    if (!context.mounted) return;
    onSaved?.call();
    await _showSavedFileDialog(
      context,
      title: 'ดาวน์โหลดสำเร็จ',
      path: path,
      filename: filename,
    );
  } catch (e) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('เกิดข้อผิดพลาด: $e')));
  }
}

/// `/sales-tax` — the export tab's [SalesTaxReportSection] on its own page.
class SalesTaxScreen extends StatelessWidget {
  const SalesTaxScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: AppCard(
              child: SalesTaxReportSection(
                onDownloadCsv: (rows, filename) =>
                    _downloadCsv(context, rows, filename),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  // (key, label, icon) — matches JS TABS + account tab for device enrolment & auth.
  static const _tabs = [
    ('general', 'ทั่วไป', Icons.settings_outlined),
    ('account', 'บัญชี / ผูกเครื่อง', Icons.lock_outline),
    ('qr', 'บัญชีรับเงิน QR', Icons.qr_code_2), // เจ้าของรับรอง 2026-10-10
    ('theme', 'ธีม', Icons.palette_outlined),
    ('backup', 'สำรอง/กู้คืน', Icons.save_outlined),
    ('export', 'ส่งออก CSV', Icons.file_download_outlined),
  ];

  String _subTab = 'general';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // ── Tab bar ──
          Material(
            color: theme.colorScheme.surface,
            child: Container(
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: theme.dividerColor)),
              ),
              // Phone and iPad portrait: all six tabs stay visible as chips on
              // two lines — a sideways strip hid backup/export.
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final phone = constraints.maxWidth < 900;
                  final buttons = [
                    for (final t in _tabs)
                      _TabButton(
                        label: t.$2,
                        icon: t.$3,
                        active: _subTab == t.$1,
                        chip: phone,
                        onTap: () => setState(() => _subTab = t.$1),
                      ),
                  ];
                  if (phone) {
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                      child: Wrap(spacing: 8, runSpacing: 8, children: buttons),
                    );
                  }
                  return SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(children: buttons),
                  );
                },
              ),
            ),
          ),
          // ── Content ──
          Expanded(
            child: switch (_subTab) {
              'general' => const _GeneralTab(),
              'account' => const _AccountTab(),
              'qr' => const _ContentPane(
                title: 'บัญชีรับเงิน QR', // เจ้าของรับรอง 2026-10-10
                subtitle: 'บัญชีที่ลูกค้าสแกนจ่ายเงินตอนคิดเงิน', // owner-ratified 2026-10-12
                children: [PaymentAccountsSection()],
              ),
              'theme' => const _ThemeTab(),
              'backup' => const _BackupTab(),
              'export' => const _ExportTab(),
              _ => const SizedBox.shrink(),
            },
          ),
        ],
      ),
    );
  }
}

class _TabButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool active;
  final VoidCallback onTap;

  /// Phone: a bordered chip (in a Wrap) instead of an underlined tab.
  final bool chip;
  const _TabButton({
    required this.label,
    required this.icon,
    required this.active,
    required this.onTap,
    this.chip = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = active
        ? theme.colorScheme.onSurface
        : theme.colorScheme.secondary;
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 18, color: color),
        const SizedBox(width: 6),
        Text(
          label,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
      ],
    );
    if (chip) {
      final shape = RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: BorderSide(
          color: active ? theme.colorScheme.primary : theme.dividerColor,
          width: active ? 2 : 1,
        ),
      );
      return Material(
        color: active
            ? theme.colorScheme.primary.withValues(alpha: 0.12)
            : theme.colorScheme.surface,
        shape: shape,
        child: InkWell(
          customBorder: shape,
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(horizontal: 14),
            // widthFactor 1: hug the label inside the Wrap, not fill the row.
            child: Center(
              widthFactor: 1,
              heightFactor: 1,
              child: content,
            ),
          ),
        ),
      );
    }
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: active ? theme.colorScheme.primary : Colors.transparent,
              width: 3,
            ),
          ),
        ),
        child: content,
      ),
    );
  }
}

// Shared content scroll wrapper (maxWidth 820, padding) — matches stS.content.
class _ContentPane extends StatelessWidget {
  final String title;

  /// One plain line under the title saying what this tab is for.
  final String? subtitle;
  final List<Widget> children;
  const _ContentPane({
    required this.title,
    this.subtitle,
    required this.children,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final side = AppBreakpoints.isPhone(constraints.maxWidth) ? 16.0 : 28.0;
        return SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(side, 24, side, 28),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(bottom: 20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        if (subtitle != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            subtitle!,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.secondary,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  ...children,
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Text with a trailing button: side by side when there is room, the button
/// on its own right-aligned line when narrow (a phone, or a zoomed screen) so
/// the text is never squeezed to a sliver.
class _ActionRow extends StatelessWidget {
  final Widget? leading;
  final Widget body;
  final Widget action;
  const _ActionRow({this.leading, required this.body, required this.action});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final head = [
          if (leading != null) ...[leading!, const SizedBox(width: 12)],
        ];
        if (constraints.maxWidth >= 480) {
          return Row(
            children: [
              ...head,
              Expanded(child: body),
              const SizedBox(width: 12),
              action,
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ...head,
                Expanded(child: body),
              ],
            ),
            const SizedBox(height: 12),
            Align(alignment: Alignment.centerRight, child: action),
          ],
        );
      },
    );
  }
}

/// Why a control above is greyed out while the link is down — the same
/// refusal sentence the action itself shows.
class _OfflineNote extends StatelessWidget {
  final String text;
  const _OfflineNote(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.cloud_off,
            size: 18,
            color: AppTones.of(context).warning,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              // The amber icon carries the warning; the sentence itself uses
              // the theme's text colour so it reads in light and dark mode
              // (amber text on the off-white/navy surfaces is too faint).
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurface,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final String text;
  const _SectionTitle(this.text);
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            text,
            style: theme.textTheme.labelLarge?.copyWith(
              fontWeight: FontWeight.w700,
              color: theme.colorScheme.secondary,
            ),
          ),
          const SizedBox(height: 8),
          Divider(height: 1, color: theme.dividerColor),
        ],
      ),
    );
  }
}

// ════════════════════════════════════════════════════════════════════════
// ACCOUNT & DEVICE ENROLMENT (ADR-0004)
// ════════════════════════════════════════════════════════════════════════

class _AccountTab extends StatelessWidget {
  const _AccountTab();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final authState = context.watch<AuthCubit>().state;
    final cubit = context.read<AuthCubit>();

    final user = authState is Authenticated ? authState.user : null;
    final isAuthed = user != null;
    final deviceToken = authState is Authenticated
        ? authState.deviceToken
        : (authState is Unauthenticated ? authState.deviceToken : null);
    final isPos = authState is Authenticated
        ? authState.isPos
        : (authState is Unauthenticated ? authState.isPos : false);

    return _ContentPane(
      title: 'บัญชีผู้ใช้และการผูกเครื่อง',
      // owner-ratified 2026-10-12
      subtitle:
          'ผู้ที่เข้าสู่ระบบ บทบาทของเครื่องนี้ และ PIN สำหรับขายตอนออฟไลน์',
      children: [
        // ── 1. User Account ──
        const _SectionTitle('ข้อมูลผู้ใช้งาน'),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _ActionRow(
                leading: CircleAvatar(
                  radius: 24,
                  backgroundColor: theme.colorScheme.primary.withValues(
                    alpha: 0.15,
                  ),
                  child: Icon(
                    isAuthed ? Icons.person : Icons.person_outline,
                    color: theme.colorScheme.primary,
                    size: 28,
                  ),
                ),
                body: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          isAuthed
                              ? (user.displayName ?? user.username)
                              : 'ยังไม่ได้เข้าสู่ระบบ',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: isAuthed
                                ? AppColors.success.withValues(alpha: 0.1)
                                : Colors.grey.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            isAuthed
                                ? 'บทบาท: ${user.role}'
                                : 'โหมดออฟไลน์ / แขก',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: isAuthed
                                  ? AppTones.of(context).success
                                  : AppTones.of(context).muted,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      isAuthed
                          // agent ร่าง — owner approval (both lines)
                          ? 'ชื่อผู้ใช้: ${user.username}'
                          : 'ตอนนี้ใช้ข้อมูลที่เก็บอยู่ในเครื่องนี้',
                      style: TextStyle(
                        fontSize: 13,
                        color: AppTones.of(context).muted,
                      ),
                    ),
                  ],
                ),
                action: isAuthed
                    ? AppButton.secondary(
                        label: 'ออกจากระบบ',
                        icon: Icons.logout,
                        onPressed: () => cubit.logout(),
                      )
                    : AppButton(
                        label: 'เข้าสู่ระบบ',
                        icon: Icons.login,
                        onPressed: () => LoginDialog.show(context),
                      ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),

        // ── 2. Device Role & Enrolment ──
        const _SectionTitle('บทบาทและการผูกเครื่อง'),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                // agent ร่าง — owner approval
                'แต่ละร้านมีเครื่อง POS สำหรับขายของและบันทึกเงินสดหน้าร้านได้ 1 เครื่อง เครื่องอื่นเป็นเครื่องจัดการทั่วไป (Backoffice) สำหรับจัดการสต็อกและเอกสาร',
                style: TextStyle(
                  fontSize: 13,
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.7),
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: isPos
                      ? AppColors.success.withValues(alpha: 0.08)
                      : (deviceToken != null
                            ? theme.colorScheme.primary.withValues(alpha: 0.08)
                            : Colors.grey.withValues(alpha: 0.08)),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: isPos
                        ? AppColors.success.withValues(alpha: 0.3)
                        : (deviceToken != null
                              ? theme.colorScheme.primary.withValues(alpha: 0.3)
                              : Colors.grey.withValues(alpha: 0.3)),
                  ),
                ),
                child: _ActionRow(
                  leading: Icon(
                    isPos
                        ? Icons.check_circle
                        : (deviceToken != null
                              ? Icons.computer
                              : Icons.warning_amber_rounded),
                    color: isPos
                        ? AppTones.of(context).success
                        : (deviceToken != null
                              ? theme.colorScheme.primary
                              : AppTones.of(context).warning),
                    size: 24,
                  ),
                  body: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        isPos
                            // agent ร่าง — owner approval
                            ? 'เครื่องนี้คือเครื่อง POS หน้าร้าน'
                            : (deviceToken != null
                                  ? 'เครื่องนี้คือเครื่องจัดการทั่วไป (Backoffice)'
                                  : 'เครื่องนี้ยังไม่ได้ผูกกับระบบ (โหมดทั่วไป)'),
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        deviceToken != null
                            // agent ร่าง — owner approval (both lines)
                            ? 'รหัสประจำเครื่อง: ${deviceToken.substring(0, deviceToken.length > 16 ? 16 : deviceToken.length)}...'
                            : 'เบราว์เซอร์นี้ยังไม่มีรหัสประจำเครื่อง',
                        style: TextStyle(
                          fontSize: 13,
                          color: AppTones.of(context).muted,
                        ),
                      ),
                    ],
                  ),
                  action: deviceToken != null
                      ? AppButton.danger(
                          label: 'ยกเลิกการผูกเครื่อง',
                          icon: Icons.link_off,
                          onPressed: () async {
                            final confirm = await showDialog<bool>(
                              context: context,
                              builder: (ctx) => AlertDialog(
                                title: const Text('ยืนยันยกเลิกการผูกเครื่อง'),
                                content: const Text(
                                  'หากยกเลิกการผูกเครื่องนี้ สิทธิ์ของเครื่อง POS จะถูกถอนออก และต้องให้เจ้าของร้านออกรหัสผูกเครื่องใหม่หากต้องการเชื่อมต่ออีกครั้ง',
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () =>
                                        Navigator.of(ctx).pop(false),
                                    child: const Text('ยกเลิก'),
                                  ),
                                  FilledButton(
                                    style: FilledButton.styleFrom(
                                      backgroundColor: Theme.of(
                                        ctx,
                                      ).colorScheme.error,
                                      foregroundColor: Theme.of(
                                        ctx,
                                      ).colorScheme.onError,
                                    ),
                                    onPressed: () =>
                                        Navigator.of(ctx).pop(true),
                                    child: const Text('ยืนยันถอนการผูกเครื่อง'),
                                  ),
                                ],
                              ),
                            );
                            if (confirm == true) {
                              try {
                                await cubit.clearDeviceEnrolment();
                              } catch (e) {
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        ServerErrorResolver.resolveCounterError(
                                          e,
                                        ),
                                      ),
                                    ),
                                  );
                                }
                              }
                            }
                          },
                        )
                      : AppButton(
                          label: 'ผูกเครื่องขาย (POS)',
                          icon: Icons.qr_code_scanner,
                          onPressed: () => DeviceEnrolmentDialog.show(context),
                        ),
                ),
              ),
              const SizedBox(height: 16),
              const Divider(),
              const SizedBox(height: 12),
              _ActionRow(
                leading: Icon(
                  Icons.devices,
                  color: theme.colorScheme.primary,
                ),
                body: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'จัดการเครื่องทั้งหมดในร้าน',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'ดูรายการเครื่อง, ออกรหัสผูกเครื่องใหม่ (POS/Backoffice), และปลดระวางเครื่อง',
                      style: TextStyle(
                        fontSize: 13,
                        color: AppTones.of(context).muted,
                      ),
                    ),
                  ],
                ),
                action: AppButton(
                  label: 'เปิดหน้าจัดการเครื่อง',
                  icon: Icons.arrow_forward,
                  onPressed: () => context.go(AppRoutes.devices),
                ),
              ),
            ],
          ),
        ),

        // ── 3. Offline PIN (08 §13) ──
        _OfflinePinSection(isPos: isPos),
      ],
    );
  }
}

class _OfflinePinSection extends StatefulWidget {
  const _OfflinePinSection({required this.isPos});

  final bool isPos;

  @override
  State<_OfflinePinSection> createState() => _OfflinePinSectionState();
}

class _OfflinePinSectionState extends State<_OfflinePinSection> {
  int _reloadCount = 0;

  void _reload() {
    if (mounted) {
      setState(() {
        _reloadCount++;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDegraded = context.isDegraded;
    final pinRepo = context.read<OfflinePinRepository>();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 24),
        const _SectionTitle('PIN ออฟไลน์'),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                // agent ร่าง — owner approval
                'PIN สำหรับแคชเชียร์ขายของหน้าร้านเมื่อออฟไลน์ มีอายุ 3 วันนับจากการล็อกอินออนไลน์ครั้งล่าสุด และต้องไม่ซ้ำกับรหัสผ่านบัญชีร้าน',
                style: TextStyle(
                  fontSize: 13,
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.7),
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 16),
              if (!widget.isPos)
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.grey.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: Colors.grey.withValues(alpha: 0.3),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.info_outline,
                        color: AppTones.of(context).muted,
                        size: 20,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'ฟังก์ชัน PIN ออฟไลน์ใช้ได้เฉพาะเครื่องที่ผูกเป็นเครื่อง POS เท่านั้น',
                          style: TextStyle(
                            fontSize: 13,
                            color: AppTones.of(context).muted,
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              else
                FutureBuilder<_PinCardStatus>(
                  key: ValueKey(_reloadCount),
                  future: _loadStatus(pinRepo),
                  builder: (context, snapshot) {
                    final status = snapshot.data;
                    final loading =
                        snapshot.connectionState == ConnectionState.waiting;

                    return Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: status?.isLocked == true
                            ? AppColors.error.withValues(alpha: 0.08)
                            : (status?.isConfigured == true
                                  ? AppColors.success.withValues(alpha: 0.08)
                                  : Colors.grey.withValues(alpha: 0.08)),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: status?.isLocked == true
                              ? AppColors.error.withValues(alpha: 0.3)
                              : (status?.isConfigured == true
                                    ? AppColors.success.withValues(alpha: 0.3)
                                    : Colors.grey.withValues(alpha: 0.3)),
                        ),
                      ),
                      child: _ActionRow(
                        leading: Icon(
                          status?.isLocked == true
                              ? Icons.lock
                              : (status?.isConfigured == true
                                    ? Icons.pin
                                    : Icons.pin_outlined),
                          color: status?.isLocked == true
                              ? AppTones.of(context).danger
                              : (status?.isConfigured == true
                                    ? AppTones.of(context).success
                                    : AppTones.of(context).muted),
                          size: 24,
                        ),
                        body: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              loading
                                  ? 'กำลังตรวจสอบสถานะ PIN...'
                                  : (status?.isLocked == true
                                        ? 'รหัส PIN ถูกล็อก (ใส่ผิดครบ 5 ครั้ง)'
                                        : (status?.isConfigured == true
                                              ? 'ตั้งค่า PIN แล้ว (พร้อมใช้งานออฟไลน์)'
                                              : 'ยังไม่ได้ตั้งค่า PIN ออฟไลน์')),
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 14,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              isDegraded
                                  ? 'ขณะนี้อยู่ในโหมดออฟไลน์ (ตั้งค่าได้เมื่อออนไลน์เท่านั้น)'
                                  : (status?.isLocked == true
                                        ? 'กรุณากดตั้งค่าใหม่เพื่อปลดล็อก'
                                        : (status?.isConfigured == true
                                              ? 'สามารถเข้าสู่ระบบด้วย PIN ได้เมื่อไม่มีอินเทอร์เน็ต'
                                              : 'กดปุ่มเพื่อตั้งค่า PIN 4-6 หลัก')),
                              style: TextStyle(
                                fontSize: 13,
                                color: AppTones.of(context).muted,
                              ),
                            ),
                          ],
                        ),
                        action: AppButton(
                          label: status?.isConfigured == true
                              ? 'เปลี่ยน PIN'
                              : 'ตั้งค่า PIN',
                          icon: Icons.edit,
                          onPressed: isDegraded
                              ? null
                              : () => OfflinePinSetupDialog.show(
                                  context,
                                  onSuccess: _reload,
                                ),
                        ),
                      ),
                    );
                  },
                ),
            ],
          ),
        ),
      ],
    );
  }

  Future<_PinCardStatus> _loadStatus(OfflinePinRepository repo) async {
    final configured = await repo.isPinConfigured();
    final locked = await repo.isLocked();
    final expired = await repo.isExpired();
    return _PinCardStatus(
      isConfigured: configured,
      isLocked: locked,
      isExpired: expired,
    );
  }
}

class _PinCardStatus {
  const _PinCardStatus({
    required this.isConfigured,
    required this.isLocked,
    required this.isExpired,
  });

  final bool isConfigured;
  final bool isLocked;
  final bool isExpired;
}

// ════════════════════════════════════════════════════════════════════════
// GENERAL — shop info form
// ════════════════════════════════════════════════════════════════════════

class _GeneralTab extends StatefulWidget {
  const _GeneralTab();
  @override
  State<_GeneralTab> createState() => _GeneralTabState();
}

class _GeneralTabState extends State<_GeneralTab> {
  final _shopName = TextEditingController();
  final _shopNameEN = TextEditingController();
  final _phone = TextEditingController();
  final _cashierName = TextEditingController();
  final _address = TextEditingController();
  final _taxRate = TextEditingController();
  final _quoteValidDays = TextEditingController();
  final _taxId = TextEditingController();
  final _branchNo = TextEditingController();

  bool _loaded = false;
  bool _saved = false;
  String? _taxIdError;
  String? _branchNoError;

  /// The stored values when the tab opened. An untouched field is neither
  /// validated nor sent, so a legacy value typed before validation existed
  /// never blocks saving the other fields.
  String _loadedTaxId = '';
  String _loadedBranchNo = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final s = await context.read<SettingsRepository>().getSettings();
    if (!mounted) return;
    _shopName.text = s.shopName;
    _shopNameEN.text = s.shopNameEN;
    _phone.text = s.phone ?? '';
    _cashierName.text = s.cashierName ?? '';
    _address.text = s.address ?? '';
    _taxRate.text = _trimNum(s.taxRate);
    _quoteValidDays.text = s.quoteValidDays.toString();
    _taxId.text = _loadedTaxId = s.taxId ?? '';
    _branchNo.text = _loadedBranchNo = s.branchNo ?? '';
    setState(() => _loaded = true);
  }

  static String _trimNum(num v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toString();

  @override
  void dispose() {
    _shopName.dispose();
    _shopNameEN.dispose();
    _phone.dispose();
    _cashierName.dispose();
    _address.dispose();
    _taxRate.dispose();
    _quoteValidDays.dispose();
    _taxId.dispose();
    _branchNo.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (context.isDegraded) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text(settingsOfflineRefusal)));
      return;
    }
    // Validate first: a malformed tax id / branch is refused, never trimmed
    // into shape, and nothing is saved while either is wrong.
    final taxIdEdited = _taxId.text != _loadedTaxId;
    final branchEdited = _branchNo.text != _loadedBranchNo;
    final taxId = taxIdEdited
        ? parseTaxId(_taxId.text)
        : (value: null, error: null);
    final branchNo = branchEdited
        ? parseBranchNo(_branchNo.text)
        : (value: null, error: null);
    setState(() {
      _taxIdError = taxId.error;
      _branchNoError = branchNo.error;
    });
    if (taxId.error != null || branchNo.error != null) return;
    final taxRate = double.tryParse(_taxRate.text.trim()) ?? 7;
    final validDays = int.tryParse(_quoteValidDays.text.trim()) ?? 30;
    try {
      await context.read<SettingsRepository>().updateSettings(
        SettingsRowCompanion(
          shopName: Value(_shopName.text),
          shopNameEN: Value(_shopNameEN.text),
          phone: Value(_phone.text.isEmpty ? null : _phone.text),
          cashierName: Value(
            _cashierName.text.isEmpty ? null : _cashierName.text,
          ),
          address: Value(_address.text.isEmpty ? null : _address.text),
          taxRate: Value(taxRate),
          quoteValidDays: Value(validDays),
          taxId: taxIdEdited ? Value(taxId.value) : const Value.absent(),
          branchNo: branchEdited ? Value(branchNo.value) : const Value.absent(),
        ),
      );
    } catch (e) {
      // #460: on the API build this is `PATCH /settings`, which the server
      // or the link can refuse — the repository hands back a Thai sentence.
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
      return;
    }
    if (!mounted) return;
    setState(() {
      _saved = true;
      // What is stored now is the baseline for "edited" on the next save.
      if (taxIdEdited) _taxId.text = _loadedTaxId = taxId.value ?? '';
      if (branchEdited) _branchNo.text = _loadedBranchNo = branchNo.value ?? '';
    });
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _saved = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) {
      return const Center(child: CircularProgressIndicator());
    }
    return SyncStatusBuilder(
      builder: (context, status, isDegraded) {
        return _ContentPane(
          title: 'ข้อมูลร้านค้า',
          // owner-ratified 2026-10-12
          subtitle: 'ชื่อร้าน ที่อยู่ และค่าที่ใช้พิมพ์บนใบเสร็จและใบเสนอราคา',
          children: [
            AppCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const _SectionTitle('ชื่อและที่อยู่'),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final twoCol = constraints.maxWidth > 480;
                      final fieldW = twoCol
                          ? (constraints.maxWidth - 14) / 2
                          : constraints.maxWidth;
                      return Wrap(
                        spacing: 14,
                        runSpacing: 14,
                        children: [
                          SizedBox(
                            width: fieldW,
                            child: AppTextField(
                              label: 'ชื่อร้าน (TH)',
                              controller: _shopName,
                            ),
                          ),
                          SizedBox(
                            width: fieldW,
                            child: AppTextField(
                              label: 'ชื่อร้าน (EN)',
                              controller: _shopNameEN,
                            ),
                          ),
                          SizedBox(
                            width: fieldW,
                            child: AppTextField(
                              label: 'เบอร์โทร',
                              controller: _phone,
                            ),
                          ),
                          SizedBox(
                            width: fieldW,
                            child: AppTextField(
                              label: 'ชื่อแคชเชียร์ (default)',
                              controller: _cashierName,
                            ),
                          ),
                          SizedBox(
                            width: constraints.maxWidth,
                            child: AppTextField(
                              label: 'ที่อยู่',
                              controller: _address,
                            ),
                          ),
                          SizedBox(
                            width: fieldW,
                            child: AppTextField.numeric(
                              label: 'VAT (%)',
                              controller: _taxRate,
                            ),
                          ),
                          SizedBox(
                            width: fieldW,
                            child: AppTextField.numeric(
                              label: 'ใบเสนอราคา · มีอายุ (วัน)',
                              controller: _quoteValidDays,
                            ),
                          ),
                          // VAT identity (owner 2026-10-23) — agent ร่าง.
                          SizedBox(
                            width: fieldW,
                            child: AppTextField(
                              label: 'เลขประจำตัวผู้เสียภาษี (13 หลัก)',
                              controller: _taxId,
                              keyboardType: TextInputType.number,
                              errorText: _taxIdError,
                            ),
                          ),
                          SizedBox(
                            width: fieldW,
                            child: AppTextField(
                              label: 'สาขา (00000 = สำนักงานใหญ่)',
                              controller: _branchNo,
                              keyboardType: TextInputType.number,
                              errorText: _branchNoError,
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      AppButton(
                        label: 'บันทึกการตั้งค่า',
                        onPressed: isDegraded ? null : _save,
                      ),
                      const SizedBox(width: 12),
                      if (_saved) ...[
                        Icon(
                          Icons.check,
                          size: 18,
                          color: AppTones.of(context).success,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          'บันทึกแล้ว',
                          style: TextStyle(
                            color: AppTones.of(context).success,
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (isDegraded) const _OfflineNote(settingsOfflineRefusal),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

// ════════════════════════════════════════════════════════════════════════
// THEME — dark / light selector + font scale multiplier
// ════════════════════════════════════════════════════════════════════════

class _ThemeTab extends StatelessWidget {
  const _ThemeTab();

  @override
  Widget build(BuildContext context) {
    final mode = context.watch<ThemeModeCubit>().state;
    final isDark = mode == ThemeMode.dark;
    final cards = [
      _ThemeCardData(
        mode: ThemeMode.dark,
        label: 'โหมดมืด', // agent ร่าง — owner approval
        desc: 'พื้นหลังมืด เหมาะสำหรับแสงน้อย',
        bg: const Color(0xFF0B2444),
        fg: const Color(0xFFFFFFFF),
        active: isDark,
      ),
      _ThemeCardData(
        mode: ThemeMode.light,
        label: 'โหมดสว่าง', // agent ร่าง — owner approval
        desc: 'พื้นหลังสว่าง อ่านง่ายสำหรับผู้สูงอายุ',
        bg: const Color(0xFFFFFBF2),
        fg: const Color(0xFF0B2444),
        active: !isDark,
      ),
    ];
    return _ContentPane(
      title: 'ธีมการแสดงผล',
      subtitle: 'สีพื้นหลัง ขนาดตัวอักษร และการขยายหน้าจอ', // owner-ratified 2026-10-12
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 500),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final w = (constraints.maxWidth - 16) / 2;
              return Wrap(
                spacing: 16,
                runSpacing: 16,
                children: [
                  for (final c in cards)
                    SizedBox(
                      width: w,
                      child: _ThemeCard(
                        data: c,
                        onTap: () => context.read<ThemeModeCubit>().set(c.mode),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
        const SizedBox(height: 32),
        // ── Whole-screen zoom (elderly) ──
        const _UiZoomSection(),
        const SizedBox(height: 24),
        // ── Font scale section ──
        const _FontScaleSection(),
      ],
    );
  }
}

class _ThemeCardData {
  final ThemeMode mode;
  final String label;
  final String desc;
  final Color bg;
  final Color fg;
  final bool active;
  _ThemeCardData({
    required this.mode,
    required this.label,
    required this.desc,
    required this.bg,
    required this.fg,
    required this.active,
  });
}

class _ThemeCard extends StatelessWidget {
  final _ThemeCardData data;
  final VoidCallback onTap;
  const _ThemeCard({required this.data, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: data.active
              ? theme.colorScheme.primary.withValues(alpha: 0.08)
              : theme.colorScheme.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: data.active
                ? theme.colorScheme.primary
                : theme.dividerColor,
            width: 2,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              height: 70,
              decoration: BoxDecoration(
                color: data.bg,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: Colors.black.withValues(alpha: 0.1)),
              ),
              alignment: Alignment.center,
              child: Text(
                'ตัวอย่าง',
                style: TextStyle(
                  color: data.fg,
                  fontWeight: FontWeight.w800,
                  fontSize: 16,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              data.label,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              data.desc,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.secondary,
                height: 1.5,
              ),
            ),
            if (data.active) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  Icon(
                    Icons.check,
                    size: 18,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      'ใช้งานอยู่',
                      style: TextStyle(
                        color: theme.colorScheme.primary,
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ── Whole-screen zoom presets (blocs/ui_zoom_cubit.dart, widgets/ui_zoom.dart) ──
class _UiZoomSection extends StatelessWidget {
  const _UiZoomSection();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final requested = context.watch<UiZoomCubit>().state;
    // This screen is itself zoomed: the cap comes from the real window size.
    // UiZoom divides size by z and multiplies devicePixelRatio by z, so
    // size × dpr / the view's own dpr recovers the unzoomed logical size —
    // and reading it through MediaQuery rebuilds this card on window resize.
    final screen =
        MediaQuery.sizeOf(context) *
        MediaQuery.devicePixelRatioOf(context) /
        View.of(context).devicePixelRatio;
    final max = maxUiZoomFor(screen);
    final applied = effectiveUiZoom(screen, requested);

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // agent ร่าง (2026-10-11) — the strings in this card await owner ratification.
          const _SectionTitle('ขยายทั้งหน้าจอ'),
          const SizedBox(height: 4),
          Text(
            'ขยายทุกอย่างบนจอ ทั้งตัวอักษร ปุ่ม และรูป ให้ผู้สูงอายุอ่านง่าย',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.secondary,
            ),
          ),
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, constraints) {
              const gap = 10.0;
              const minCard = 96.0;
              final n = uiZoomLevels.length;
              final perRow = ((constraints.maxWidth + gap) / (minCard + gap))
                  .floor()
                  .clamp(1, n);
              final w = (constraints.maxWidth - gap * (perRow - 1)) / perRow;
              return Wrap(
                spacing: gap,
                runSpacing: gap,
                children: [
                  for (final z in uiZoomLevels)
                    SizedBox(
                      width: w,
                      child: _FontScalePresetCard(
                        label: z == 1.0 ? 'ปกติ' : '${_zoomText(z)} เท่า',
                        icon: z == 1.0 ? Icons.crop_free : Icons.zoom_in,
                        active: (requested - z).abs() < 0.01,
                        // A level this screen cannot reach would look the same
                        // as the cap — grey it out instead.
                        enabled: z <= max + 0.01,
                        onTap: () => context.read<UiZoomCubit>().setZoom(z),
                      ),
                    ),
                ],
              );
            },
          ),
          if (requested > applied + 0.01) ...[
            const SizedBox(height: 12),
            Text(
              'จอนี้ขยายได้สูงสุด ${max.toStringAsFixed(1)} เท่า',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: AppTones.of(context).warning,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

String _zoomText(double z) =>
    z == z.roundToDouble() ? z.toStringAsFixed(0) : z.toStringAsFixed(1);

// ── Font scale preset cards + slider + preview ──
class _FontScaleSection extends StatelessWidget {
  const _FontScaleSection();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final currentScale = context.watch<FontScaleCubit>().state;

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _SectionTitle('ขนาดตัวอักษร'),
          const SizedBox(height: 4),
          // ── Preset cards ──
          LayoutBuilder(
            builder: (context, constraints) {
              final presets = fontScalePresets;
              const gap = 10.0;
              final w =
                  (constraints.maxWidth - gap * (presets.length - 1)) /
                  presets.length;
              return Wrap(
                spacing: gap,
                runSpacing: gap,
                children: [
                  for (final p in presets)
                    SizedBox(
                      width: w,
                      child: _FontScalePresetCard(
                        label: p.label,
                        valueText: '${p.value}x',
                        icon: p.icon,
                        active: (currentScale - p.value).abs() < 0.01,
                        onTap: () =>
                            context.read<FontScaleCubit>().setScale(p.value),
                      ),
                    ),
                ],
              );
            },
          ),
          const SizedBox(height: 20),
          // ── Slider ──
          Row(
            children: [
              Icon(
                Icons.text_decrease,
                size: 20,
                color: theme.colorScheme.secondary,
              ),
              Expanded(
                child: SliderTheme(
                  data: SliderThemeData(
                    inactiveTrackColor: theme.colorScheme.primary.withValues(
                      alpha: 0.2,
                    ),
                    trackHeight: 4,
                    thumbShape: const RoundSliderThumbShape(
                      enabledThumbRadius: 10,
                    ),
                  ),
                  child: Slider(
                    value: currentScale.clamp(0.85, 1.25),
                    min: 0.85,
                    max: 1.25,
                    divisions: 8, // (1.25 - 0.85) / 0.05 = 8
                    onChanged: (v) {
                      // Round to 2 decimal places for clean display
                      final rounded =
                          (v * 20).round() / 20; // snap to 0.05 steps
                      context.read<FontScaleCubit>().setScale(rounded);
                    },
                  ),
                ),
              ),
              Icon(
                Icons.text_increase,
                size: 20,
                color: theme.colorScheme.secondary,
              ),
            ],
          ),
          // ── Scale label ──
          Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              decoration: BoxDecoration(
                color: theme.colorScheme.primary.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: theme.colorScheme.primary.withValues(alpha: 0.3),
                ),
              ),
              child: Text(
                '${currentScale.toStringAsFixed(2)}x',
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 16,
                  color: theme.colorScheme.primary,
                ),
              ),
            ),
          ),
          const SizedBox(height: 20),
          // ── Live preview box ──
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest.withValues(
                alpha: 0.5,
              ),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: theme.dividerColor),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.preview,
                      size: 16,
                      color: theme.colorScheme.secondary,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      'ตัวอย่าง',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: theme.colorScheme.secondary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  'ศรีสุรัตน์ ออโต้พาร์ท',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Srisurart Autopart POS',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.secondary,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    // Expanded, not Spacer: at the largest font the name
                    // wraps instead of pushing the price off a phone.
                    Expanded(
                      child: Text(
                        'น้ำมันเครื่อง 10W-40',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '฿1,250.00',
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 16,
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'สต็อก: 24 ชิ้น · หมวดหมู่: น้ำมัน',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.secondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _FontScalePresetCard extends StatelessWidget {
  final String label;
  final String? valueText;
  final IconData icon;
  final bool active;
  final bool enabled;
  final VoidCallback onTap;
  const _FontScalePresetCard({
    required this.label,
    this.valueText,
    required this.icon,
    required this.active,
    this.enabled = true,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final card = InkWell(
      onTap: enabled ? onTap : null,
      borderRadius: BorderRadius.circular(10),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeInOut,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
        decoration: BoxDecoration(
          color: active
              ? theme.colorScheme.primary.withValues(alpha: 0.1)
              : theme.colorScheme.surfaceContainerHighest.withValues(
                  alpha: 0.5,
                ),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: active ? theme.colorScheme.primary : theme.dividerColor,
            width: active ? 2 : 1,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 22,
              color: active
                  ? theme.colorScheme.primary
                  : theme.colorScheme.secondary,
            ),
            const SizedBox(height: 6),
            Text(
              label,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 13,
                color: active
                    ? theme.colorScheme.primary
                    : theme.colorScheme.onSurface,
              ),
              textAlign: TextAlign.center,
            ),
            if (valueText != null) ...[
              const SizedBox(height: 2),
              Text(
                valueText!,
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 13,
                  color: active
                      ? theme.colorScheme.primary
                      : theme.colorScheme.secondary,
                ),
              ),
            ],
            if (active) ...[
              const SizedBox(height: 4),
              Icon(Icons.check, size: 16, color: theme.colorScheme.primary),
            ],
          ],
        ),
      ),
    );
    return enabled ? card : Opacity(opacity: 0.35, child: card);
  }
}

// ════════════════════════════════════════════════════════════════════════
// BACKUP / RESTORE
// ════════════════════════════════════════════════════════════════════════

class _BackupTab extends StatefulWidget {
  const _BackupTab();
  @override
  State<_BackupTab> createState() => _BackupTabState();
}

class _BackupTabState extends State<_BackupTab> {
  String _mode = 'backup'; // backup | restore

  Map<String, dynamic>? _snapshot; // current export (for record counts)
  bool _loading = true;

  // restore state
  Map<String, dynamic>? _preview; // parsed/validated file ready to restore
  // API build: a picked `.zip` (data.json + images/) is sent as it is; the
  // device does not unpack it, so there is no record-count preview.
  Uint8List? _pickedZip;
  String _pickedName = '';
  bool _exporting = false; // API build: waiting for the server's .zip
  bool _confirmRestore = false;
  bool _importing = false; // API build: waiting for the server's import job
  String? _restoreStatus; // success | error
  String _restoreMsg = '';
  // API build: the owner types the shop's name to confirm a replace.
  String _shopName = '';
  final _confirmName = TextEditingController();

  // 02_API_SCREENS.md §8.1.1 — agent ร่าง, awaiting the owner.
  static const _serverRestoreNote =
      'การนำเข้าจะแทนที่ข้อมูลทั้งหมดของร้านบนเซิร์ฟเวอร์ (สินค้า ลูกค้า ช่าง บิล กะ ฯลฯ) '
      'ด้วยข้อมูลในไฟล์ — ระบบเก็บสำเนาข้อมูลเดิมไว้บนเซิร์ฟเวอร์ก่อนแทนที่ · '
      'ต้องเป็นไฟล์ที่ส่งออกจากระบบนี้เท่านั้น';
  static String _serverRestoreConfirm(String shopName) =>
      'ยืนยันการแทนที่ข้อมูลทั้งร้าน? พิมพ์ชื่อร้าน "$shopName" เพื่อยืนยัน';
  static const _serverRestoreRunning = 'กำลังนำเข้าข้อมูล… กรุณาอย่าปิดหน้านี้';
  // Other devices keep the old rows: a pull brings new and changed rows, but
  // never removes the ones the replace deleted on the server.
  static const _serverRestoreDone =
      'นำเข้าข้อมูลสำเร็จ — เครื่องนี้แสดงข้อมูลใหม่แล้ว · เครื่องอื่นของร้านยังมีข้อมูลเดิมค้างอยู่ในเครื่อง ให้ใช้เครื่องนี้ทำงานต่อ';
  // agent ร่าง (product images 2026-10-10)
  static const _serverExportRunning =
      'กำลังเตรียมไฟล์สำรอง (ข้อมูลและรูปสินค้า)… กรุณาอย่าปิดหน้านี้';
  static const _serverPickHint =
      'รองรับไฟล์ .zip หรือ .json ที่ส่งออกจากระบบนี้เท่านั้น';
  static String _zipLabel(String name, int bytes) =>
      'ไฟล์: $name (${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB) · ข้อมูลและรูปสินค้า';

  /// A `.zip` starts with the local-file-header signature `PK\x03\x04`.
  static bool _isZip(Uint8List b) =>
      b.length >= 4 &&
      b[0] == 0x50 &&
      b[1] == 0x4B &&
      b[2] == 0x03 &&
      b[3] == 0x04;

  static const _serverRestoreDoneReload =
      'นำเข้าข้อมูลสำเร็จ — กรุณารีเฟรชหน้านี้และเครื่องอื่นของร้านเพื่อโหลดข้อมูลใหม่';

  static String _norm(String v) => v.trim();

  bool get _nameConfirmed =>
      _shopName.isNotEmpty && _norm(_confirmName.text) == _norm(_shopName);

  @override
  void dispose() {
    _confirmName.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _loadSnapshot();
  }

  Future<void> _loadSnapshot() async {
    final snapshots = context.read<SnapshotRepository>();
    final settingsRepo = context.read<SettingsRepository>();
    final snap = await snapshots.exportSnapshot();
    final settings = await settingsRepo.getSettings();
    if (!mounted) return;
    setState(() {
      _snapshot = snap;
      _shopName = settings.shopName;
      _loading = false;
    });
  }

  // ── EXPORT ──────────────────────────────────────────────────────────────
  Future<void> _handleExport() async {
    if (context.isDegraded) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('ระบบอยู่ในสถานะออฟไลน์ ไม่สามารถส่งออกไฟล์สำรองได้'),
        ),
      );
      return;
    }
    // API build: the server's backup — data and product pictures, one .zip.
    if (context.read<SnapshotRepository>().restoresViaServer) {
      await _handleServerExport();
      return;
    }
    try {
      final data = await context.read<SnapshotRepository>().exportSnapshot();
      final json = const JsonEncoder.withIndent('  ').convert(data);
      final fileName = 'pos-backup-${todayKey().replaceAll('-', '')}.json';
      final path = await exportTextFile(filename: fileName, content: json);
      if (!mounted) return;
      await _showSavedFileDialog(
        context,
        title: 'ดาวน์โหลดไฟล์ backup สำเร็จ',
        path: path,
        filename: fileName,
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('เกิดข้อผิดพลาด: $e')));
    }
  }

  Future<void> _handleServerExport() async {
    setState(() => _exporting = true);
    try {
      final bytes = await context.read<OwnerImportRepository>().exportBackup();
      final fileName = 'pos-backup-${todayKey().replaceAll('-', '')}.zip';
      final path = await exportBytesFile(
        filename: fileName,
        bytes: bytes,
        mimeType: OwnerImportRepository.zipContentType,
      );
      if (!mounted) return;
      await _showSavedFileDialog(
        context,
        title: 'ดาวน์โหลดไฟล์ backup สำเร็จ',
        path: path,
        filename: fileName,
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'เกิดข้อผิดพลาด: ${ServerErrorResolver.resolveCounterError(e)}',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  // ── RESTORE: pick file → validate → preview → confirm ──────────────────
  Future<void> _pickFile() async {
    try {
      // Must be the first await: on the web the plugin clicks a hidden
      // <input type=file>, which iPad Safari only allows inside the tap.
      // FileType.any — iOS can grey out a custom `.json` filter; the content
      // is validated instead. No window-blur cancel (why: see
      // backup_pick_options_web.dart); on Safari < 16.4 (no `cancel` event)
      // a cancelled pick just never completes — harmless, nothing waits on
      // it. No size cap: a non-text file fails the strict UTF-8 decode at
      // its first bad byte.
      final file = await FilePicker.pickFile(
        type: FileType.any,
        webOptions: backupPickWebOptions,
      );
      if (!mounted || file == null) return;
      final bytes = await file.readAsBytes();
      if (!mounted) return;
      // API build: a .zip goes to the server untouched (the server checks it).
      if (context.read<SnapshotRepository>().restoresViaServer &&
          _isZip(bytes)) {
        setState(() {
          _pickedZip = bytes;
          _pickedName = file.name;
          _preview = null;
          _confirmRestore = false;
          _restoreStatus = null;
          _restoreMsg = '';
        });
        return;
      }
      final data = parseBackupFile(bytes);
      setState(() {
        _pickedZip = null;
        _preview = data;
        _confirmRestore = false;
        _restoreStatus = null;
        _restoreMsg = '';
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _preview = null;
        _pickedZip = null;
        _restoreStatus = 'error';
        _restoreMsg = 'ไม่สามารถอ่านไฟล์ได้: ${_msg(err)}';
      });
    }
  }

  static String _msg(Object e) =>
      e is Exception ? e.toString().replaceFirst('Exception: ', '') : '$e';

  Future<void> _handleRestore() async {
    if (context.isDegraded) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('ระบบอยู่ในสถานะออฟไลน์ ไม่สามารถกู้คืนข้อมูลได้'),
        ),
      );
      return;
    }
    final data = _preview;
    final zip = _pickedZip;
    if (data == null && zip == null) return;
    // API build: the server replaces the shop's data (its pre-flight decides), never Drift.
    final toServer = context.read<SnapshotRepository>().restoresViaServer;
    if (toServer) {
      setState(() {
        _importing = true;
        _confirmRestore = false;
        _restoreStatus = null;
      });
      try {
        final importer = context.read<OwnerImportRepository>();
        final outcome = zip != null
            ? await importer.importBackupFile(
                zip,
                contentType: OwnerImportRepository.zipContentType,
                confirmShopName: _confirmName.text,
              )
            : await importer.importBackup(
                data!,
                confirmShopName: _confirmName.text,
              );
        if (!mounted) return;
        // This device's cache is already emptied and pulled again (when
        // `refreshed`); the counts below are the new data's.
        await _loadSnapshot();
        if (!mounted) return;
        setState(() {
          _restoreStatus = 'success';
          _restoreMsg = outcome.refreshed
              ? _serverRestoreDone
              : _serverRestoreDoneReload;
          _preview = null;
          _pickedZip = null;
          _confirmName.clear();
        });
      } catch (err) {
        if (!mounted) return;
        setState(() {
          _restoreStatus = 'error';
          _restoreMsg =
              'เกิดข้อผิดพลาด: ${ServerErrorResolver.resolveCounterError(err)}';
        });
      } finally {
        if (mounted) setState(() => _importing = false);
      }
      return;
    }
    if (data == null) return;
    try {
      await context.read<SnapshotRepository>().importLegacyBackup(data);
      if (!mounted) return;
      setState(() {
        _restoreStatus = 'success';
        _restoreMsg = 'นำเข้าข้อมูลสำเร็จ — กำลังโหลดหน้าใหม่…';
        _confirmRestore = false;
      });
      // Reload the snapshot record counts so the new dataset is reflected.
      await Future.delayed(const Duration(milliseconds: 1200));
      if (!mounted) return;
      await _loadSnapshot();
      if (!mounted) return;
      setState(() => _preview = null);
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _restoreStatus = 'error';
        _restoreMsg = 'เกิดข้อผิดพลาด: ${_msg(err)}';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    return SyncStatusBuilder(
      builder: (context, status, isDegraded) {
        final meta =
            (_snapshot?['__meta'] as Map?)?.cast<String, dynamic>() ?? {};
        final counts =
            (meta['recordCounts'] as Map?)?.cast<String, dynamic>() ?? {};
        return _ContentPane(
          title: 'สำรอง / กู้คืนข้อมูล',
          // owner-ratified 2026-10-12
          subtitle: 'เก็บสำเนาข้อมูลร้านไว้เป็นไฟล์ หรือนำไฟล์สำรองกลับมาใช้',
          children: [
            // sub-tab bar — restore replaces the shop's data, so it reads as
            // the dangerous choice before it is even opened.
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _SubTabBtn(
                    label: 'สำรองข้อมูล',
                    active: _mode == 'backup',
                    onTap: () => setState(() => _mode = 'backup'),
                  ),
                  _SubTabBtn(
                    label: 'กู้คืนข้อมูล',
                    active: _mode == 'restore',
                    danger: true,
                    onTap: () => setState(() => _mode = 'restore'),
                  ),
                ],
              ),
            ),
            if (_mode == 'backup') ..._backupView(counts, isDegraded),
            if (_mode == 'restore') ..._restoreView(isDegraded),
          ],
        );
      },
    );
  }

  List<Widget> _backupView(Map<String, dynamic> counts, bool isDegraded) {
    final toServer = context.read<SnapshotRepository>().restoresViaServer;
    return [
      const _InfoBox(
        text:
            'ข้อมูลทั้งหมดเก็บในเครื่อง หากล้างข้อมูลหรือเปลี่ยนเครื่อง ข้อมูลจะหาย แนะนำสำรองทุกสัปดาห์',
      ),
      AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _SectionTitle('ข้อมูลปัจจุบัน'),
            _RecordGrid(counts: counts),
            const SizedBox(height: 20),
            Center(
              child: AppButton(
                label: toServer
                    ? 'ดาวน์โหลดไฟล์ backup (.zip)' // agent ร่าง
                    : 'ดาวน์โหลดไฟล์ backup (.json)',
                icon: Icons.download,
                onPressed: isDegraded || _exporting ? null : _handleExport,
              ),
            ),
            if (isDegraded)
              const _OfflineNote(
                'ระบบอยู่ในสถานะออฟไลน์ ไม่สามารถส่งออกไฟล์สำรองได้',
              ),
            if (_exporting) ...[
              const SizedBox(height: 12),
              const Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  SizedBox(width: 8),
                  Flexible(child: Text(_serverExportRunning)),
                ],
              ),
            ],
          ],
        ),
      ),
    ];
  }

  List<Widget> _restoreView(bool isDegraded) {
    // API build: the server replaces the shop's data with the file's, never
    // the local cache directly; the pull after it brings the rows here.
    final toServer = context.read<SnapshotRepository>().restoresViaServer;
    // The offline note only where offline is the actual reason: the restore
    // goes to the server. (The disabled condition below is unchanged.)
    final offline = isDegraded && toServer;
    isDegraded = isDegraded || _importing;
    final pmeta =
        (_preview?['__meta'] as Map?)?.cast<String, dynamic>() ?? const {};
    final pcounts =
        (pmeta['recordCounts'] as Map?)?.cast<String, dynamic>() ?? const {};
    return [
      _InfoBox(
        danger: true,
        text: toServer
            ? _serverRestoreNote
            : 'การกู้คืนจะแทนที่ข้อมูลทั้งหมด — ตรวจสอบไฟล์ให้ถูกต้องก่อนกด "กู้คืน"',
      ),
      if (offline) ...[
        const _OfflineNote('ระบบอยู่ในสถานะออฟไลน์ ไม่สามารถกู้คืนข้อมูลได้'),
        const SizedBox(height: 12),
      ],
      InkWell(
        onTap: isDegraded ? null : _pickFile,
        borderRadius: BorderRadius.circular(6),
        child: AppCard(
          child: Column(
            children: [
              const SizedBox(height: 8),
              // An icon, not the 📁 emoji: on the web an emoji pulls the
              // fallback font from fonts.gstatic.com.
              Icon(
                Icons.upload_file_rounded,
                size: 44,
                color: isDegraded
                    ? AppColors.gray300
                    : Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(height: 8),
              Text(
                'คลิกเพื่อเลือกไฟล์ backup',
                style: Theme.of(
                  context,
                ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              Text(
                toServer
                    ? _serverPickHint
                    : 'รองรับไฟล์ .json ที่ส่งออกจากระบบนี้เท่านั้น',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.secondary,
                ),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
      if (_preview != null || _pickedZip != null) ...[
        const SizedBox(height: 16),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const _SectionTitle('ข้อมูลในไฟล์ที่เลือก'),
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  _pickedZip != null
                      ? _zipLabel(_pickedName, _pickedZip!.length)
                      : 'ร้าน: ${pmeta['shopName'] ?? '—'} · สำรองเมื่อ: ${_fmtExportedAt(pmeta['exportedAt'])}',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
              if (_pickedZip == null) _RecordGrid(counts: pcounts),
              const SizedBox(height: 16),
              if (!_confirmRestore)
                AppButton.danger(
                  label: 'กู้คืนข้อมูลจากไฟล์นี้',
                  fullWidth: true,
                  onPressed: isDegraded
                      ? null
                      : () => setState(() => _confirmRestore = true),
                )
              else
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: AppColors.error.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: AppColors.error, width: 2),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        toServer
                            ? _serverRestoreConfirm(_shopName)
                            : 'ยืนยันการกู้คืน? ข้อมูลปัจจุบันจะถูกแทนที่',
                        style: TextStyle(
                          color: AppTones.of(context).danger,
                          fontWeight: FontWeight.w700,
                          fontSize: 16,
                        ),
                      ),
                      if (toServer) ...[
                        const SizedBox(height: 8),
                        TextField(
                          controller: _confirmName,
                          onChanged: (_) => setState(() {}),
                          decoration: const InputDecoration(
                            labelText: 'ชื่อร้าน',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ],
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: AppButton.danger(
                              label: 'ยืนยัน',
                              onPressed:
                                  isDegraded || (toServer && !_nameConfirmed)
                                  ? null
                                  : _handleRestore,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: AppButton.secondary(
                              label: 'ยกเลิก',
                              onPressed: () =>
                                  setState(() => _confirmRestore = false),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
      if (_importing) ...[
        const SizedBox(height: 12),
        const Row(
          children: [
            SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            SizedBox(width: 8),
            Flexible(child: Text(_serverRestoreRunning)),
          ],
        ),
      ],
      if (_restoreStatus == 'success') ...[
        const SizedBox(height: 12),
        _StatusBanner(success: true, message: _restoreMsg),
      ],
      if (_restoreStatus == 'error') ...[
        const SizedBox(height: 12),
        _StatusBanner(success: false, message: _restoreMsg),
      ],
    ];
  }

  String _fmtExportedAt(dynamic iso) {
    if (iso == null) return '—';
    final d = DateTime.tryParse(iso.toString());
    if (d == null) return '—';
    final l = d.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(l.day)}/${two(l.month)}/${l.year} ${two(l.hour)}:${two(l.minute)}';
  }
}

class _SubTabBtn extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;

  /// Marks the choice that replaces data (restore) in the error colour.
  final bool danger;
  const _SubTabBtn({
    required this.label,
    required this.active,
    required this.onTap,
    this.danger = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dangerTone = AppTones.of(context).danger;
    final accent = danger ? dangerTone : theme.colorScheme.primary;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        constraints: const BoxConstraints(minHeight: 44),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(
          color: active
              ? accent.withValues(alpha: 0.1)
              : theme.colorScheme.surface,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: active
                ? accent
                : (danger
                      ? dangerTone.withValues(alpha: 0.4)
                      : theme.dividerColor),
            width: active ? 2 : 1,
          ),
        ),
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: Text(
            label,
            style: theme.textTheme.labelLarge?.copyWith(
              fontWeight: FontWeight.w700,
              color: danger
                  ? dangerTone
                  : (active
                        ? theme.colorScheme.onSurface
                        : theme.colorScheme.secondary),
            ),
          ),
        ),
      ),
    );
  }
}

class _InfoBox extends StatelessWidget {
  final String text;
  final bool danger;
  const _InfoBox({required this.text, this.danger = false});

  @override
  Widget build(BuildContext context) {
    final color = danger
        ? AppTones.of(context).danger
        : AppTones.of(context).muted;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: danger ? 0.08 : 0.1),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 13,
          height: 1.6,
          color: danger
              ? color
              : Theme.of(context).colorScheme.secondary,
        ),
      ),
    );
  }
}

// 3-column grid of record counts — matches RecordGrid in the JSX.
class _RecordGrid extends StatelessWidget {
  final Map<String, dynamic> counts;
  const _RecordGrid({required this.counts});

  int _n(String k) {
    final v = counts[k];
    if (v is int) return v;
    if (v is num) return v.toInt();
    return 0;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final entries = <List<dynamic>>[
      ['สินค้า', _n('products')],
      ['ลูกค้า', _n('customers')],
      ['บิลขาย', _n('sales')],
      ['ใบสั่งซื้อ', _n('purchaseOrders')],
      ['ซัพพลายเออร์', _n('suppliers')],
      ['สต็อก log', _n('movements')],
      ['ช่าง', _n('mechanics')],
      ['คืนสินค้า', _n('returns')],
      ['ชำระเครดิต', _n('creditPayments')],
      ['ประเภท', _n('categories')],
      ['ลิ้นชัก', _n('cashDrawer')],
      ['ใบเสนอราคา', _n('quotes')],
      ['บิลพัก', _n('parked')],
      ['ประวัติกะ', _n('shiftHistory')],
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        // Two columns on a narrow card so labels like "ซัพพลายเออร์" fit.
        final cols = constraints.maxWidth < 360 ? 2 : 3;
        const gap = 10.0;
        final w = (constraints.maxWidth - gap * (cols - 1)) / cols;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final e in entries)
              SizedBox(
                width: w,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest.withValues(
                      alpha: 0.5,
                    ),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        e[0] as String,
                        style: TextStyle(
                          fontSize: 13,
                          color: theme.colorScheme.secondary,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${e[1]}',
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 22,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _StatusBanner extends StatelessWidget {
  final bool success;
  final String message;
  const _StatusBanner({required this.success, required this.message});

  @override
  Widget build(BuildContext context) {
    final tones = AppTones.of(context);
    final color = success ? tones.success : tones.danger;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color),
      ),
      child: Row(
        children: [
          Icon(
            success ? Icons.check_circle_outline : Icons.error_outline,
            size: 20,
            color: color,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                color: color,
                fontWeight: FontWeight.w700,
                fontSize: 14,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ════════════════════════════════════════════════════════════════════════
// EXPORT CSV (ported from ExportCSV.jsx + SettingsScreen export sub-tab)
// ════════════════════════════════════════════════════════════════════════

class _ExportTab extends StatefulWidget {
  const _ExportTab();
  @override
  State<_ExportTab> createState() => _ExportTabState();
}

class _ExportTabState extends State<_ExportTab> {
  String _range = 'month'; // today | week | month | all | custom
  final _customStart = TextEditingController();
  final _customEnd = TextEditingController();
  String? _exported;

  // Loaded data
  bool _loading = true;
  List<SaleWithItems> _sales = const [];
  List<ProductRow> _products = const [];
  List<CustomerRow> _customers = const [];
  List<SupplierRow> _suppliers = const [];
  double _taxRate = 7;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _customStart.dispose();
    _customEnd.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final salesRepo = context.read<SalesRepository>();
    final productsRepo = context.read<ProductsRepository>();
    final customersRepo = context.read<CustomersRepository>();
    final suppliersRepo = context.read<SuppliersRepository>();
    final settingsRepo = context.read<SettingsRepository>();
    final sales = await salesRepo.getSales();
    final products = await productsRepo.getAll();
    final customers = await customersRepo.getCustomers();
    final suppliers = await suppliersRepo.getSuppliers();
    final settings = await settingsRepo.getSettings();
    if (!mounted) return;
    setState(() {
      _sales = sales;
      _products = products;
      _customers = customers;
      _suppliers = suppliers;
      _taxRate = settings.taxRate;
      _loading = false;
    });
  }

  // db.js filteredSales — by selected range, using ISO yyyy-MM-dd slices.
  List<SaleWithItems> _filteredSales() {
    final today = todayKey();
    final month = monthKey();
    final week = _weekStr();
    final cs = _customStart.text.trim();
    final ce = _customEnd.text.trim();
    return _sales.where((sw) {
      final d = dateKey(sw.sale.date);
      switch (_range) {
        case 'today':
          return d == today;
        case 'week':
          return d.compareTo(week) >= 0;
        case 'month':
          return d.startsWith(month);
        case 'all':
          return true;
        case 'custom':
          return (cs.isEmpty || d.compareTo(cs) >= 0) &&
              (ce.isEmpty || d.compareTo(ce) <= 0);
        default:
          return true;
      }
    }).toList();
  }

  Future<void> _download(
    List<List<dynamic>> rows,
    String filename,
    String exportedKey,
  ) => _downloadCsv(
    context,
    rows,
    filename,
    onSaved: () => setState(() => _exported = exportedKey),
  );

  // ── exportSalesSummary (one row per bill) ──
  Future<void> _exportSummary() async {
    final fs = _filteredSales();
    final custById = {for (final c in _customers) c.id: c};
    final header = [
      'เลขที่ใบเสร็จ',
      'วันที่',
      'เวลา',
      'จำนวนรายการ',
      'ยอดก่อนส่วนลด',
      'ส่วนลด',
      'ยอดรวม',
      'วิธีชำระ',
      'ลูกค้า',
      'เงินรับ',
      'เงินทอน',
    ];
    final rows = <List<dynamic>>[header];
    for (final sw in fs) {
      final s = sw.sale;
      final cust = s.customerId == null ? null : custById[s.customerId];
      final d = s.date;
      rows.add([
        s.receiptNo,
        thaiDateSlash(d),
        thaiTime(d),
        sw.items.length,
        s.subtotal,
        s.discount,
        s.total,
        s.paymentMethod,
        cust != null ? cust.nameTH : 'ลูกค้าทั่วไป',
        s.total, // cashReceived not persisted → fall back to total (db.js)
        0, // change not persisted → 0 (db.js)
      ]);
    }
    await _download(rows, 'sales-summary-${todayKey()}.csv', 'summary');
  }

  // ── exportSalesDetail (one row per item sold) ──
  //
  // PARITY RESTORED with pos/SettingsScreen.jsx exportSalesDetail (ADR-0008).
  // The JSX prefers the cost snapshotted on the line at sale time
  // (`item.cost ?? p?.cost ?? 0`); SaleItems now carries `costAtSale` (schema
  // v2) and saveSale writes it, so this export reads it first and only falls
  // back to the current product cost for older bills.
  //
  // The JSX `?? 0` tail is deliberately NOT reproduced: a line with no cost
  // anywhere leaves the cost cells empty rather than 0, because 0 reads as
  // 100% profit and is indistinguishable from a genuinely free item. The
  // trailing 'ที่มาของต้นทุน' column says which of the three cases each row is,
  // so the figure can be audited in Excel instead of trusted blindly.
  Future<void> _exportDetail() async {
    final fs = _filteredSales();
    final vatDivisor = 1 + _taxRate / 100;
    final prodByPart = {for (final p in _products) p.partNo: p};
    final header = [
      'เลขที่',
      'วันที่',
      'รหัสสินค้า',
      'ชื่อ (EN)',
      'ชื่อ (TH)',
      'ประเภท',
      'จำนวน',
      'ราคา/ชิ้น',
      'รวม',
      'ต้นทุน/ชิ้น',
      'ต้นทุนรวม',
      'กำไร (ไม่รวม VAT)',
      'วิธีชำระ',
      'ที่มาของต้นทุน',
    ];
    final rows = <List<dynamic>>[header];
    for (final sw in fs) {
      final s = sw.sale;
      final d = s.date;
      for (final item in sw.items) {
        final pr = item.partNo == null ? null : prodByPart[item.partNo];
        // Recorded cost wins; today's product cost is only a fallback for bills
        // written before schema v2. See the parity note above.
        final recordedCost = item.costAtSale;
        final unitCost = recordedCost ?? pr?.cost;
        final costSource = recordedCost != null
            ? 'ณ วันที่ขาย'
            : (pr != null ? 'ต้นทุนปัจจุบัน' : 'ไม่มีข้อมูล');
        final cost = unitCost == null ? null : unitCost * item.qty;
        final profit = cost == null
            ? null
            : (item.price / vatDivisor) * item.qty - cost;
        rows.add([
          s.receiptNo,
          thaiDateSlash(d),
          item.partNo ?? '',
          item.name,
          item.nameTH ?? pr?.nameTH ?? '',
          pr?.category ?? '',
          item.qty,
          item.price,
          item.price * item.qty,
          unitCost ?? '',
          cost ?? '',
          profit == null ? '' : (profit * 100).round() / 100,
          s.paymentMethod,
          costSource,
        ]);
      }
    }
    await _download(rows, 'sales-detail-${todayKey()}.csv', 'detail');
  }

  // ── exportInventory (current stock snapshot) ──
  Future<void> _exportInventory() async {
    final header = [
      'รหัสสินค้า',
      'ชื่อ (EN)',
      'ชื่อ (TH)',
      'ประเภท',
      'แบรนด์',
      'ใช้กับรถรุ่น',
      'ราคาขาย',
      'ราคาทุน',
      'สต็อก',
      'สต็อกขั้นต่ำ',
      'สถานะ',
      'ซัพพลายเออร์ถูกที่สุด',
      'ราคาซัพฯถูกที่สุด',
    ];
    final rows = <List<dynamic>>[header];
    for (final pr in _products) {
      final sups = _suppliers.where((s) => s.productId == pr.id).toList();
      SupplierRow? cheapest;
      if (sups.isNotEmpty) {
        cheapest = sups.reduce(
          (a, b) => (a.unitCost + a.freight) < (b.unitCost + b.freight) ? a : b,
        );
      }
      final status = pr.stock == 0
          ? 'หมดสต็อก'
          : pr.stock <= pr.minStock
          ? 'สต็อกต่ำ'
          : 'ปกติ';
      rows.add([
        pr.partNo,
        pr.name,
        pr.nameTH,
        pr.category,
        pr.brand,
        pr.compat ?? '',
        pr.price,
        pr.cost,
        pr.stock,
        pr.minStock,
        status,
        cheapest?.name ?? '',
        cheapest != null ? (cheapest.unitCost + cheapest.freight) : '',
      ]);
    }
    await _download(rows, 'inventory-${todayKey()}.csv', 'inventory');
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final theme = Theme.of(context);
    final fs = _filteredSales();
    final billCount = fs.length;
    final revenue = fs.fold<double>(0, (s, t) => s + t.sale.total);
    final itemCount = fs.fold<int>(0, (s, t) => s + t.items.length);

    final ranges = const [
      ['today', 'วันนี้'],
      ['week', '7 วัน'],
      ['month', 'เดือนนี้'],
      ['all', 'ทั้งหมด'],
      ['custom', 'กำหนดเอง'],
    ];

    return _ContentPane(
      title: 'ส่งออกข้อมูล',
      subtitle:
          'ดาวน์โหลดยอดขายและสต็อกเป็นไฟล์ CSV เปิดใน Excel ได้', // owner-ratified 2026-10-12
      children: [
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const _SectionTitle('ช่วงวันที่'),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final r in ranges)
                    _RangeBtn(
                      label: r[1],
                      active: _range == r[0],
                      onTap: () => setState(() => _range = r[0]),
                    ),
                ],
              ),
              if (_range == 'custom') ...[
                const SizedBox(height: 12),
                // Phone: one field per line so each date is readable.
                LayoutBuilder(
                  builder: (context, constraints) {
                    final start = AppTextField(
                      label: 'ตั้งแต่ (YYYY-MM-DD)',
                      controller: _customStart,
                      hint: 'YYYY-MM-DD',
                      onChanged: (_) => setState(() {}),
                      suffix: _pickDateButton(_customStart),
                    );
                    final end = AppTextField(
                      label: 'ถึงวันที่ (YYYY-MM-DD)',
                      controller: _customEnd,
                      hint: 'YYYY-MM-DD',
                      onChanged: (_) => setState(() {}),
                      suffix: _pickDateButton(_customEnd),
                    );
                    if (constraints.maxWidth < 420) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [start, const SizedBox(height: 12), end],
                      );
                    }
                    return Row(
                      children: [
                        Expanded(child: start),
                        const SizedBox(width: 12),
                        Expanded(child: end),
                      ],
                    );
                  },
                ),
              ],
              const SizedBox(height: 16),
              // Summary bar
              Container(
                decoration: BoxDecoration(
                  border: Border.all(color: theme.dividerColor),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    _SummaryCell(label: 'บิล', value: '$billCount'),
                    _divider(theme),
                    _SummaryCell(label: 'ยอดรวม', value: baht(revenue)),
                    _divider(theme),
                    _SummaryCell(label: 'รายการ', value: '$itemCount'),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              _ExportRow(
                title: 'ยอดขายรายบิล',
                desc: '1 แถว = 1 บิล · เลขที่, วันที่, ยอดรวม, วิธีชำระ',
                meta: '$billCount แถว',
                onTap: _exportSummary,
              ),
              const SizedBox(height: 10),
              _ExportRow(
                title: 'รายการสินค้าที่ขาย',
                desc:
                    '1 แถว = 1 สินค้า · รหัส, จำนวน, ราคา, ต้นทุน, กำไร (คอลัมน์ ที่มาของต้นทุน บอกว่าเป็นต้นทุน ณ วันที่ขาย หรือต้นทุนปัจจุบัน)',
                meta: '$itemCount แถว',
                onTap: _exportDetail,
              ),
              const SizedBox(height: 10),
              _ExportRow(
                title: 'สต็อกปัจจุบัน',
                desc: 'ไม่ขึ้นกับช่วงวันที่ · รหัส, ราคา, สต็อก, ซัพพลายเออร์',
                meta: '${_products.length} รายการ',
                onTap: _exportInventory,
              ),
              if (_exported != null) ...[
                const SizedBox(height: 12),
                _StatusBanner(
                  success: true,
                  message:
                      'ดาวน์โหลดสำเร็จ — เปิดใน Excel (รองรับ UTF-8 + ภาษาไทย)',
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),
        // Owner-approved 2026-10-23: the monthly sales-tax report for ภ.พ.30,
        // next to the other accounting exports and through the same CSV path.
        AppCard(
          child: SalesTaxReportSection(
            onDownloadCsv: (rows, filename) =>
                _download(rows, filename, 'salesTax'),
          ),
        ),
      ],
    );
  }

  Widget _divider(ThemeData theme) =>
      Container(width: 1, height: 44, color: theme.dividerColor);

  /// Calendar button for a custom-range field: writes the picked day into the
  /// field as the same `yyyy-MM-dd` text the owner could type, so
  /// [_filteredSales] reads it exactly as before. Typing still works.
  Widget _pickDateButton(TextEditingController controller) {
    return IconButton(
      icon: const Icon(Icons.calendar_month_rounded),
      tooltip: 'เลือกจากปฏิทิน', // owner-ratified 2026-10-12
      onPressed: () async {
        final now = DateTime.now();
        final first = DateTime(2000);
        final last = DateTime(now.year + 1, 12, 31);
        final typed = DateTime.tryParse(controller.text.trim());
        final initial =
            typed != null && !typed.isBefore(first) && !typed.isAfter(last)
            ? typed
            : now;
        final picked = await showDatePicker(
          context: context,
          initialDate: initial,
          firstDate: first,
          lastDate: last,
        );
        if (picked == null || !mounted) return;
        setState(() {
          controller.text = dateKey(picked);
        });
      },
    );
  }
}

class _RangeBtn extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;
  const _RangeBtn({
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        constraints: const BoxConstraints(minHeight: 44),
        decoration: BoxDecoration(
          color: active
              ? theme.colorScheme.primary
              : theme.colorScheme.surface,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: active ? theme.colorScheme.primary : theme.dividerColor,
          ),
        ),
        // Factor 1: hug the label in the Wrap, not one full-width bar each.
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: Text(
            label,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 14,
              color: active
                  ? theme.colorScheme.onPrimary
                  : theme.colorScheme.secondary,
            ),
          ),
        ),
      ),
    );
  }
}

class _SummaryCell extends StatelessWidget {
  final String label;
  final String value;
  const _SummaryCell({required this.label, required this.value});
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Column(
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                value,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 22,
                  height: 1,
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                color: theme.colorScheme.secondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ExportRow extends StatelessWidget {
  final String title;
  final String desc;
  final String meta;
  final VoidCallback onTap;
  const _ExportRow({
    required this.title,
    required this.desc,
    required this.meta,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: theme.dividerColor),
      ),
      child: _ActionRow(
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              desc,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.secondary,
                height: 1.5,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              meta,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: AppTones.of(context).muted,
              ),
            ),
          ],
        ),
        action: AppButton.secondary(
          label: 'ดาวน์โหลด',
          icon: Icons.download,
          onPressed: onTap,
        ),
      ),
    );
  }
}
