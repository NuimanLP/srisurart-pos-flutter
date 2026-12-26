// The customer and mechanic pickers of the bill: a dialog with one search box
// over the whole list, so they take no room on the sell screen until needed.
// Owned by CheckoutScreen.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/theme/app_tones.dart';
import '../../data/db/database.dart';
import 'instant_keyboard_inset.dart';
import 'scan_keys.dart';

Future<CustomerRow?> pickCustomer(
  BuildContext context,
  Future<List<CustomerRow>> customers,
) => showDialog<CustomerRow>(
  context: context,
  builder: (_) => ScanThrough(
    child: _PartyPicker<CustomerRow>(
      items: customers,
      icon: Icons.person_search,
      hint: 'ค้นหาลูกค้า / เบอร์โทร…',
      emptyText: 'ไม่พบลูกค้า',
      title: (c) => c.nameTH,
      detail: (c) => c.phone ?? '',
      searched: (c) => [c.name, c.nameTH, c.phone, c.code],
    ),
  ),
);

Future<MechanicRow?> pickMechanic(
  BuildContext context,
  Future<List<MechanicRow>> mechanics,
) => showDialog<MechanicRow>(
  context: context,
  builder: (_) => ScanThrough(
    child: _PartyPicker<MechanicRow>(
      items: mechanics,
      icon: Icons.build,
      hint: 'ค้นหาช่าง / ชื่อเล่น / เบอร์…',
      emptyText: 'ไม่พบช่าง — เพิ่มในเมนู "ช่าง"',
      title: (m) => m.nameTH ?? m.name,
      detail: (m) => m.shopName ?? m.phone ?? '',
      searched: (m) => [
        m.name,
        m.nameTH,
        m.nickname,
        m.phone,
        m.code,
        m.shopName,
      ],
    ),
  ),
);

class _PartyPicker<T> extends StatefulWidget {
  const _PartyPicker({
    required this.items,
    required this.icon,
    required this.hint,
    required this.emptyText,
    required this.title,
    required this.detail,
    required this.searched,
  });

  final Future<List<T>> items;
  final IconData icon;
  final String hint;
  final String emptyText;
  final String Function(T) title;
  final String Function(T) detail;

  /// The texts a query is looked for in.
  final List<String?> Function(T) searched;

  @override
  State<_PartyPicker<T>> createState() => _PartyPickerState<T>();
}

class _PartyPickerState<T> extends State<_PartyPicker<T>> {
  String _query = '';

  bool _matches(T x) =>
      _query.isEmpty ||
      widget.searched(x).any((s) => (s ?? '').toLowerCase().contains(_query));

  @override
  Widget build(BuildContext context) {
    // Not on a touch screen: the list is already there, and the on-screen
    // keyboard would cover half of it.
    final touch =
        defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.android;
    return Dialog(
      alignment: formDialogAlignment(),
      insetAnimationDuration: Duration.zero,
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: 480,
        height: 560,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 4, 8),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      autofocus: !touch,
                      style: const TextStyle(fontSize: 16),
                      decoration: InputDecoration(
                        hintText: widget.hint,
                        prefixIcon: Icon(widget.icon),
                        border: const OutlineInputBorder(),
                      ),
                      onChanged: (v) =>
                          setState(() => _query = v.trim().toLowerCase()),
                    ),
                  ),
                  IconButton(
                    tooltip: 'ปิด',
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(child: _results()),
          ],
        ),
      ),
    );
  }

  Widget _results() => FutureBuilder<List<T>>(
    future: widget.items,
    builder: (context, snap) {
      final muted = AppTones.of(context).muted;
      if (!snap.hasData && !snap.hasError) {
        return const Center(child: CircularProgressIndicator());
      }
      final list = [
        for (final x in snap.data ?? <T>[])
          if (_matches(x)) x,
      ];
      if (list.isEmpty) {
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              widget.emptyText,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 16, color: muted),
            ),
          ),
        );
      }
      return ListView.builder(
        itemCount: list.length,
        itemBuilder: (context, i) => ListTile(
          minTileHeight: 56,
          title: Text(
            widget.title(list[i]),
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          ),
          trailing: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 180),
            child: Text(
              widget.detail(list[i]),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 14, color: muted),
            ),
          ),
          onTap: () => Navigator.pop(context, list[i]),
        ),
      );
    },
  );
}
