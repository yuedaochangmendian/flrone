// The app's UI barrel: Prism's single export surface plus the FlClash glue
// that lives beside it (scaffold, list item, glyphs, QR). The framework
// export is here rather than in prism_ui.dart so that file stays the upstream
// barrel; the kit's icon barrel and the glue's share one directory here, so
// the app glyphs hang off this barrel rather than off icons/icons.dart.
export 'package:flutter/widgets.dart';

export 'prism_ui.dart'
    hide
        AppBar,
        Easing,
        InputCounterWidgetBuilder,
        InputDecorator,
        kMinInteractiveDimension,
        kThemeAnimationDuration;

export 'delay_color.dart';
export 'emoji.dart';
export 'fonts.dart';
export 'icons/app_glyphs.dart';
export 'list_item.dart';
export 'null_status_illustration.dart';
export 'profile_id.dart';
export 'qr_code.dart';
export 'scaffold/scaffold.dart';
export 'setting_text_card.dart';
