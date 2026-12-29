// Screen for owner review: Outbox ops needing owner attention + Review items.
// Defined in docs/Backend_design/08_PHASE2_SPEC.md §14 and 09_PHASE2_LANES.md §3, §4.2, §6.

import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/intl.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_tones.dart';
import '../../core/theme/app_type.dart';
import '../../core/utils/money.dart';
import '../../data/repositories/review_items_repository.dart';
import '../../data/sync/sync_facade.dart';
import '../../domain/models/review_item.dart';
import '../blocs/review_count_cubit.dart';
import '../widgets/app_button.dart';
import '../widgets/app_card.dart';
import '../widgets/instant_keyboard_inset.dart';
import '../widgets/page_controls.dart';
import '../widgets/status_chip.dart';

class OwnerReviewScreen extends StatefulWidget {
  const OwnerReviewScreen({super.key});

  @override
  State<OwnerReviewScreen> createState() => _OwnerReviewScreenState();
}

class _OwnerReviewScreenState extends State<OwnerReviewScreen> {
  /// The รอตรวจ list is open, not the refused and stuck ones.
  bool _pending = false;

  @override
  Widget build(BuildContext context) {
    SyncFacade? syncFacade;
    try {
      syncFacade = context.read<SyncFacade>();
    } catch (_) {
      syncFacade = null;
    }

    final needsOwnerStream = syncFacade?.needsOwner ?? const Stream.empty();

    return StreamBuilder<List<OutboxOpView>>(
      stream: needsOwnerStream,
      builder: (context, snapshot) {
        final outboxOps = snapshot.data ?? const <OutboxOpView>[];
        final outboxCount = outboxOps.length;

        return Scaffold(
          body: Column(
            children: [
              PageControls(
                actions: [
                  PageChip(
                    selected: !_pending,
                    onTap: () => setState(() => _pending = false),
                    child: Row(
                      spacing: 8,
                      children: [
                        const Text('ถูกปฏิเสธ / ค้าง'),
                        if (outboxCount > 0)
                          Badge.count(
                            count: outboxCount,
                            backgroundColor: AppColors.error,
                          ),
                      ],
                    ),
                  ),
                  PageChip(
                    selected: _pending,
                    onTap: () => setState(() => _pending = true),
                    child: const Text('รอตรวจ'),
                  ),
                ],
              ),
              Expanded(
                child: _pending
                    ? const _PendingReviewItemsTab()
                    : _RejectedAndStuckTab(
                        ops: outboxOps,
                        syncFacade: syncFacade,
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// TAB 1: ถูกปฏิเสธ / ค้าง (From SyncFacade.needsOwner)
// ─────────────────────────────────────────────────────────────────────────────

class _RejectedAndStuckTab extends StatelessWidget {
  final List<OutboxOpView> ops;
  final SyncFacade? syncFacade;

  const _RejectedAndStuckTab({
    required this.ops,
    this.syncFacade,
  });

  String _opTypeThai(String type) {
    switch (type) {
      case 'sale.create':
        return 'ขายสินค้า';
      case 'return.create':
        return 'คืนสินค้า';
      case 'shift.open':
        return 'เปิดกะ';
      case 'shift.close':
        return 'ปิดกะ';
      case 'drawer.entry':
        return 'เงินเข้า/ออกลิ้นชัก';
      case 'customer.create':
        return 'เพิ่มลูกค้า';
      case 'credit_payment.create':
        return 'ชำระหนี้ช่าง';
      default:
        return type;
    }
  }

  Future<void> _handleResend(BuildContext context, OutboxOpView op) async {
    if (syncFacade == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('ระบบซิงค์ยังไม่พร้อมใช้งาน')),
      );
      return;
    }

    try {
      await syncFacade!.resend(op.opId);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('ส่งรายการใหม่แล้ว: ${op.docNo ?? op.opId}'),
            backgroundColor: AppColors.success,
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('เกิดข้อผิดพลาดในการส่งใหม่: $e'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  Future<void> _handleDiscard(BuildContext context, OutboxOpView op) async {
    if (syncFacade == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('ระบบซิงค์ยังไม่พร้อมใช้งาน')),
      );
      return;
    }

    final noteController = TextEditingController();
    final formKey = GlobalKey<FormState>();

    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        // iPad keyboard: scroll the field into view above it.
        return InstantKeyboardInset(child: AlertDialog(
          scrollable: true,
          title: const Text('ยืนยันการทิ้งรายการ'),
          content: Form(
            key: formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'รายการ: ${_opTypeThai(op.type)} ${op.docNo != null ? "(${op.docNo})" : ""}',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                Text(
                  'การทิ้งรายการจะยกเลิกการส่งรายการนี้ไปยังเซิร์ฟเวอร์ กรุณาระบุหมายเหตุหรือเหตุผลประกอบ',
                  style: TextStyle(fontSize: 14.5, color: AppTones.of(context).muted),
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: noteController,
                  autofocus: true,
                  decoration: const InputDecoration(
                    labelText: 'หมายเหตุการทิ้งรายการ *',
                    hintText: 'ระบุเหตุผล เช่น ข้อมูลซ้ำ, ป้อนผิดพลาด',
                    border: OutlineInputBorder(),
                  ),
                  maxLines: 3,
                  validator: (value) {
                    if (value == null || value.trim().isEmpty) {
                      return 'กรุณาระบุหมายเหตุการทิ้งรายการ';
                    }
                    return null;
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('ยกเลิก'),
            ),
            AppButton.danger(
              onPressed: () {
                if (formKey.currentState?.validate() ?? false) {
                  Navigator.of(dialogContext).pop(true);
                }
              },
              label: 'ยืนยันการทิ้ง',
            ),
          ],
        ));
      },
    );

    if (confirmed != true) return;

    final note = noteController.text.trim();
    try {
      final result = await syncFacade!.discard(op.opId, note);
      if (context.mounted) {
        final message = result.serverHasRow
            ? 'ทิ้งรายการแล้ว (เซิร์ฟเวอร์มีข้อมูลนี้อยู่ จะดึงข้อมูลล่าสุดในการซิงค์)'
            : 'ทิ้งรายการและลบข้อมูลในเครื่องเรียบร้อยแล้ว';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(message),
            backgroundColor: AppColors.info,
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('ไม่สามารถทิ้งรายการได้: $e'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (ops.isEmpty) {
      return const _AllClear(
        icon: Icons.check_circle_outline,
        title: 'ไม่มีรายการที่ถูกปฏิเสธหรือค้างส่ง',
        detail: 'ข้อมูลทั้งหมดได้รับการซิงค์เรียบร้อยแล้ว',
      );
    }

    final dateFormat = DateFormat('dd/MM/yyyy HH:mm');

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
      itemCount: ops.length + 1,
      itemBuilder: (context, i) {
        if (i == 0) {
          // owner-ratified 2026-10-12
          return const _ActionHint(
            'รายการเหล่านี้ส่งเข้าระบบไม่สำเร็จ — กด "ส่งใหม่" เพื่อลองอีกครั้ง '
            'หรือ "ทิ้ง" พร้อมหมายเหตุ',
          );
        }
        final index = i - 1;
        final op = ops[index];
        final isRejected = op.status == OutboxOpStatus.rejected;

        final muted = AppType.second.copyWith(color: AppTones.of(context).muted);
        return _ItemSheet(
          head: [
            StatusChip(
              isRejected ? 'ถูกปฏิเสธ' : 'ค้างส่ง',
              tone: isRejected ? StatusTone.danger : StatusTone.warning,
            ),
            Text(_opTypeThai(op.type), style: AppType.name),
            if (op.docNo != null) Text(op.docNo!, style: AppType.name),
          ],
          body: [
            Wrap(
              spacing: 12,
              children: [
                Text('พยายามส่งแล้ว: ${op.attempts} ครั้ง', style: muted),
                Text(dateFormat.format(op.createdAt), style: muted),
              ],
            ),
            if (op.lastMessage != null) Text(op.lastMessage!),
            if (op.lastCode != null)
              Text(
                'รหัสข้อผิดพลาด: ${op.lastCode}',
                style: AppType.second.copyWith(
                  color: AppTones.of(context).danger,
                ),
              ),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: EdgeInsets.zero,
              shape: const Border(),
              title: Text(
                'ดูข้อมูลที่ส่ง', // agent ร่าง — owner approval
                style: muted,
              ),
              children: [
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppTones.of(context).quiet,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    const JsonEncoder.withIndent('  ').convert(op.payload),
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontFamilyFallback: ['Sarabun'],
                      fontSize: 14,
                    ),
                  ),
                ),
              ],
            ),
          ],
          actions: [
            OutlinedButton(
              style: OutlinedButton.styleFrom(
                foregroundColor: AppTones.of(context).danger,
              ),
              onPressed: () => _handleDiscard(context, op),
              child: const Text('ทิ้ง'),
            ),
            AppButton.secondary(
              label: 'ส่งใหม่',
              icon: Icons.refresh,
              onPressed: () => _handleResend(context, op),
            ),
          ],
        );
      },
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// TAB 2: รอตรวจ (From ReviewItemsRepository)
// ─────────────────────────────────────────────────────────────────────────────

class _PendingReviewItemsTab extends StatefulWidget {
  const _PendingReviewItemsTab();

  @override
  State<_PendingReviewItemsTab> createState() => _PendingReviewItemsTabState();
}

class _PendingReviewItemsTabState extends State<_PendingReviewItemsTab> {
  bool _loading = true;
  String? _error;
  List<ReviewItem> _items = const [];

  @override
  void initState() {
    super.initState();
    _loadItems();
  }

  /// Null in screen tests that do not provide it.
  ReviewCountCubit? get _reviewCount {
    try {
      return context.read<ReviewCountCubit>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  Future<void> _loadItems() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final repo = context.read<ReviewItemsRepository>();
      unawaited(_reviewCount?.refresh());
      final items = await repo.listPending();
      if (mounted) {
        setState(() {
          _items = items;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    }
  }

  Future<void> _handleMarkReviewed(ReviewItem item) async {
    try {
      final repo = context.read<ReviewItemsRepository>();
      final count = _reviewCount;
      await repo.markReviewed(item.id);
      count?.reviewedOne();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('บันทึกการตรวจสอบเรียบร้อยแล้ว'),
            backgroundColor: AppColors.success,
          ),
        );
        setState(() {
          _items = _items.where((i) => i.id != item.id).toList();
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('เกิดข้อผิดพลาดในการบันทึก: $e'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  static StatusTone _kindTone(ReviewItemKind kind) => switch (kind) {
    ReviewItemKind.voidOffline ||
    ReviewItemKind.drawerOverdrawnOffline => StatusTone.danger,
    ReviewItemKind.creditOverride ||
    ReviewItemKind.shiftUncounted ||
    ReviewItemKind.deviceForceRetired ||
    ReviewItemKind.creditNotDeducted ||
    ReviewItemKind.quoteConflict => StatusTone.warning,
    ReviewItemKind.productCreated => StatusTone.success,
    ReviewItemKind.dateFlag ||
    ReviewItemKind.receiptRenumbered ||
    ReviewItemKind.unknown => StatusTone.neutral,
  };

  /// What is known of [item]; the raw fields where nobody has named them yet.
  static List<(String, String)> _facts(ReviewItem item) {
    final d = item.details;
    if (item.kind != ReviewItemKind.creditNotDeducted) {
      return [for (final e in d.entries) (e.key, e.value?.toString() ?? '-')];
    }
    String money(Object? v) => baht2(double.tryParse('$v') ?? 0);
    // agent ร่าง — owner approval
    return [
      ('บิล', '${d['receiptNo'] ?? '-'}'),
      d['cnNo'] == null
          ? ('ยกเลิกบิล', money(d['amount']))
          : ('ใบลดหนี้', '${d['cnNo']} ${money(d['amount'])}'),
      ('ช่าง', '${d['mechanicName'] ?? '-'}'),
      ('หักไม่ได้ ต้องคืนเงินให้ช่าง', money(d['notDeducted'])),
    ];
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(),
      );
    }

    if (_error != null) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.error_outline, size: 48, color: AppTones.of(context).danger),
            const SizedBox(height: 12),
            Text(
              'ไม่สามารถโหลดรายการรอตรวจได้: $_error',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppTones.of(context).danger),
            ),
            const SizedBox(height: 16),
            AppButton(label: 'ลองใหม่', onPressed: _loadItems),
          ],
        ),
      );
    }

    if (_items.isEmpty) {
      return RefreshIndicator(
        onRefresh: _loadItems,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: const [
            // Inside the pull-to-refresh list, so it scrolls instead of
            // overflowing on a short, zoomed screen.
            _AllClear(
              icon: Icons.verified_outlined,
              title: 'ไม่มีรายการที่รอตรวจ',
              detail: 'ทุกรายการได้รับการตรวจสอบเรียบร้อยแล้ว',
              scrolls: false,
            ),
          ],
        ),
      );
    }

    final dateFormat = DateFormat('dd/MM/yyyy HH:mm');

    return RefreshIndicator(
      onRefresh: _loadItems,
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
        itemCount: _items.length + 1,
        itemBuilder: (context, i) {
          if (i == 0) {
            // owner-ratified 2026-10-12
            return const _ActionHint(
              'ตรวจดูแต่ละรายการ แล้วกด "ตรวจแล้ว" เพื่อเอาออกจากรายการ',
            );
          }
          final item = _items[i - 1];
          final muted = AppType.second.copyWith(
            color: AppTones.of(context).muted,
          );
          return _ItemSheet(
            head: [
              StatusChip(item.kind.labelTh, tone: _kindTone(item.kind)),
              if (item.kind != ReviewItemKind.creditNotDeducted)
                Text('อ้างอิง: ${item.refId}', style: AppType.name),
              Text(dateFormat.format(item.createdAt), style: muted),
            ],
            body: [
              for (final (label, value) in _facts(item))
                Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(text: '$label: ', style: muted),
                      TextSpan(text: value),
                    ],
                  ),
                ),
            ],
            actions: [
              AppButton.secondary(
                label: 'ตรวจแล้ว',
                icon: Icons.check,
                onPressed: () => _handleMarkReviewed(item),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// One item of either list: its state and name, what is known, and what to do
/// with it (at the right, or under it in a narrow window).
class _ItemSheet extends StatelessWidget {
  const _ItemSheet({
    required this.head,
    required this.body,
    required this.actions,
  });

  final List<Widget> head;
  final List<Widget> body;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: AppCard(
      child: LayoutBuilder(
        builder: (context, box) {
          final text = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 4,
            children: [
              Wrap(
                spacing: 10,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: head,
              ),
              ...body,
            ],
          );
          final buttons = Wrap(spacing: 10, runSpacing: 10, children: actions);
          return box.maxWidth >= 600
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 16,
                  children: [Expanded(child: text), buttons],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  spacing: 10,
                  children: [text, buttons],
                );
        },
      ),
    ),
  );
}

/// "Nothing to do" state: same icon/text as before, but it scrolls instead of
/// overflowing a short, zoomed screen. [scrolls] false = it already sits in a
/// scrolling list.
class _AllClear extends StatelessWidget {
  const _AllClear({
    required this.icon,
    required this.title,
    required this.detail,
    this.scrolls = true,
  });

  final IconData icon;
  final String title;
  final String detail;
  final bool scrolls;

  @override
  Widget build(BuildContext context) {
    final body = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 48),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 64, color: AppTones.of(context).success),
          const SizedBox(height: 16),
          Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w600,
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            detail,
            textAlign: TextAlign.center,
            style: TextStyle(color: AppTones.of(context).muted),
          ),
        ],
      ),
    );
    if (!scrolls) return body;
    return Center(child: SingleChildScrollView(child: body));
  }
}

/// One line above a list saying what the owner is expected to do with it.
class _ActionHint extends StatelessWidget {
  const _ActionHint(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Text(text, style: TextStyle(color: AppTones.of(context).muted)),
    );
  }
}
