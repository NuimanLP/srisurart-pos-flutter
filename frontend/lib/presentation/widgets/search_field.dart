// SearchField — a white search box with a navy line, a leading magnifier and a
// clear (✕) button that appears when there is text. [searchDecoration] is the same
// look for a box with buttons of its own (scan, camera).
//
//   SearchField(
//     hint: 'ค้นหาอะไหล่…',
//     onChanged: (q) => setState(() => _query = q),
//   )
//
// Pass a [controller] to read/clear the value externally; otherwise it manages
// its own controller and shows/hides the clear button automatically.

import 'package:flutter/material.dart';

import '../../core/theme/app_tones.dart';
import 'place_nav.dart';

/// 48 px high, or 60 ([big]) on the screens where searching is the work.
InputDecoration searchDecoration(
  BuildContext context, {
  required String hint,
  IconData icon = Icons.search,
  Widget? suffix,
  bool big = false,
}) {
  final scheme = Theme.of(context).colorScheme;
  OutlineInputBorder line(double width) => OutlineInputBorder(
    borderRadius: BorderRadius.circular(10),
    borderSide: BorderSide(color: scheme.primary, width: width),
  );
  return InputDecoration(
    hintText: hint,
    hintStyle: TextStyle(color: AppTones.of(context).muted),
    isDense: true,
    filled: true,
    fillColor: scheme.surface,
    prefixIcon: Padding(
      padding: EdgeInsets.only(left: big ? 16 : 12, right: big ? 12 : 8),
      child: Icon(
        icon,
        size: big ? 28 : 22,
        color: placeOf(context)?.hue.beside(scheme.onSurface),
      ),
    ),
    // At least; a larger text makes it higher.
    constraints: BoxConstraints(minHeight: big ? 60 : 48),
    contentPadding: EdgeInsets.symmetric(vertical: big ? 17 : 12),
    suffixIcon: suffix,
    enabledBorder: line(2),
    focusedBorder: line(3),
  );
}

class SearchField extends StatefulWidget {
  final String hint;
  final ValueChanged<String>? onChanged;
  final TextEditingController? controller;
  final bool autofocus;

  const SearchField({
    super.key,
    this.hint = 'ค้นหา…',
    this.onChanged,
    this.controller,
    this.autofocus = false,
  });

  @override
  State<SearchField> createState() => _SearchFieldState();
}

class _SearchFieldState extends State<SearchField> {
  late final TextEditingController _controller;
  bool _ownsController = false;

  @override
  void initState() {
    super.initState();
    _controller = widget.controller ?? TextEditingController();
    _ownsController = widget.controller == null;
    _controller.addListener(_onChange);
  }

  void _onChange() {
    setState(() {});
  }

  @override
  void dispose() {
    _controller.removeListener(_onChange);
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hasText = _controller.text.isNotEmpty;
    return TextField(
      controller: _controller,
      autofocus: widget.autofocus,
      onChanged: widget.onChanged,
      textInputAction: TextInputAction.search,
      style: const TextStyle(fontSize: 17),
      decoration: searchDecoration(
        context,
        hint: widget.hint,
        suffix: hasText
            ? IconButton(
                // owner-ratified 2026-10-12.
                tooltip: 'ล้างคำค้นหา',
                icon: const Icon(Icons.close, size: 18),
                onPressed: () {
                  _controller.clear();
                  widget.onChanged?.call('');
                },
              )
            : null,
      ),
    );
  }
}
