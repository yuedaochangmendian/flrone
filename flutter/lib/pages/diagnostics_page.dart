// Upstream `settings_diagnostics`: export a diagnostics bundle for a bug report.
// The timed recording capture upstream also offers has no host implementation
// here, so this page is the export half only.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../widgets.dart';
import '../providers/box_providers.dart';
import '../services/diagnostics_bundle.dart';

class DiagnosticsPage extends ConsumerStatefulWidget {
  const DiagnosticsPage({super.key});

  @override
  ConsumerState<DiagnosticsPage> createState() => _DiagnosticsPageState();
}

class _DiagnosticsPageState extends ConsumerState<DiagnosticsPage> {
  bool _exporting = false;

  /// Builds the bundle and hands it to the platform save picker. The bundle
  /// reads the core's memory metrics, which can take a moment, so the toolbar
  /// says so instead of going silent.
  Future<void> _export() async {
    if (_exporting) return;
    final box = ref.read(boxControllerProvider);
    setState(() => _exporting = true);
    showAppBanner(context, context.tr('Preparing diagnostics…'));
    try {
      // The row promises logs, so the bundle must carry them: the builder takes
      // the tail as text and keeps only what fits its budget.
      final tail = box.logs
          .map((row) => row['message']?.toString() ?? '')
          .where((message) => message.isNotEmpty)
          .join('\n');
      final bundle = await DiagnosticsBundleBuilder(
        box: box,
        logTail: tail,
      ).build();
      final saved = await box.documentSave(
        DiagnosticsBundleBuilder.fileName(DateTime.now()),
        bundle,
        // The bundle redacted its own free-text sections through the host redactor
        // as it assembled them. A second blanket pass here would also redact
        // [settings], whose long camelCase keys the BASE64 rule turns into <key>.
        redact: false,
      );
      if (mounted && saved != null) {
        box.showMessage(
          context.tr(saved == true ? 'Exported' : 'Export failed'),
        );
      }
    } catch (error) {
      box.report(error);
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) => BoxPage(
    title: 'Diagnostics',
    children: [
      generateSection(
        title: context.tr('Diagnostics bundle'),
        items: [
          ListItem(
            leading: const GlyphIcon(AppGlyphs.export),
            title: Text(context.tr('Export diagnostics')),
            subtitle: Text(
              context.tr(
                'Settings, logs and core state, with secrets redacted',
              ),
            ),
            trailing: _exporting ? const ActivityIndicator(size: 18) : null,
            onTap: _exporting ? null : _export,
          ),
        ],
        footer: context.tr(
          'Attach the saved file to a bug report. Passwords and keys are removed.',
        ),
      ),
    ],
  );
}
