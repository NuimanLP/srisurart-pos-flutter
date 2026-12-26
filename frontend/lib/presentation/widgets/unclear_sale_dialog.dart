// "Was this bill recorded?" — asked of the server when the answer to a sale was
// lost. Values in, callbacks out; the sell screen acts on the result.

import 'package:flutter/material.dart';

import '../../core/network/server_error_resolver.dart';
import '../../core/utils/money.dart';
import '../../domain/models/aggregates.dart';
import 'checkout_cart_line.dart' show thaiNameFirst;

/// The recorded bill, or null: it was not recorded, for the reason [why].
typedef UnclearSaleResult = ({SaleWithItems? recorded, String? why});

/// Pops an [UnclearSaleResult], or null when the cashier puts it off. It asks
/// [check] at once. An error of either ends it only when [isSettled] says so.
class UnclearSaleDialog extends StatefulWidget {
  const UnclearSaleDialog({
    super.key,
    required this.sale,
    required this.check,
    required this.resend,
    required this.isSettled,
  });

  final UnclearSale sale;
  final Future<SaleWithItems?> Function() check;
  final Future<SaleWithItems?> Function() resend;
  final Future<bool> Function() isSettled;

  @override
  State<UnclearSaleDialog> createState() => _UnclearSaleDialogState();
}

class _UnclearSaleDialogState extends State<UnclearSaleDialog> {
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _run(widget.check);
  }

  Future<void> _run(Future<SaleWithItems?> Function() ask) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final recorded = await ask();
      _done((recorded: recorded, why: null));
    } catch (e) {
      final why = ServerErrorResolver.resolveCounterError(e);
      if (await widget.isSettled()) return _done((recorded: null, why: why));
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = ask == widget.resend
            ? '$why\nบิลนี้ยังค้างอยู่ เพราะที่ส่งไปครั้งแรกอาจยังไปไม่ถึงระบบ'
            : why;
      });
    }
  }

  void _done(UnclearSaleResult result) {
    if (mounted) Navigator.pop<UnclearSaleResult>(context, result);
  }

  // agent ร่าง — owner approval (every string below)
  @override
  Widget build(BuildContext context) {
    final input = widget.sale.input;
    final error = _error;
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        key: const Key('unclear-sale'),
        title: Text('ยังไม่รู้ว่าบิล ${baht(input.total)} บันทึกแล้วหรือยัง'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final i in input.items)
                Text('• ${thaiNameFirst(i.nameTH, i.name)} × ${i.qty}'),
              const SizedBox(height: 12),
              if (_busy)
                const Row(
                  children: [
                    SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    SizedBox(width: 12),
                    Flexible(child: Text('กำลังตรวจสอบกับระบบ…')),
                  ],
                ),
              if (error != null)
                Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: const Text('ไว้ทีหลัง'),
          ),
          OutlinedButton(
            onPressed: _busy ? null : () => _run(widget.check),
            child: const Text('ตรวจสอบอีกครั้ง'),
          ),
          FilledButton(
            onPressed: _busy ? null : () => _run(widget.resend),
            child: const Text('ส่งบิลเดิมอีกครั้ง'),
          ),
        ],
      ),
    );
  }
}
