import 'package:flutter/foundation.dart';
import 'package:flrone/ui/icons/icons.dart';
import 'package:flrone/ui/popup.dart';

@immutable
class IconButtonData {
  const IconButtonData({
    required this.glyph,
    required this.onPressed,
    this.tooltip,
    this.isLoading = false,
    this.isSelected,
    this.menuItems,
  });

  final Glyph glyph;
  final VoidCallback? onPressed;
  final String? tooltip;
  final bool isLoading;

  /// Non-null makes the button a toggle that shows this state.
  final bool? isSelected;

  /// Non-null makes the button open these items as a menu.
  final List<PopupMenuItem> Function()? menuItems;
}
