import 'dart:io';

import 'package:flutter/foundation.dart' show LicenseRegistry;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/update_download.dart';
import '../widgets.dart';
import '../providers/box_providers.dart';

// Hero and link badges adapted from FlClash v0.9.2 views/about.dart.
const repositoryUrl = 'https://github.com/yuedaochangmendian/flrone';

/// The release dialog a manual check opens. The dashboard's cached update badge reuses the
/// same flow, so both paths offer the same notes, download link and — when the release
/// carries an update manifest — a checksum-verified download followed by the installer.
Future<void> showUpdateDialog(
  BuildContext context,
  BoxController box,
  Json result, {
  UpdateDownloader? downloader,
}) => showAppDialog<void>(
  context,
  child: _UpdateDialog(result: result, box: box, downloader: downloader),
);

/// One external row, shared by the page and the licence alert. It reads the
/// controller from the context so a plain dialog can build the same row.
Widget _aboutLink(
  BuildContext context,
  Glyph glyph,
  String title,
  String label,
  String url,
) => ListItem(
  leading: _LinkBadge(glyph: glyph),
  title: Text(context.tr(title)),
  subtitle: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
  trailing: const GlyphIcon(AppGlyphs.openExternal),
  onTap: () => context.box.openUrl(url),
);

/// The legal, support and kernel-licence rows the GPL badge opens. They lived as
/// two more sections on the page; behind the badge they are one place a reader
/// looks for exactly this, and the page keeps only what identifies the build.
List<Widget> _legalAndLicenceLinks(BuildContext context) => [
  _aboutLink(
    context,
    AppGlyphs.code,
    'Privacy policy',
    'No account, no analytics; local data only',
    '$repositoryUrl/blob/main/docs/privacy.md',
  ),
  _aboutLink(
    context,
    AppGlyphs.code,
    'Terms of service',
    'GPL-3.0 app; usage terms',
    '$repositoryUrl/blob/main/docs/terms.md',
  ),
  _aboutLink(
    context,
    AppGlyphs.settings,
    'Support / feedback',
    'Open an issue with app version, OS and device',
    '$repositoryUrl/issues/new',
  ),
  // "Rate the app" is gone: the app is not published on Play (the listing for
  // com.throneflclash is a 404), so the row promised a page that does not
  // exist. Feedback goes through the issues row above.
  // Kernel third-party licence sources, kept in step with the repository-root
  // NOTICE: the embedded libthrone.so is built from these upstreams.
  _aboutLink(
    context,
    AppGlyphs.star,
    'Kernel: sbextend fork',
    'yuedaochangmendian/sbextend · GPL-3.0 + name/association term',
    'https://github.com/yuedaochangmendian/sbextend',
  ),
  _aboutLink(
    context,
    AppGlyphs.star,
    'Ported from MiChongs/sing-box',
    'MiChongs/sing-box · GPL-3.0 · REALITY / XHTTP / VLESS-encryption',
    'https://github.com/MiChongs/sing-box',
  ),
  _aboutLink(
    context,
    AppGlyphs.star,
    'Throne base (alpha.16)',
    'throneproj/Throne · throneproj/sing-box · GPL-3.0',
    'https://github.com/throneproj/Throne',
  ),
  _aboutLink(
    context,
    AppGlyphs.star,
    'sing-box upstream',
    'SagerNet/sing-box · GPL-3.0',
    'https://github.com/SagerNet/sing-box',
  ),
  _aboutLink(
    context,
    AppGlyphs.code,
    'Full licence text & NOTICE',
    'GPL-3.0 + kernel additional term',
    '$repositoryUrl/blob/main/NOTICE',
  ),
];

/// The open-source licences the app ships, gathered from the registry
/// [main] fills and shown in a Prism alert in place of Material's licence
/// page, with the legal and attribution rows above them. Reading the registry up
/// front keeps the dialog a plain widget.
Future<void> showLicensesDialog(BuildContext context) async {
  final licenses = <String>[];
  await for (final entry in LicenseRegistry.licenses) {
    licenses.add(
      entry.paragraphs.map((paragraph) => paragraph.text).join('\n\n'),
    );
  }
  if (!context.mounted) {
    return;
  }
  await showAppDialog<void>(
    context,
    child: AlertDialog(
      title: context.tr('Licenses'),
      hasFields: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420, maxHeight: 480),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 16,
            children: [
              ..._legalAndLicenceLinks(context),
              for (final license in licenses)
                Text(
                  license,
                  style: AppTextStyle.footnote
                      .of(context)
                      .copyWith(height: 1.4),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _UpdateDialog extends StatefulWidget {
  const _UpdateDialog({
    required this.result,
    required this.box,
    this.downloader,
  });

  final Json result;
  final BoxController box;

  /// Tests inject the downloader so the cancel on [dispose] is observable
  /// without a real transfer; the app leaves it null and creates its own.
  final UpdateDownloader? downloader;

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  String? _text(String key) {
    final value = widget.result[key];
    return value is String && value.isNotEmpty ? value : null;
  }

  late final String? _apkUrl = _text('downloadUrl');
  late final String? _sha256 = _text('sha256');
  late final String? _apkName = _text('apkName');
  late final String? _updateDirPath = _text('updateDir');

  /// An in-app install is possible only when the checker's manifest (throne-update.json)
  /// carried this ABI's APK with a digest, size and file name; otherwise the release page
  /// stays the only download destination (the pre-loop behaviour, pinned by tests).
  late final bool _installable =
      _apkUrl != null &&
      _sha256 != null &&
      RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(_sha256) &&
      _apkName != null &&
      _updateDirPath != null &&
      widget.result['size'] is num &&
      (widget.result['size'] as num) > 0;

  bool _running = false;

  /// The download verified and the install request reached the host; the system
  /// dialog (or a failure notification) takes the conversation from here.
  bool _installRequested = false;
  int _done = 0, _total = 0;
  String? _status, _error;
  UpdateDownloader? _downloader;

  @override
  void dispose() {
    // Closing the dialog mid-download aborts the stream and removes the part file.
    _downloader?.cancel();
    super.dispose();
  }

  Future<void> _downloadAndInstall() async {
    if (_running || !_installable) return;
    final size = (widget.result['size'] as num).toInt();
    setState(() {
      _running = true;
      _error = null;
      _status = null;
      _done = 0;
      _total = size;
    });
    _downloader = widget.downloader ?? UpdateDownloader();
    try {
      // The pipeline runs install only after the checksum passed; the host re-verifies.
      await downloadAndInstallUpdate(
        url: _apkUrl!,
        sha256: _sha256!,
        size: size,
        fileName: _apkName!,
        updateDir: Directory(_updateDirPath!),
        // The same instance dispose() cancels: leaving it out left a closed
        // dialog's transfer running to completion.
        downloader: _downloader,
        onProgress: (done, total) {
          if (!mounted) return;
          setState(() {
            _done = done;
            _total = total;
          });
        },
        install: (path) async {
          if (!mounted) return;
          setState(() => _status = context.tr('Installing the update…'));
          await widget.box.updatesInstall(path);
        },
      );
      if (!mounted) return;
      setState(() {
        _running = false;
        _installRequested = true;
        _status = context.tr('Confirm the installation in the system dialog.');
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _running = false;
        _error = error.toString();
      });
    }
  }

  String _sizeLabel(int bytes) => bytes >= (1 << 20)
      ? '${(bytes / (1 << 20)).toStringAsFixed(1)} MB'
      : '${(bytes / (1 << 10)).toStringAsFixed(0)} KB';

  @override
  Widget build(BuildContext context) {
    final colors = context.colorScheme;
    final result = widget.result;
    final available = result['available'] == true;
    final notes = result['notes'] is String ? result['notes'] as String : '';
    final notesZh = result['notesZh'] is String
        ? result['notesZh'] as String
        : '';
    // The browser fallback keeps the pre-loop semantics: a file-less offer points at
    // the release page (its download destination), not at an empty string.
    final browserUrl = _apkUrl ?? _text('url');
    final fallbackUrl = browserUrl ?? '$repositoryUrl/releases';
    final fallbackLabel = _apkUrl != null ? 'Download' : 'Releases';
    final statusStyle = AppTextStyle.footnote
        .of(context)
        .copyWith(color: colors.onSurfaceVariant, height: 1.4);
    return AlertDialog(
      title: context.tr(available ? 'Update available' : 'Check for updates'),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 12,
            children: [
              Text(
                available
                    ? 'Flrone ${result['version']}'
                    : context.tr(
                        result['hasMetadata'] == false
                            ? 'No release metadata available'
                            : 'You are up to date',
                      ),
              ),
              if (available && (notes.isNotEmpty || notesZh.isNotEmpty))
                _UpdateNotes(english: notes, chinese: notesZh),
              if (available && _running && _total > 0) ...[
                LinearProgressIndicator(value: _done / _total),
                Text(
                  '${_sizeLabel(_done)} / ${_sizeLabel(_total)}',
                  style: statusStyle,
                ),
              ],
              if (_status != null) Text(_status!, style: statusStyle),
              if (_error != null)
                Text(
                  _error!,
                  style: AppTextStyle.footnote
                      .of(context)
                      .copyWith(color: colors.error, height: 1.4),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.tr('Close')),
        ),
        if (available || result['hasMetadata'] == false)
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              widget.box.openUrl(fallbackUrl);
            },
            child: Text(context.tr(fallbackLabel)),
          ),
        if (available && _installable)
          TextButton(
            onPressed: _running || _installRequested
                ? null
                : _downloadAndInstall,
            child: Text(context.tr('Download & install')),
          ),
      ],
    );
  }
}

/// A version's release notes in the dialog. The language row reads like the
/// repo README's "Other languages" line — the names sit side by side and one is
/// shown at a time — and a long note opens collapsed with an explicit expand.
class _UpdateNotes extends StatefulWidget {
  const _UpdateNotes({required this.english, required this.chinese});
  final String english, chinese;
  @override
  State<_UpdateNotes> createState() => _UpdateNotesState();
}

class _UpdateNotesState extends State<_UpdateNotes> {
  /// Roughly a phone dialog's first screen; anything taller stays behind the
  /// expand button so the dialog still shows its title, version and actions.
  static const _collapsedHeight = 220.0;
  String? _language;
  bool _expanded = false;

  bool get _bilingual => widget.english.isNotEmpty && widget.chinese.isNotEmpty;

  /// The reader's language when it has notes, otherwise whichever exists.
  String get _selected => _language ??=
      _bilingual &&
          Localizations.localeOf(context).languageCode.startsWith('zh')
      ? 'zh'
      : widget.english.isNotEmpty
      ? 'en'
      : 'zh';

  String get _text => _selected == 'zh' ? widget.chinese : widget.english;

  Widget _languageLink(String code, String label) {
    final selected = _selected == code;
    final colors = context.colorScheme;
    // F-UI-13: the link keeps its small visual, but PressSurface lays the
    // theme's 48dp tap target out around it instead of the 22dp ink it had.
    return PressSurface(
      fill: Colors.transparent,
      shape: AppShape.all(AppCorner.xs),
      tapTarget: Card.tapTargetOf(context),
      minimum: const BoxConstraints(minHeight: 22),
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
      onPressed: selected
          ? null
          : () => setState(() {
              _language = code;
              _expanded = false;
            }),
      child: Text(
        label,
        style: AppTextStyle.footnote
            .of(context)
            .copyWith(
              color: selected ? colors.primary : colors.onSurfaceVariant,
              fontWeight: selected ? FontWeight.w600 : null,
              decoration: selected ? null : TextDecoration.underline,
              decorationColor: colors.onSurfaceVariant,
            ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = _text;
    final colors = context.colorScheme;
    final style = AppTextStyle.footnote
        .of(context)
        .copyWith(color: colors.onSurfaceVariant, height: 1.55);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_bilingual)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _languageLink('zh', '简体中文'),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Text(
                    '·',
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: colors.outline),
                  ),
                ),
                _languageLink('en', 'English'),
              ],
            ),
          ),
        LayoutBuilder(
          builder: (context, constraints) {
            final painter = TextPainter(
              text: TextSpan(text: text, style: style),
              textDirection: Directionality.of(context),
              textScaler: MediaQuery.textScalerOf(context),
              locale: Localizations.localeOf(context),
            )..layout(maxWidth: constraints.maxWidth);
            final fullHeight = painter.height;
            painter.dispose();
            final tooLong = fullHeight > _collapsedHeight;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AnimatedSize(
                  duration: context.motionDuration(
                    const Duration(milliseconds: 200),
                  ),
                  alignment: Alignment.topCenter,
                  child: SizedBox(
                    width: double.infinity,
                    height: tooLong && !_expanded
                        ? _collapsedHeight
                        : fullHeight,
                    child: ClipRect(
                      child: OverflowBox(
                        alignment: Alignment.topLeft,
                        minWidth: constraints.maxWidth,
                        maxWidth: constraints.maxWidth,
                        minHeight: 0,
                        maxHeight: double.infinity,
                        child: SelectableText(text, style: style),
                      ),
                    ),
                  ),
                ),
                if (tooLong)
                  TextButton(
                    onPressed: () => setState(() => _expanded = !_expanded),
                    child: Text(
                      context.tr(_expanded ? 'Show less' : 'Show more'),
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class AboutPage extends ConsumerStatefulWidget {
  const AboutPage({super.key});
  @override
  ConsumerState<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends ConsumerState<AboutPage> {
  bool _checking = false;
  bool _dialogOpen = false;

  Future<void> _check() async {
    if (_checking || _dialogOpen) return;
    final box = ref.read(boxControllerProvider);
    setState(() => _checking = true);
    try {
      final result = json(await box.updatesCheck());
      if (!mounted) return;
      // Release the page's loading state for the dialog (the loading overlay
      // would animate behind it forever) but keep the button locked with
      // `_dialogOpen`: releasing it here let a second check stack another
      // dialog on top of the first.
      setState(() {
        _checking = false;
        _dialogOpen = true;
      });
      await showUpdateDialog(context, box, result);
    } catch (error) {
      box.report(error);
    } finally {
      if (mounted) {
        setState(() {
          _checking = false;
          _dialogOpen = false;
        });
      }
    }
  }

  Widget _link(Glyph glyph, String title, String label, String url) =>
      _aboutLink(context, glyph, title, label, url);

  @override
  Widget build(BuildContext context) {
    final colors = context.colorScheme;
    final version = ref.watch(versionProvider),
        coreVersion = ref.watch(coreVersionProvider),
        coreRefShort = ref.watch(coreRefShortProvider);
    return BoxPage(
      title: 'About',
      loading: _checking,
      children: [
        Column(
          children: [
            // The launcher's own artwork: the watercolour range the app icon is cut from.
            // A 0.5dp hairline separates the icon edge from the page surface; it rides
            // the theme's outline so it stays visible in both light and dark mode.
            DecoratedBox(
              decoration: ShapeDecoration(
                shape: AppShape.all(AppCorner.lg).copyWith(
                  side: BorderSide(
                    color: colors.outline.withValues(alpha: 0.08),
                    width: 0.5,
                  ),
                ),
                image: const DecorationImage(
                  image: AssetImage('assets/images/app_icon.webp'),
                  fit: BoxFit.cover,
                ),
              ),
              child: const SizedBox.square(dimension: 96),
            ),
            const SizedBox(height: 20),
            Text(
              'Flrone',
              style: AppTextStyle.title2.of(context, emphasized: true),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                // The version badge is the update entry; the licence badge opens the
                // licence page. The separate button and "Open-source licenses" row
                // are gone.
                _Pill(
                  label: 'v$version',
                  color: colors.primary,
                  foreground: colors.onPrimary,
                  onPressed: _checking || _dialogOpen ? null : _check,
                ),
                _Pill(
                  label: 'GPL-3.0',
                  color: context.raisedSurfaceLevel.colorOf(colors),
                  foreground: colors.onSurfaceVariant,
                  onPressed: () => showLicensesDialog(context),
                ),
              ],
            ),
            const SizedBox(height: 16),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Text(
                context.tr(
                  'A sing-box client with the FlClash Android interface.',
                ),
                textAlign: TextAlign.center,
                style: AppTextStyle.subheadline
                    .of(context)
                    .copyWith(color: colors.onSurfaceVariant, height: 1.5),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        generateSection(
          title: context.tr('More'),
          items: [
            _link(
              AppGlyphs.code,
              'Source code',
              'yuedaochangmendian/flrone',
              repositoryUrl,
            ),
            // The core reports its own injected version; the short ref says which upstream commit
            // the AAR was built from, which is what a bug report needs when a pin moves.
            _link(
              AppGlyphs.cpu,
              'Core',
              [
                'sing-box',
                coreVersion,
                if (coreRefShort.isNotEmpty) '($coreRefShort)',
              ].where((part) => part.isNotEmpty).join(' '),
              'https://github.com/yuedaochangmendian/sing-box-ext',
            ),
            // The interface follows the v0.9.3/0.9.4 surface (see components/configuration_card.dart);
            // no exact 0.9.4 commit is pinned here, so link to the repo rather than a stale ref.
            _link(
              AppGlyphs.paintbrush,
              'FlClash interface',
              'chen08209/FlClash · v0.9.4 · GPL-3.0',
              'https://github.com/chen08209/FlClash',
            ),
            // Credit where it is due: B-box's bridge + Flutter-module setup is the early
            // migration approach this port follows; Bettbox is the detailed feature reference.
            _link(
              AppGlyphs.star,
              'B-box: early migration approach',
              'giturass/B-box',
              'https://github.com/giturass/B-box',
            ),
            _link(
              AppGlyphs.star,
              'Bettbox: detailed feature reference',
              'appshubcc/Bettbox',
              'https://github.com/appshubcc/Bettbox',
            ),
            // The legal, support and kernel-attribution rows are behind the GPL-3.0
            // badge above, beside the licence texts they belong with. What stays here
            // is what identifies this build and the work it follows.
          ],
        ),
      ],
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({
    required this.label,
    required this.color,
    required this.foreground,
    this.onPressed,
  });
  final String label;
  final Color color, foreground;
  final VoidCallback? onPressed;
  @override
  Widget build(BuildContext context) => PressSurface(
    fill: color,
    shape: AppShape.full,
    foreground: foreground,
    onPressed: onPressed,
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
    // F-UI-13: the version/licence entries are 24dp of text; the theme's 48dp
    // tap target is laid out around that visual.
    tapTarget: Card.tapTargetOf(context),
    child: Text(
      label,
      style: AppTextStyle.caption1
          .of(context, emphasized: true)
          .copyWith(color: foreground),
    ),
  );
}

class _LinkBadge extends StatelessWidget {
  const _LinkBadge({required this.glyph});
  final Glyph glyph;
  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: ShapeDecoration(
      color: context.raisedSurfaceLevel.colorOf(context.colorScheme),
      shape: AppShape.md,
    ),
    child: SizedBox.square(
      dimension: 40,
      child: Center(
        child: GlyphIcon(
          glyph,
          size: 20,
          color: context.colorScheme.onSurfaceVariant,
        ),
      ),
    ),
  );
}
