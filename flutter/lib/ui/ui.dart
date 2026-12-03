// Prism is the only UI authority: these prism-owned names were previously
// hidden to let the Material barrel shadow them. Batch C restores the ones
// application components consume; the remaining Material aliases go in the
// dedicated dependency batch.
export 'prism_ui.dart'
    hide
        AppBar,
        Easing,
        InputCounterWidgetBuilder,
        InputDecorator,
        VisualDensity,
        kMinInteractiveDimension,
        kThemeAnimationDuration;

export 'fonts.dart';

export 'icons/app_glyphs.dart';
export 'list_item.dart';
export 'null_status_illustration.dart';
export 'qr_code.dart';
export 'scaffold/scaffold.dart';
