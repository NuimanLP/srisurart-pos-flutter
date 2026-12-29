// CustomersScreen — ลูกค้า: customer registry + loyalty points.
//
// Behaviour parity port of pos/CustomersScreen.jsx:
//  • The page (ListPage): search box, + เพิ่มลูกค้า, how many customers, total spend.
//  • Table: ชื่อ (+ รหัส) / เบอร์โทร / ที่อยู่ / แต้ม / จำนวนบิล / ยอดซื้อรวม; fewer
//    columns on a narrow window.
//  • The open customer, beside it: everything known, แก้ไข, ลบลูกค้า.
//  • Search filters by name (EN/TH), phone, code (case-insensitive).
//  • Add / edit modal (ชื่อ TH/EN, เบอร์โทร, ที่อยู่); save validates a name.
//  • Delete with a confirm that warns when the customer has bills.
//  • จำนวนบิล = count of sales whose customerId == customer.id.

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:drift/drift.dart' show Value;

import '../../core/network/server_error_resolver.dart';
import '../../core/theme/app_tones.dart';
import '../../core/theme/app_type.dart';
import '../../core/utils/money.dart';
import '../../data/db/database.dart';
import '../../data/repositories/customers_repository.dart';
import '../../data/repositories/sales_repository.dart';
import '../widgets/app_button.dart';
import '../widgets/app_text_field.dart';
import '../widgets/bill_history_notice.dart';
import '../widgets/confirm_dialog.dart';
import '../widgets/empty_state.dart';
import '../widgets/instant_keyboard_inset.dart';
import '../widgets/lazy_data_table.dart';
import '../widgets/list_page.dart';
import '../widgets/loading_view.dart';
import '../widgets/page_controls.dart';
import '../widgets/search_field.dart';
import '../widgets/sync_status_builder.dart';
import '../widgets/thai_format.dart';

class CustomersScreen extends StatefulWidget {
  const CustomersScreen({super.key});

  @override
  State<CustomersScreen> createState() => _CustomersScreenState();
}

class _CustomersScreenState extends State<CustomersScreen> {
  final _search = TextEditingController();
  String? _selectedId;
  // Created in initState/_refresh — never inline in build — so a rebuild
  // (e.g. typing in the search box) doesn't refetch.
  late Future<List<CustomerRow>> _dataFuture;

  /// How many bills each customer has.
  Map<String, int> _billCount = const {};

  @override
  void initState() {
    super.initState();
    _dataFuture = _loadData();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<List<CustomerRow>> _loadData() async {
    final customers = await context.read<CustomersRepository>().getCustomers();
    await _countBills();
    return customers;
  }

  /// Also when bills have come in: the list, the search and the scroll stay.
  Future<void> _countBills() async {
    if (!mounted) return;
    final n = await context.read<SalesRepository>().countBillsByCustomer();
    if (mounted) setState(() => _billCount = n);
  }

  void _refresh() => setState(() {
    _dataFuture = _loadData();
  });

  List<CustomerRow> _filter(List<CustomerRow> all) {
    final q = _search.text.toLowerCase();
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
      body: _underNotice(SyncStatusBuilder(
        builder: (context, status, isDegraded) {
          return FutureBuilder<List<CustomerRow>>(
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
              return _buildPage(snap.data!, isDegraded);
            },
          );
        },
      )),
    );
  }

  Widget _buildPage(List<CustomerRow> customers, bool isDegraded) {
    final filtered = _filter(customers);
    final totalSpend = customers.fold<double>(0, (s, c) => s + c.totalSpend);
    final selected = customers.where((c) => c.id == _selectedId).firstOrNull;
    void close() => setState(() => _selectedId = null);
    return ListPage(
      controls: PageControls(
        search: SearchField(
          hint: 'ค้นหาลูกค้า / เบอร์โทร…',
          controller: _search,
          onChanged: (_) => setState(() {}),
        ),
        actions: [
          AppButton(
            label: 'เพิ่มลูกค้า',
            icon: Icons.add,
            onPressed: () => _openEditor(),
          ),
        ],
      ),
      filters: Padding(
        padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
        child: Text(
          'ลูกค้าทั้งหมด ${thaiInt(customers.length)} · ยอดขายรวม ${baht(totalSpend)}',
          style: AppType.name,
        ),
      ),
      list: _table(
        filtered,
        // A search with no match is not "no customers yet".
        customers.isEmpty
            ? const EmptyState(
                icon: Icons.people_outline,
                message: 'ยังไม่มีลูกค้า',
              )
            : const EmptyState(
                icon: Icons.person_search_outlined,
                message: 'ไม่พบลูกค้าที่ค้นหา',
              ),
      ),
      detail: selected == null
          ? null
          : _CustomerDetail(
              customer: selected,
              billCount: _billCount[selected.id] ?? 0,
              onClose: close,
              onEdit: () => _openEditor(customer: selected),
              onDelete: isDegraded
                  ? null
                  : () => _handleDelete(selected, _billCount[selected.id] ?? 0),
            ),
      onCloseDetail: close,
    );
  }

  Widget _table(List<CustomerRow> rows, Widget empty) {
    bool full(double width) => width >= 900;
    DataColumn number(String label, double width) => DataColumn(
      label: Text(label),
      numeric: true,
      columnWidth: lazyColumnWidth(context, width),
    );
    return SheetTable(
      empty: empty,
      columns: (width) => [
        const DataColumn(label: Text('ชื่อ'), columnWidth: FlexColumnWidth(3)),
        if (full(width)) ...[
          DataColumn(
            label: const Text('เบอร์โทร'),
            columnWidth: lazyColumnWidth(context, 118),
          ),
          const DataColumn(
            label: Text('ที่อยู่'),
            columnWidth: FlexColumnWidth(2),
          ),
          number('แต้ม', 84),
          number('จำนวนบิล', 90),
        ],
        number('ยอดซื้อรวม', 146),
      ],
      rowCount: rows.length,
      row: (i, width) {
        final c = rows[i];
        final bills = _billCount[c.id] ?? 0;
        return DataRow(
          selected: c.id == _selectedId,
          onSelectChanged: (_) {
            FocusManager.instance.primaryFocus?.unfocus();
            setState(() => _selectedId = c.id);
          },
          cells: [
            DataCell(
              NameCell(
                _nameOf(c),
                second: [
                  c.code,
                  if (!full(width) && (c.phone ?? '').isNotEmpty) c.phone!,
                  if (c.name.isNotEmpty && c.name != _nameOf(c)) c.name,
                ].join(' · '),
              ),
            ),
            if (full(width)) ...[
              DataCell(QuietText(c.phone ?? '')),
              DataCell(QuietText(c.address ?? '', maxLines: 2)),
              DataCell(QuietText(thaiInt(c.points))),
              DataCell(QuietText(thaiInt(bills))),
            ],
            DataCell(
              AmountCell(
                baht(c.totalSpend),
                under: full(width) ? null : '${thaiInt(bills)} บิล',
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _underNotice(Widget body) => Column(
    children: [
      BillHistoryNotice(
        text: customerBillsIncomplete,
        onUpdated: _countBills,
      ),
      Expanded(child: body),
    ],
  );
}

/// The Thai name, or the other one: only one of the two has to be filled in.
String _nameOf(CustomerRow c) => c.nameTH.isNotEmpty ? c.nameTH : c.name;

/// Everything known about one customer.
class _CustomerDetail extends StatelessWidget {
  const _CustomerDetail({
    required this.customer,
    required this.billCount,
    required this.onClose,
    required this.onEdit,
    required this.onDelete,
  });

  final CustomerRow customer;
  final int billCount;
  final VoidCallback onClose;
  final VoidCallback onEdit;

  /// Null while the server is away.
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final c = customer;
    Widget row(String label, String value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 16,
        children: [
          QuietText(label),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: AppType.second.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
    return SidePane(
      title: _nameOf(c),
      subtitle: [
        c.code,
        if (c.name.isNotEmpty && c.name != _nameOf(c)) c.name,
      ].join(' · '),
      onClose: onClose,
      child: ListView(
        key: ValueKey(c.id),
        padding: const EdgeInsets.fromLTRB(18, 14, 18, 18),
        children: [
          PaneTotal('ยอดซื้อรวม', baht(c.totalSpend)),
          const SizedBox(height: 8),
          row('จำนวนบิล', thaiInt(billCount)),
          row('แต้ม', thaiInt(c.points)),
          if ((c.phone ?? '').isNotEmpty) row('เบอร์โทร', c.phone!),
          if ((c.address ?? '').isNotEmpty) row('ที่อยู่', c.address!),
          const SizedBox(height: 14),
          AppButton.secondary(
            label: 'แก้ไข',
            icon: Icons.edit_outlined,
            fullWidth: true,
            onPressed: onEdit,
          ),
          const SizedBox(height: 14),
          TextButton(
            onPressed: onDelete,
            style: TextButton.styleFrom(
              foregroundColor: AppTones.of(context).danger,
            ),
            child: const Text('ลบลูกค้า'),
          ),
        ],
      ),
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
