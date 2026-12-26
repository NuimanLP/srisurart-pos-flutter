// "Was this bill recorded?" — asked of the server when the answer to a sale was
// lost. Values in, callbacks out; the sell screen acts on the result.

import 'package:flutter/material.dart';

import '../../core/errors/pos_exception.dart';
import '../../core/network/server_error_resolver.dart';
import '../../core/utils/money.dart';
import '../../domain/models/aggregates.dart';
import 'checkout_cart_line.dart' show thaiNameFirst;

/// What to call [sale] after the word บิล.
String unclearBillName(UnclearSale sale) => switch (sale.input) {
  null => 'ก่อนหน้านี้', // agent ร่าง — owner approval
  final input => ' ${baht(input.total)}',
};

/// Pops an [UnclearSaleResult], or null when the cashier puts it off. It asks
/// [check] at once, and again when [resend] fails; no error ever ends it.
class UnclearSaleDialog extends StatefulWidget {
  const UnclearSaleDialog({
    super.key,
    required this.sale,
    required this.check,
    required this.resend,
  });

  final UnclearSale sale;
  final Future<UnclearSaleResult> Function() check;
  final Future<UnclearSaleResult> Function() resend;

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
      final result = await widget.check();
      _done((recorded: result.recorded, why: result.why ?? why));
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = {
          ?why,
          ServerErrorResolver.resolveCounterError(e),
        }.join('\n\n');
      });
    }
  }

  Future<void> _resend() async {
    _start();
    try {
      _done(await widget.resend());
    } catch (e) {
      // Not sent, for whatever reason, says nothing of the first time.
      if (!mounted) return;
      // Its key is used up: by an answer that was lost, and that is asked again
      // now. It says more than this refusal.
      final settled = e is PosException && e.code == 'IDEMPOTENCY_KEY_REUSED';
      await _check(
        why: settled ? null : ServerErrorResolver.resolveCounterError(e),
      );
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
        title: Text(
          'ยังไม่รู้ว่าบิล${unclearBillName(widget.sale)} บันทึกแล้วหรือยัง',
        ),
        constraints: const BoxConstraints(minWidth: 280, maxWidth: 560),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final i in input?.items ?? const <SaleLineInput>[])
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
          if (input != null)
            FilledButton(
              onPressed: _busy ? null : _resend,
              child: const Text('ส่งบิลเดิมอีกครั้ง'),
            ),
        ],
      ),
    );
  }
}
