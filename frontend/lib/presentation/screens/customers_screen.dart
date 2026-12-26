// CustomersScreen — ลูกค้า: customer registry + loyalty points.
//
// Behaviour parity port of pos/CustomersScreen.jsx:
//  • Top bar: total-customers stat, total-spend stat, search box, + เพิ่มลูกค้า.
//  • Table: รหัส / ชื่อ / เบอร์โทร / ที่อยู่ / แต้ม / ยอดซื้อรวม / จำนวนบิล / actions.
//  • Search filters by name (EN/TH), phone, code (case-insensitive).
//  • Add / edit modal (ชื่อ TH/EN, เบอร์โทร, ที่อยู่); save validates a name.
//  • Delete with a confirm that warns when the customer has bills.
//  • จำนวนบิล = count of sales whose customerId == customer.id.

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:drift/drift.dart' show Value;

import '../../core/network/server_error_resolver.dart';
import '../../core/theme/app_breakpoints.dart';
import '../../core/theme/app_tones.dart';
import '../../core/utils/money.dart';
import '../../data/db/database.dart';
import '../../data/repositories/customers_repository.dart';
import '../../data/repositories/sales_repository.dart';
import '../widgets/app_button.dart';
import '../widgets/app_card.dart';
import '../widgets/app_text_field.dart';
import '../widgets/confirm_dialog.dart';
import '../widgets/empty_state.dart';
import '../widgets/instant_keyboard_inset.dart';
import '../widgets/loading_view.dart';
import '../widgets/search_field.dart';
import '../widgets/sync_status_builder.dart';

/// Combined snapshot: customers + sales (for the per-customer bill count).
class _CustomersData {
  final List<CustomerRow> customers;
  final Map<String, int> billCountByCustomer;
  const _CustomersData(this.customers, this.billCountByCustomer);
}

class CustomersScreen extends StatefulWidget {
  const CustomersScreen({super.key});

  @override
  State<CustomersScreen> createState() => _CustomersScreenState();
}

class _CustomersScreenState extends State<CustomersScreen> {
  String _search = '';
  // Created in initState/_refresh — never inline in build — so a rebuild
  // (e.g. typing in the search box) doesn't refetch.
  late Future<_CustomersData> _dataFuture;

  @override
  void initState() {
    super.initState();
    _dataFuture = _loadData();
  }

  /// Loads customers + indexes sales by customerId once → O(1) bill-count lookup.
  Future<_CustomersData> _loadData() async {
    final customersRepo = context.read<CustomersRepository>();
    final salesRepo = context.read<SalesRepository>();
    final customers = await customersRepo.getCustomers();
    final sales = await salesRepo.getSales();
    final billCount = <String, int>{};
    for (final s in sales) {
      final cid = s.sale.customerId;
      if (cid != null) billCount[cid] = (billCount[cid] ?? 0) + 1;
    }
    return _CustomersData(customers, billCount);
  }

  void _refresh() => setState(() {
    _dataFuture = _loadData();
  });

  List<CustomerRow> _filter(List<CustomerRow> all) {
    final q = _search.toLowerCase();
    if (q.isEmpty) return all;
    return all.where((c) {
      return c.name.toLowerCase().contains(q) ||
          c.nameTH.contains(q) ||
          (c.phone ?? '').contains(q) ||
          c.code.toLowerCase().contains(q);
    }).toList();
  }

  Future<void> _openEditor({CustomerRow? customer}) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (_) => _CustomerEditorDialog(customer: customer),
    );
    if (result == true) _refresh();
  }

  Future<void> _handleDelete(CustomerRow c, int billCount) async {
    if (context.isDegraded) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('ระบบอยู่ในสถานะออฟไลน์ ไม่สามารถลบลูกค้าได้'),
        ),
      );
      return;
    }
    final msg = billCount > 0
        ? 'ลบลูกค้า "${c.nameTH}"?\n\n'
              'ลูกค้ารายนี้มี $billCount บิล (ประวัติการขายจะยังคงอยู่ แต่ไม่มีชื่อลูกค้าผูก)'
        : 'ลบลูกค้า "${c.nameTH}"?';
    final repo = context.read<CustomersRepository>();
    final ok = await showConfirm(context, 'ลบลูกค้า', msg, danger: true);
    if (!ok) return;
    try {
      await repo.deleteCustomer(c.id);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ServerErrorResolver.resolveCounterError(e))),
        );
      }
      return;
    }
    _refresh();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SyncStatusBuilder(
        builder: (context, status, isDegraded) {
          return FutureBuilder<_CustomersData>(
            future: _dataFuture,
            builder: (context, snap) {
              if (snap.connectionState != ConnectionState.done) {
                return const LoadingView();
              }
              if (snap.hasError) {
                return EmptyState(
                  icon: Icons.error_outline,
                  message: 'เกิดข้อผิดพลาด: ${snap.error}',
                  action: OutlinedButton.icon(
                    onPressed: _refresh,
                    icon: const Icon(Icons.refresh),
                    label: const Text('ลองใหม่อีกครั้ง'),
                  ),
                );
              }
              final data = snap.data!;
              final filtered = _filter(data.customers);
              final totalSpend = data.customers.fold<double>(
                0,
                (s, c) => s + c.totalSpend,
              );
              return Column(
                children: [
                  _TopBar(
                    customerCount: data.customers.length,
                    totalSpend: totalSpend,
                    onSearch: (v) => setState(() => _search = v),
                    onAdd: () => _openEditor(),
                  ),
                  Expanded(
                    // A search with no match is not "no customers yet".
                    child: filtered.isEmpty
                        ? (data.customers.isEmpty
                              ? const EmptyState(
                                  icon: Icons.people_outline,
                                  message: 'ยังไม่มีลูกค้า',
                                )
                              : const EmptyState(
                                  icon: Icons.person_search_outlined,
                                  message: 'ไม่พบลูกค้าที่ค้นหา',
                                ))
                        : _CustomersTable(
                            customers: filtered,
                            billCountByCustomer: data.billCountByCustomer,
                            onEdit: (c) => _openEditor(customer: c),
                            onDelete: _handleDelete,
                            isDegraded: isDegraded,
                          ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  final int customerCount;
  final double totalSpend;
  final ValueChanged<String> onSearch;
  final VoidCallback onAdd;

  const _TopBar({
    required this.customerCount,
    required this.totalSpend,
    required this.onSearch,
    required this.onAdd,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final divider = theme.dividerColor;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: divider)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final stats = [
            _Stat(value: '$customerCount', label: 'ลูกค้าทั้งหมด'),
            const SizedBox(width: 28),
            _Stat(value: baht(totalSpend), label: 'ยอดขายรวม'),
          ];
          final search = SearchField(
            hint: 'ค้นหาลูกค้า / เบอร์โทร…',
            onChanged: onSearch,
          );
          final addButton = AppButton(
            label: 'เพิ่มลูกค้า',
            icon: Icons.add,
            onPressed: onAdd,
          );
          // Wide (>= AppBreakpoints.customersTopBarRow, 900dp): the original
          // single row — un-flexed stats, fixed 260px search, one Spacer
          // pushing the search + button flush right. Narrower widths stack.
          if (constraints.maxWidth >= AppBreakpoints.customersTopBarRow) {
            return Row(
              children: [
                ...stats,
                const Spacer(),
                SizedBox(width: 260, child: search),
                const SizedBox(width: 16),
                addButton,
              ],
            );
          }
          // Narrow (phone, small tablet): stack the stats row above a full-width search +
          // button so nothing overflows horizontally.
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              // Wrap: a large spend figure (or 2x–3x zoom) drops the second
              // stat to its own line instead of overflowing.
              Wrap(
                spacing: 28,
                runSpacing: 8,
                children: [stats.first, stats.last],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(child: search),
                  const SizedBox(width: 16),
                  addButton,
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  final String value;
  final String label;
  const _Stat({required this.value, required this.label});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          value,
          style: theme.textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.w800,
            height: 1,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.secondary,
          ),
        ),
      ],
    );
  }
}

class _CustomersTable extends StatelessWidget {
  final List<CustomerRow> customers;
  final Map<String, int> billCountByCustomer;
  final ValueChanged<CustomerRow> onEdit;
  final void Function(CustomerRow, int) onDelete;
  final bool isDegraded;

  const _CustomersTable({
    required this.customers,
    required this.billCountByCustomer,
    required this.onEdit,
    required this.onDelete,
    this.isDegraded = false,
  });

  // Below this width the multi-column table (~900px) can't fit: iPad portrait
  // scrolled แก้ไข / ลบ off the right edge. Cards instead.
  static const double _tableBreakpoint = 900;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < _tableBreakpoint) {
          return _buildCardList(context);
        }
        return _buildTable(context, constraints.maxWidth);
      },
    );
  }

  Widget _buildTable(BuildContext context, double availableWidth) {
    final theme = Theme.of(context);
    final headerStyle = theme.textTheme.labelMedium?.copyWith(
      fontWeight: FontWeight.w700,
      color: theme.colorScheme.secondary,
    );
    return SingleChildScrollView(
      scrollDirection: Axis.vertical,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: ConstrainedBox(
          constraints: BoxConstraints(minWidth: availableWidth),
          child: DataTable(
            headingTextStyle: headerStyle,
            columnSpacing: 28,
            horizontalMargin: 18,
            columns: const [
              DataColumn(label: Text('รหัส')),
              DataColumn(label: Text('ชื่อ')),
              DataColumn(label: Text('เบอร์โทร')),
              DataColumn(label: Text('ที่อยู่')),
              DataColumn(label: Text('แต้ม')),
              DataColumn(label: Text('ยอดซื้อรวม')),
              DataColumn(label: Text('จำนวนบิล')),
              DataColumn(label: Text('')),
            ],
            rows: [
              for (final c in customers)
                _buildRow(context, theme, c, billCountByCustomer[c.id] ?? 0),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCardList(BuildContext context) {
    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: customers.length,
      separatorBuilder: (_, _) => const SizedBox(height: 12),
      itemBuilder: (context, i) {
        final c = customers[i];
        return _buildCard(context, c, billCountByCustomer[c.id] ?? 0);
      },
    );
  }

  Widget _buildCard(BuildContext context, CustomerRow c, int billCount) {
    final theme = Theme.of(context);
    final monoStyle = theme.textTheme.bodySmall?.copyWith(
      color: AppTones.of(context).muted,
      fontFamily: 'monospace',
    );
    final labelStyle = theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.secondary,
    );
    final numStyle = theme.textTheme.titleMedium?.copyWith(
      fontWeight: FontWeight.w700,
    );

    Widget metric(String label, String value) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: labelStyle),
          const SizedBox(height: 2),
          Text(value, style: numStyle),
        ],
      );
    }

    return AppCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(c.code, style: monoStyle),
                    const SizedBox(height: 4),
                    Text(
                      c.nameTH,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (c.name.isNotEmpty)
                      Text(
                        c.name,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.secondary,
                        ),
                      ),
                  ],
                ),
              ),
              if ((c.phone ?? '').isNotEmpty)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.phone_outlined,
                      size: 16,
                      color: theme.colorScheme.secondary,
                    ),
                    const SizedBox(width: 4),
                    Text(c.phone!, style: theme.textTheme.bodyMedium),
                  ],
                ),
            ],
          ),
          if ((c.address ?? '').isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              c.address!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.secondary,
              ),
            ),
          ],
          const SizedBox(height: 12),
          // One line on a tablet; on a phone the buttons drop under the numbers.
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 24,
              runSpacing: 4,
              children: [
                Wrap(
                  spacing: 24,
                  runSpacing: 8,
                  children: [
                    metric('แต้ม', '${c.points}'),
                    metric('ยอดซื้อรวม', baht(c.totalSpend)),
                    metric('จำนวนบิล', '$billCount'),
                  ],
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextButton.icon(
                      onPressed: () => onEdit(c),
                      icon: const Icon(Icons.edit_outlined, size: 18),
                      label: const Text('แก้ไข'),
                    ),
                    const SizedBox(width: 6),
                    TextButton.icon(
                      onPressed: isDegraded
                          ? null
                          : () => onDelete(c, billCount),
                      icon: const Icon(Icons.delete_outline, size: 18),
                      label: const Text('ลบ'),
                      style: TextButton.styleFrom(
                        foregroundColor: AppTones.of(context).danger,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  DataRow _buildRow(
    BuildContext context,
    ThemeData theme,
    CustomerRow c,
    int billCount,
  ) {
    final monoStyle = theme.textTheme.bodySmall?.copyWith(
      color: AppTones.of(context).muted,
      fontFamily: 'monospace',
    );
    final numStyle = theme.textTheme.titleMedium?.copyWith(
      fontWeight: FontWeight.w700,
    );
    return DataRow(
      cells: [
        DataCell(Text(c.code, style: monoStyle)),
        DataCell(
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                c.nameTH,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (c.name.isNotEmpty)
                Text(
                  c.name,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.secondary,
                  ),
                ),
            ],
          ),
        ),
        DataCell(Text(c.phone ?? '')),
        DataCell(
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 160),
            child: Text(
              c.address ?? '',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.secondary,
              ),
            ),
          ),
        ),
        DataCell(
          Text('${c.points}', style: numStyle),
        ),
        DataCell(Text(baht(c.totalSpend), style: numStyle)),
        DataCell(
          Center(child: Text('$billCount', style: theme.textTheme.bodyLarge)),
        ),
        DataCell(
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextButton(
                onPressed: () => onEdit(c),
                child: const Text('แก้ไข'),
              ),
              const SizedBox(width: 6),
              TextButton(
                onPressed: isDegraded ? null : () => onDelete(c, billCount),
                style: TextButton.styleFrom(
                  foregroundColor: AppTones.of(context).danger,
                ),
                child: const Text('ลบ'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Add / edit customer dialog. Pops `true` when a save succeeded.
class _CustomerEditorDialog extends StatefulWidget {
  final CustomerRow? customer;
  const _CustomerEditorDialog({this.customer});

  @override
  State<_CustomerEditorDialog> createState() => _CustomerEditorDialogState();
}

class _CustomerEditorDialogState extends State<_CustomerEditorDialog> {
  late final TextEditingController _nameTH;
  late final TextEditingController _name;
  late final TextEditingController _phone;
  late final TextEditingController _address;
  bool _saving = false;

  bool get _isNew => widget.customer == null;

  @override
  void initState() {
    super.initState();
    final c = widget.customer;
    _nameTH = TextEditingController(text: c?.nameTH ?? '');
    _name = TextEditingController(text: c?.name ?? '');
    _phone = TextEditingController(text: c?.phone ?? '');
    _address = TextEditingController(text: c?.address ?? '');
  }

  @override
  void dispose() {
    _nameTH.dispose();
    _name.dispose();
    _phone.dispose();
    _address.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_nameTH.text.trim().isEmpty && _name.text.trim().isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('กรุณากรอกชื่อลูกค้า')));
      return;
    }
    setState(() => _saving = true);
    final repo = context.read<CustomersRepository>();
    final phone = _phone.text;
    final address = _address.text;
    try {
      if (_isNew) {
        await repo.addCustomer(
          CustomersCompanion(
            name: Value(_name.text),
            nameTH: Value(_nameTH.text),
            phone: Value(phone.isEmpty ? null : phone),
            address: Value(address.isEmpty ? null : address),
          ),
        );
      } else {
        await repo.updateCustomer(
          widget.customer!.id,
          CustomersCompanion(
            name: Value(_name.text),
            nameTH: Value(_nameTH.text),
            phone: Value(phone.isEmpty ? null : phone),
            address: Value(address.isEmpty ? null : address),
          ),
        );
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ServerErrorResolver.resolveCounterError(e))),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // On phones the AlertDialog's 40dp insets leave < 334dp, so a fixed 460dp
    // child overflows — let it size to the available width below 520dp. scrollable
    // keeps the fields reachable above the soft keyboard on short screens.
    final dialogWidth = MediaQuery.sizeOf(context).width < 520
        ? double.maxFinite
        : 460.0;
    // Phone: one field per row — two ~140dp fields side by side are too
    // cramped to read or tap.
    final stacked = dialogWidth == double.maxFinite;
    final nameTH = AppTextField(
      label: 'ชื่อ (TH)',
      controller: _nameTH,
      autofocus: true,
      textInputAction: TextInputAction.next,
    );
    final nameEN = AppTextField(
      label: 'ชื่อ (EN)',
      controller: _name,
      textInputAction: TextInputAction.next,
    );
    final phone = AppTextField(
      label: 'เบอร์โทร',
      controller: _phone,
      keyboardType: TextInputType.phone,
      textInputAction: TextInputAction.next,
    );
    final address = AppTextField(
      label: 'ที่อยู่',
      controller: _address,
      textInputAction: TextInputAction.done,
      onSubmitted: _saving ? null : _save,
    );
    Widget pair(Widget a, Widget b) => stacked
        ? Column(
            mainAxisSize: MainAxisSize.min,
            children: [a, const SizedBox(height: 14), b],
          )
        : Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: a),
              const SizedBox(width: 14),
              Expanded(child: b),
            ],
          );
    // iPad keyboard: keep the focused field in view above it.
    return InstantKeyboardInset(child: AlertDialog(
      scrollable: true,
      title: Text(_isNew ? 'เพิ่มลูกค้าใหม่' : 'แก้ไขข้อมูลลูกค้า'),
      content: SizedBox(
        width: dialogWidth,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            pair(nameTH, nameEN),
            const SizedBox(height: 6),
            Text(
              'กรอกชื่อไทยหรืออังกฤษอย่างน้อย 1 ช่อง',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.secondary,
              ),
            ),
            const SizedBox(height: 14),
            pair(phone, address),
          ],
        ),
      ),
      actions: [
        AppButton.secondary(
          label: 'ยกเลิก',
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
        ),
        AppButton(
          label: 'บันทึก',
          busy: _saving,
          onPressed: _saving ? null : _save,
        ),
      ],
    ));
  }
}
