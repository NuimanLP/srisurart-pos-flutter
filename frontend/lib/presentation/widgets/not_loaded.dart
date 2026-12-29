// NotLoaded — where a list would lie that did not come from the server. "None"
// or "not found" there would be a lie: a clerk who believes it tells the
// customer the shop does not have the part, or enters it a second time.

import 'package:flutter/material.dart';

import 'empty_state.dart';

// agent ร่าง — owner approval
const productsNotLoaded = 'โหลดรายการสินค้าไม่สำเร็จ';

/// A search or a scan that found nothing, while only an older (or a cut short)
/// list is on this device.
// agent ร่าง — owner approval
const mayBeOnServer = 'ยังโหลดรายการล่าสุดไม่ได้ อาจมีสินค้านี้ในระบบ';

class NotLoaded extends StatelessWidget {
  const NotLoaded(this.message, {super.key, required this.onRetry})
    : hint = 'เช็กอินเทอร์เน็ตแล้วลองใหม่'; // agent ร่าง — owner approval

  /// The products: nothing here at all, or only not what was looked for.
  const NotLoaded.products({
    super.key,
    required bool none,
    required this.onRetry,
  }) : message = none
           ? productsNotLoaded
           : 'ไม่พบในรายการของเครื่องนี้', // agent ร่าง — owner approval
       hint = none ? 'เช็กอินเทอร์เน็ตแล้วลองใหม่' : mayBeOnServer;

  final String message;
  final String hint;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => EmptyState(
    icon: Icons.cloud_off,
    message: message,
    hint: hint,
    action: OutlinedButton.icon(
      key: const Key('not-loaded-retry'),
      onPressed: onRetry,
      icon: const Icon(Icons.refresh),
      label: const Text('ลองใหม่อีกครั้ง'),
    ),
  );
}
