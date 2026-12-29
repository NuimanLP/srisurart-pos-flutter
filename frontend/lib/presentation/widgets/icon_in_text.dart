import 'package:flutter/material.dart';

/// [text] with [icon] where [sign] stands. ⚠ ✕ ☆ are not in the app's own fonts:
/// a browser that cannot fetch another one shows an empty box.
TextSpan iconInText(
  String text,
  String sign,
  IconData icon, {
  required double size,
  required Color color,
}) {
  final at = text.indexOf(sign);
  if (at < 0) return TextSpan(text: text);
  return TextSpan(
    children: [
      TextSpan(text: text.substring(0, at)),
      WidgetSpan(
        alignment: PlaceholderAlignment.middle,
        child: Icon(icon, size: size, color: color),
      ),
      TextSpan(text: text.substring(at + sign.length)),
    ],
  );
}
