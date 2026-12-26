// "Was this bill recorded?" — asked of the server when the answer to a sale was
// lost. Values in, callbacks out; the sell screen acts on the result.

import 'package:flutter/material.dart';

import '../../core/errors/pos_exception.dart';
import '../../core/network/server_error_resolver.dart';
import '../../core/utils/money.dart';
import '../../data/repositories/sales_repository.dart' show saleCheckOffline;
import '../../domain/models/aggregates.dart';
import 'checkout_cart_line.dart' show thaiNameFirst;

/// The recorded bill, or null: it was not recorded.
typedef UnclearSaleResult = ({SaleWithItems? recorded});

/// Pops an [UnclearSaleResult], or null when the cashier puts it off. It asks
/// [check] at once; [queue] is offered when the server cannot be reached.
class UnclearSaleDialog extends StatefulWidget {
  const UnclearSaleDialog({
    super.key,
    required this.sale,
    required this.check,
    required this.queue,
  });

  final UnclearSale sale;
  final Future<SaleWithItems?> Function() check;
  final Future<SaleWithItems?> Function() queue;

  @override
  State<UnclearSaleDialog> createState() => _UnclearSaleDialogState();
}

class _UnclearSaleDialogState extends State<UnclearSaleDialog> {
  bool _busy = false;
  bool _offline = false;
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
      if (mounted) Navigator.pop<UnclearSaleResult>(context, (recorded: recorded));
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _offline =
            e is PosException && e.code == saleCheckOffline ||
            // Refused offline: still offline, with its own reason.
            _offline && ask == widget.queue;
        _error = ServerErrorResolver.resolveCounterError(e);
      });
    }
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
              if (_offline)
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text(
                    'ถ้าขายบิลนี้ไปแล้ว ให้บันทึกเป็นบิลออฟไลน์ '
                    'ระบบจะไม่บันทึกซ้ำแม้บิลแรกจะเข้าไปแล้ว',
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: const Text('ไว้ทีหลัง'),
          ),
          if (_offline)
            FilledButton(
              onPressed: _busy ? null : () => _run(widget.queue),
              child: const Text('บันทึกเป็นบิลออฟไลน์'),
            ),
          _offline
              ? OutlinedButton(
                  onPressed: _busy ? null : () => _run(widget.check),
                  child: const Text('ตรวจสอบอีกครั้ง'),
                )
              : FilledButton(
                  onPressed: _busy ? null : () => _run(widget.check),
                  child: const Text('ตรวจสอบอีกครั้ง'),
                ),
        ],
      ),
    );
  }
}
