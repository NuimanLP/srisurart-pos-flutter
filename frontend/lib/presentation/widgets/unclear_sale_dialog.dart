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
/// [check] at once, and again when [resend] fails. An error ends it only when
/// [isSettled] says so.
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
    _check();
  }

  void _start() => setState(() {
    _busy = true;
    _error = null;
  });

  /// [why]: what the last attempt to send it was refused for.
  Future<void> _check({String? why}) async {
    _start();
    try {
      final recorded = await widget.check();
      _done((recorded: recorded, why: why));
    } catch (e) {
      final text = ServerErrorResolver.resolveCounterError(e);
      if (await widget.isSettled()) return _done((recorded: null, why: text));
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = {?why, text}.join('\n\n');
      });
    }
  }

  Future<void> _resend() async {
    _start();
    try {
      _done((recorded: await widget.resend(), why: null));
    } catch (e) {
      // Not sent, for whatever reason, says nothing of the first time.
      if (mounted) {
        await _check(why: ServerErrorResolver.resolveCounterError(e));
      }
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
            onPressed: _busy ? null : _check,
            child: const Text('ตรวจสอบอีกครั้ง'),
          ),
          FilledButton(
            onPressed: _busy ? null : _resend,
            child: const Text('ส่งบิลเดิมอีกครั้ง'),
          ),
        ],
      ),
    );
  }
}
