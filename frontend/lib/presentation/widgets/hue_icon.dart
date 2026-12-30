import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';

/// [icon] in the colour of its kind of work ([AppColors.selling] and the others),
/// in the shade for the surface: it goes by the icon colour around it.
class HueIcon extends StatelessWidget {
  const HueIcon(this.icon, this.hue, {super.key, this.size});

  final IconData icon;
  final Hue hue;
  final double? size;

  @override
  Widget build(BuildContext context) => Icon(
    icon,
    size: size,
    color: hue.beside(
      IconTheme.of(context).color ?? Theme.of(context).colorScheme.onSurface,
    ),
  );
}
