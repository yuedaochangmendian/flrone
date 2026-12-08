// Upstream's compound test (`dialog_compound_test.cpp`): one run performs the
// steps the preset enables, in order. The four `compound_test_*` settings were
// stored and read by nothing; this is the consumer that makes them mean something.
//
// Every step reuses an existing API: the URL and speed steps are the same test
// session with a different kind, the service check is ConnectivityStore.runAll,
// and removal is the session's own remove action. Nothing new is invented on the
// kernel side.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../widgets.dart';
import '../providers/box_providers.dart';

class CompoundTestPage extends ConsumerStatefulWidget {
  const CompoundTestPage({super.key});

  @override
  ConsumerState<CompoundTestPage> createState() => _CompoundTestPageState();
}

class _CompoundTestPageState extends ConsumerState<CompoundTestPage> {
  final List<_Step> _steps = [];
  bool _running = false;
  bool _started = false;

  /// One session run: start it, then wait for the session to report itself
  /// finished. The event is the same one the batch panel draws.
  Future<void> _runSession(Json args) async {
    final box = ref.read(boxControllerProvider);
    final done = Completer<void>();
    final sub = ref.listenManual<Json>(testSessionProvider, (previous, next) {
      final active = ((next['kind'] as num?) ?? -1).toInt() >= 0;
      if (active && next['running'] != true && !done.isCompleted) {
        done.complete();
      }
    });
    try {
      if (!await box.groupTestSessionStartChecked(args)) {
        throw StateError('the test session did not start');
      }
      await done.future.timeout(const Duration(minutes: 10));
    } finally {
      sub.close();
    }
  }

  Future<void> _run() async {
    if (_running) return;
    final settings = ref.read(settingsProvider);
    final box = ref.read(boxControllerProvider);
    final groupId = box.configurations.isEmpty
        ? 0
        : ((box.configurations.first['id'] as num?)?.toInt() ?? 0);
    final wantUrl = settings['compoundTestUrl'] != false;
    final wantSpeed = settings['compoundTestSpeed'] != false;
    final wantServices = settings['compoundTestServices'] == true;
    final wantRemove = settings['compoundTestRemoveUnavailable'] == true;
    setState(() {
      _running = true;
      _started = true;
      _steps.clear();
      if (wantUrl) _steps.add(_Step('URL test'));
      if (wantSpeed) _steps.add(_Step('Speed test'));
      if (wantServices) _steps.add(_Step('Service check'));
      if (wantRemove) _steps.add(_Step('Remove unavailable nodes'));
    });
    for (final step in _steps) {
      if (!mounted) return;
      setState(() => step.state = _StepState.running);
      try {
        switch (step.label) {
          case 'URL test':
            await _runSession({'kind': 0, 'groupId': groupId, 'speedMode': -1});
          case 'Speed test':
            await _runSession({
              'kind': 2,
              'groupId': groupId,
              'speedMode': (settings['speedTestMode'] as num?)?.toInt() ?? 0,
            });
          case 'Service check':
            // `compound_test_service_ids` scopes which services the step probes;
            // an empty selection means the store's own current set.
            final ids = [
              for (final id
                  in (settings['compoundTestServiceIds'] as List? ?? const []))
                if (id is String && id.isNotEmpty) id,
            ];
            await ref
                .read(connectivityStoreProvider)
                .runAll(ids: ids.isEmpty ? null : ids);
          case 'Remove unavailable nodes':
            final session = ref.read(testSessionProvider);
            final removed = (session['removed'] as List? ?? const []);
            final ids = [
              for (final row in rows(session['rows']))
                if (row['failed'] == true && !removed.contains(row['id']))
                  (row['id'] as num).toInt(),
            ];
            if (ids.isNotEmpty) await box.groupTestSessionRemove(ids);
            step.detail = '${ids.length}';
        }
        if (!mounted) return;
        setState(() => step.state = _StepState.done);
      } catch (error) {
        if (!mounted) return;
        setState(() {
          step.state = _StepState.failed;
          step.detail = BoxController.describe(error);
        });
        // A failed step does not abort the run: the remaining steps still answer
        // their own question, and each row shows what happened.
      }
    }
    if (mounted) setState(() => _running = false);
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final enabled = [
      if (settings['compoundTestUrl'] != false) 'URL test',
      if (settings['compoundTestSpeed'] != false) 'Speed test',
      if (settings['compoundTestServices'] == true) 'Service check',
      if (settings['compoundTestRemoveUnavailable'] == true)
        'Remove unavailable nodes',
    ];
    return BoxPage(
      title: 'Compound test',
      children: [
        generateSection(
          title: context.tr('Steps'),
          items: [
            if (enabled.isEmpty)
              ListItem(title: Text(context.tr('No steps enabled')))
            else
              for (final label in enabled)
                ListItem(
                  title: Text(context.tr(label)),
                  trailing: const GlyphIcon(AppGlyphs.check),
                ),
          ],
          footer: context.tr(
            'The steps one compound run performs, in this order.',
          ),
        ),
        generateSection(
          items: [
            ListItem(
              leading: const GlyphIcon(AppGlyphs.bolt),
              title: Text(context.tr('Run compound test')),
              trailing: _running ? const ActivityIndicator(size: 18) : null,
              onTap: _running || enabled.isEmpty ? null : _run,
            ),
          ],
        ),
        if (_started)
          generateSection(
            title: context.tr('Progress'),
            items: [
              for (final step in _steps)
                ListItem(
                  title: Text(context.tr(step.label)),
                  subtitle: step.detail == null ? null : Text(step.detail!),
                  trailing: switch (step.state) {
                    _StepState.waiting => const GlyphIcon(AppGlyphs.clock),
                    _StepState.running => const ActivityIndicator(size: 18),
                    _StepState.done => const GlyphIcon(AppGlyphs.check),
                    _StepState.failed => const GlyphIcon(AppGlyphs.error),
                  },
                ),
            ],
          ),
      ],
    );
  }
}

enum _StepState { waiting, running, done, failed }

class _Step {
  _Step(this.label);
  final String label;
  _StepState state = _StepState.waiting;
  String? detail;
}
