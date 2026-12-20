// The app's shared page chrome, split out of widgets.dart: the one page shell
// ([BoxPage]), the panels and statuses a page is built from, and the small
// dialog, navigation and format helpers they share. widgets.dart re-exports
// this file, so app code keeps importing the widgets barrel as before.
import 'dart:math' as math;

import 'box.dart';
import 'l10n.dart';
import 'ui/ui.dart';
import 'ui/icons/icons.dart';

/// The ordinary page's gutters and its clearance above and below the chrome.
EdgeInsets boxPagePadding(BuildContext context) =>
    ListInsets.of(context)
        .page(top: context.contentTopPadding, bottom: 24 + context.bottomInset);

/// For a sheet that lays its own content where a page's first section would
/// sit, above a header bringing its own gap: the header's line then lands
/// where `contentTopPadding` puts any other page's content. A page of sections
/// has this from Prism's `SectionsView`; a sheet that cannot be one, because
/// its first child is not a section, asks for it here.
double sectionsTopPaddingOf(BuildContext context) =>
    math.max(0, context.contentTopPadding - listHeaderPaddingOf(context).top);

/// The one page shell: title bar, optional validation banner, and a scrolling
/// body of sections. Forms, settings screens and plain lists all use it.
class BoxPage extends StatelessWidget {
  const BoxPage({
    super.key,
    required this.title,
    this.children = const [],
    this.actions = const [],
    this.menuItems = const [],
    this.primaryAction,
    this.confirmationAction,
    this.loading = false,
    this.error,
    this.absorbing = false,
    this.body,
  });
  final String title;
  final List<Widget> children;

  /// Replaces the default scrolling list. Pages that need their own scroll view
  /// (and gutters) keep the same title/action chrome without nesting scrollers.
  final Widget? body;
  final List<IconButtonData> actions;
  final List<PopupMenuItem> menuItems;
  final IconButtonData? primaryAction, confirmationAction;
  final bool loading;

  /// A validation or save failure shown above the body, as FlClash's
  /// `FormPage` shows it: the banner stands above the sections, outside the
  /// place the first one lands, so the rows keep their state and their place.
  final String? error;

  /// Blocks interaction with the body without unmounting it (a form saving in
  /// the background keeps its scroll position and focus).
  final bool absorbing;

  @override
  Widget build(BuildContext context) => Scaffold(
    title: context.tr(title),
    iconActions: actions,
    menuItems: menuItems,
    primaryAction: primaryAction,
    confirmationAction: confirmationAction,
    isLoading: loading,
    body: AbsorbPointer(
      absorbing: absorbing,
      // Prism's SectionsView lands a page's first section at one place below
      // the bar on every page, whether or not it opens on a caption; a page
      // drawing its own list starts it at `boxPagePadding`'s top instead.
      child:
          body ??
          SectionsView(
            banner: ErrorBanner(message: error),
            children: children,
          ),
    ),
  );
}

/// A validation or save failure above a form's rows, in the error container
/// colors (FlClash's `ErrorBanner`). An absent message leaves no row behind.
class ErrorBanner extends StatelessWidget {
  const ErrorBanner({super.key, required this.message});

  final String? message;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final message = this.message;
    // A save failure appears above the body while the reader is somewhere in
    // it, so the banner is a live region: the same contract the editors
    // declare for their own inline errors.
    return Semantics(
      container: true,
      liveRegion: true,
      child: AnimatedSize(
        duration: commonDuration,
        alignment: Alignment.topCenter,
        child: message == null
            ? const SizedBox(width: double.infinity)
            : _ErrorBannerRow(
                message: message,
                color: colorScheme.errorContainer,
                foregroundColor: colorScheme.onErrorContainer,
              ),
      ),
    );
  }
}

class _ErrorBannerRow extends StatelessWidget {
  const _ErrorBannerRow({
    required this.message,
    required this.color,
    required this.foregroundColor,
  });

  final String message;
  final Color color;
  final Color foregroundColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      margin: EdgeInsets.only(
        top: listHeaderPaddingOf(context).top,
        bottom: 16,
      ),
      padding: const EdgeInsets.all(16),
      decoration: ShapeDecoration(
        color: color,
        shape: AppShape.all(AppCorner.xl),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          GlyphIcon(
            AppGlyphs.error,
            size: 20.ap(context),
            color: foregroundColor,
          ),
          Expanded(
            child: Text(
              message,
              style: AppTextStyle.subheadline
                  .of(context)
                  .copyWith(color: foregroundColor),
            ),
          ),
        ],
      ),
    );
  }
}

/// Opens an app alert on Prism's floating-surface route, preserving its result.
Future<T?> showAppDialog<T>(
  BuildContext context, {
  required Widget child,
  bool dismissible = true,
}) => showFloatingDialog<T>(
  context: context,
  dismissible: dismissible,
  child: child,
);

/// The app's transient message, as prism layers it over the page.
void showAppBanner(
  BuildContext context,
  String text, {
  BannerLevel level = BannerLevel.info,
}) => BannerHost.maybeOf(context)?.show(text, level: level);

Future<T?> openPage<T>(BuildContext context, Widget page) =>
    showExtend<T>(context, builder: (_) => page);
Future<T?> openForm<T>(BuildContext context, Widget page) =>
    showFormSheet<T>(context: context, builder: (_) => page);

/// Applies the same edit guard to system back, sheet close and sheet dismissal.
class BoxEditGuard extends StatefulWidget {
  const BoxEditGuard({
    super.key,
    required this.dirty,
    required this.child,
    this.busy = false,
  });
  final bool dirty, busy;
  final Widget child;
  @override
  State<BoxEditGuard> createState() => _BoxEditGuardState();
}

class _BoxEditGuardState extends State<BoxEditGuard> {
  ValueNotifier<SheetDismissHandler?>? _dismissHandler;
  SheetDismissHandler? _previousHandler;
  bool _confirming = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final handler = SheetDismissScope.of(context);
    if (identical(handler, _dismissHandler)) return;
    _release();
    _dismissHandler = handler;
    _previousHandler = handler?.value;
    if (handler != null) handler.value = _dismiss;
  }

  void _release() {
    if (_dismissHandler?.value == _dismiss) {
      _dismissHandler!.value = _previousHandler;
    }
    _dismissHandler = null;
    _previousHandler = null;
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  Future<bool> _canLeave(BuildContext context) async {
    if (widget.busy || _confirming) return false;
    if (!widget.dirty) return true;
    _confirming = true;
    try {
      final discard = await confirm(
        context,
        'Discard changes?',
        action: 'Discard',
      );
      return mounted && discard && !widget.busy;
    } finally {
      _confirming = false;
    }
  }

  Future<void> _dismiss() async {
    if (await _canLeave(context) && mounted) context.safeNestedPop();
  }

  @override
  Widget build(BuildContext context) {
    final guarded = PopGuard(
      onPop: widget.dirty || widget.busy ? _canLeave : null,
      child: widget.child,
    );
    return SheetProvider.of(context)
            ?.copyWith(onClose: _dismiss, child: guarded) ??
        guarded;
  }
}

/// The rule for the two empty surfaces: the vendored [NullStatus] is what an
/// empty *collection* shows — it is how every list page draws "nothing here".
/// [EmptyState] is for a whole page that is unavailable or purely
/// informational, and it is the body [ErrorState] uses.
class EmptyState extends StatelessWidget {
  const EmptyState(
    this.title, {
    super.key,
    this.message,
    this.action,
    this.glyph = AppGlyphs.info,
  });
  final String title;
  final String? message;
  final Widget? action;
  final Glyph glyph;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 64, horizontal: 24),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        GlyphIcon(glyph, size: 56, color: context.colorScheme.onSurfaceVariant),
        const SizedBox(height: 20),
        Text(
          context.tr(title),
          style: AppTextStyle.title3.of(context),
          textAlign: TextAlign.center,
        ),
        if (message != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(
              context.tr(message!),
              textAlign: TextAlign.center,
              style: context.listSubtitleStyle,
            ),
          ),
        if (action != null)
          Padding(padding: const EdgeInsets.only(top: 16), child: action),
      ],
    ),
  );
}

class ErrorState extends StatelessWidget {
  const ErrorState(this.error, {super.key, this.retry});
  final Object error;
  final VoidCallback? retry;
  @override
  Widget build(BuildContext context) => EmptyState(
    'Error',
    message: BoxController.describe(error),
    action: retry == null
        ? null
        : FilledButton(onPressed: retry, child: Text(context.tr('Retry'))),
  );
}

Future<bool> confirm(
  BuildContext context,
  String title, {
  String? message,
  String action = 'Delete',
}) async {
  // The alert's own context is the one its navigator can pop.
  final result = await showFloatingDialog<bool>(
    context: context,
    child: Builder(
      builder: (context) => AlertDialog(
        title: context.tr(title),
        child: message == null ? null : Text(context.tr(message)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.tr('Cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.tr(action)),
          ),
        ],
      ),
    ),
  );
  return result ?? false;
}

class DetailRows extends StatelessWidget {
  const DetailRows(this.values, {super.key});
  final Map<String, dynamic> values;
  @override
  Widget build(BuildContext context) => generateGroup([
    for (final item in values.entries)
      ListItem(
        title: Text(context.tr(item.key)),
        subtitle: SelectableText(item.value?.toString() ?? '—'),
      ),
  ]);
}

/// A full-width content panel, one lightness step above its parent surface.
///
/// The alert radius belongs to dialogs, not ordinary cards. [BoxPanel] uses
/// the full-width `xl` token by default; a medium card can opt into `lg`.
/// A tappable panel is a Prism card, and its press is the kit's own.
class BoxPanel extends StatelessWidget {
  const BoxPanel({
    super.key,
    required this.child,
    this.onTap,
    this.padding = const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
    this.radius = AppCorner.xl,
    this.clipBehavior = Clip.antiAlias,
  });
  final Widget child;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry padding;
  final double radius;
  final Clip clipBehavior;

  @override
  Widget build(BuildContext context) {
    final level = context.raisedSurfaceLevel;
    final surface = level.colorOf(context.colorScheme);
    final padding = this.padding;
    final onTap = this.onTap;
    if (onTap == null) {
      return Surface(
        color: surface,
        shape: AppShape.all(radius),
        clipBehavior: clipBehavior,
        child: Padding(
          padding: padding,
          child: SurfaceScope(level: level, child: child),
        ),
      );
    }
    final inset = padding is EdgeInsets
        ? padding
        : const EdgeInsets.symmetric(horizontal: 20, vertical: 18);
    return Card(onPressed: onTap, radius: radius, padding: inset, child: child);
  }
}

/// A panel title's glyph, in the muted colour a secondary label takes.
class PressTintIcon extends StatelessWidget {
  const PressTintIcon(this.glyph, {super.key, this.size = 18});
  final Glyph glyph;
  final double size;

  @override
  Widget build(BuildContext context) =>
      GlyphIcon(glyph, size: size, color: context.colorScheme.onSurfaceVariant);
}

class PanelTitle extends StatelessWidget {
  const PanelTitle(this.title, this.glyph, {super.key, this.trailing});
  final String title;
  final Glyph glyph;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: 26 * MediaQuery.textScalerOf(context).scale(1),
      ),
      child: Row(
        children: [
          PressTintIcon(glyph),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              context.tr(title),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyle.subheadline.of(context, emphasized: true),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

String localDate(dynamic value) {
  final ms = (value as num?)?.toInt() ?? 0;
  if (ms <= 0) return '—';
  // libbox connection timestamps are milliseconds; do not infer fabricated ages.
  return DateTime.fromMillisecondsSinceEpoch(ms)
      .toLocal()
      .toString()
      .split('.')
      .first;
}
