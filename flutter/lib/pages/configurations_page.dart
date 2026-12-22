import 'dart:async';

import 'package:flutter/services.dart';

import '../widgets.dart';
import '../components/configuration_card.dart';
import '../components/refresh_scroll_view.dart';
import 'configuration_actions.dart';
import 'configuration_details_page.dart';
import 'configuration_form.dart';
import 'configuration_order_page.dart';
import 'nodes_page.dart';
import 'protocol_form_page.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';

class ConfigurationsPage extends ConsumerStatefulWidget {
  const ConfigurationsPage({
    super.key,
    this.picker = false,
    this.nodes = false,
  });
  final bool picker;

  /// Opens on the node page instead of the profile grid. The add sheet's typed
  /// node create ends here: the row lands in the hidden single-node container,
  /// which the grid never lists, so the node page is where it is visible.
  final bool nodes;

  @override
  ConsumerState<ConfigurationsPage> createState() => _ConfigurationsPageState();
}

class _ConfigurationsPageState extends ConsumerState<ConfigurationsPage>
    with SingleTickerProviderStateMixin {
  final _updating = <int>{};
  bool _updatingAll = false;

  /// A profile card's `id` is its subscription group id (FlroneCatalog.profileOf), so the
  /// live queue state pushed by `subscriptionState` maps straight onto it. OR-ing this
  /// into `_updating` keeps the spinner up for the whole download: `configurationUpdate` only
  /// awaits the enqueue, which returns in milliseconds.
  ///
  /// A partial profile row (the wire can publish one while the profiles
  /// document is still being seeded, see ConfigurationStats) has no group id:
  /// it is never queued, so reading the queue state must not cast its `null`.
  bool _isUpdating(BoxController box, dynamic id) {
    final key = id is num ? id.toInt() : int.tryParse('$id');
    return _updating.contains(id) ||
        (key != null && (box.subscriptionStates[key] ?? 0) != 0);
  }

  /// Whether any remote group is currently queued/running. Used by the "Update all"
  /// guard so a second tap cannot be dispatched while downloads are still in flight.
  bool _anyUpdating(BoxController box) =>
      _updating.isNotEmpty ||
      box.subscriptionStates.values.any((state) => state != 0);

  /// The menu's single refresh: one profile, so a refusal is one snackbar.
  /// "Update all" uses [BoxController.configurationUpdateOutcome] instead — N
  /// snackbars for one tap is exactly what its aggregate replaces.
  Future<void> _update(Json profile) async {
    final id = (profile['id'] as num?)?.toInt();
    if (id == null || _updating.contains(id)) return;
    setState(() => _updating.add(id));
    try {
      await ref.read(boxControllerProvider).configurationUpdate(id);
    } finally {
      if (mounted) setState(() => _updating.remove(id));
    }
  }

  /// How long a run waits for the host's first queue-state event before it
  /// accepts "nothing is queued" as the truth. The enqueue returns before the
  /// state event lands, and a summary printed then would call a profile that
  /// has not downloaded yet a success.
  static const _stateGrace = Duration(milliseconds: 600);

  /// A hung download must not pin the summary forever: the run reports the
  /// failures it has collected by this point.
  static const _runTimeout = Duration(minutes: 5);

  /// The settle window's beat.
  static const _pollInterval = Duration(milliseconds: 200);

  /// The profile name a report's `groupName` is matched against. Group display
  /// names are profile names (`FlroneCatalog.profileOf`), so one lookup serves
  /// both the enqueue failures and the download reports.
  static String _nameOf(Json profile) => profile['name']?.toString() ?? '';

  /// Every remote profile in one run, ending in **one** result surface: the
  /// failures are collected per profile (name + error) instead of arriving as
  /// one snackbar each, and the successes are counted. FlClash's update-all
  /// ends the same way (`profiles.dart` updateAll).
  Future<void> _updateAll() async {
    final box = ref.read(boxControllerProvider);
    if (_updatingAll || _anyUpdating(box)) return;
    final profiles = List<Json>.of(box.configurations)
        .where((p) => p['remote'] == true)
        .toList();
    if (profiles.isEmpty) return;
    // Quiets the per-item report surfaces for the span of the run: the queue's
    // own errors land in the collector, not in one snackbar per subscription.
    final collector = SubscriptionReportCollector();
    box.subscriptionCollector = collector;
    setState(() => _updatingAll = true);
    final attempted = <String>[];
    final failures = <String>[];
    final failedNames = <String>{};
    // Unnamed error reports cannot be pinned to a profile and must not be
    // counted as a failed profile (the success count is attempted - failures).
    // They are still shown, beside the named failures.
    final otherErrors = <String>[];
    final targets = <int>{};
    final namesById = <int, String>{};
    try {
      // Native profile writes share a mutex; keep updates serialized.
      for (final profile in profiles) {
        // A stop mid-run (remote session, page gone) reports what it has.
        if (!mounted || box.remote) break;
        final name = _nameOf(profile);
        final id = (profile['id'] as num?)?.toInt() ?? 0;
        if (id > 0) {
          targets.add(id);
          namesById[id] = name;
        }
        attempted.add(name);
        if (id <= 0) {
          // A partial row has no group to refresh; count it as the failure it is.
          failedNames.add(name);
          failures.add('$name: ${context.tr('Unavailable')}');
          continue;
        }
        final error = await _enqueue(box, profile);
        if (error != null) {
          failedNames.add(name);
          failures.add('$name: $error');
        }
      }
      // The enqueues alone say nothing about the downloads: wait for the queue
      // to let them go before the summary claims a result.
      if (mounted && !box.remote) {
        final completed = await _awaitRun(box, targets);
        if (!mounted) return;
        if (!completed) {
          // Still queued at the deadline is not a success. Name those profiles
          // so the summary cannot count them as updated.
          for (final id in targets) {
            if (!box.subscriptionStates.containsKey(id)) continue;
            final name = namesById[id] ?? '$id';
            if (failedNames.add(name)) {
              failures.add('$name: ${context.tr('Timeout')}');
            }
          }
        }
      }
    } finally {
      // One-shot seam: a leftover collector would silence every later report.
      if (identical(box.subscriptionCollector, collector)) {
        box.subscriptionCollector = null;
      }
      if (mounted) setState(() => _updatingAll = false);
    }
    _foldReports(collector, failedNames, failures, otherErrors);
    if (!mounted) return;
    _showUpdateResult(attempted, failures, otherErrors);
  }

  /// Enqueues one refresh and answers the host's refusal, without a snackbar.
  Future<String?> _enqueue(BoxController box, Json profile) async {
    final id = (profile['id'] as num?)?.toInt();
    if (id == null) return null;
    setState(() => _updating.add(id));
    try {
      return (await box.configurationUpdateOutcome(id)).error;
    } finally {
      if (mounted) setState(() => _updating.remove(id));
    }
  }

  /// Waits until no target group is queued or running, so the aggregate can
  /// tell a finished download from a queued one. Bounded by [_runTimeout].
  ///
  /// Answers whether every target left the queue. A false answer means the
  /// caller must not count the still-queued profiles as updated.
  ///
  /// The window is counted in polls, not wall-clock time: the delay is what
  /// drives it (a widget test's fake clock advances `Future.delayed` but not
  /// `DateTime.now()`, which would make the loop spin for real minutes).
  Future<bool> _awaitRun(BoxController box, Set<int> targets) async {
    if (targets.isEmpty) return true;
    final gracePolls =
        _stateGrace.inMilliseconds ~/ _pollInterval.inMilliseconds;
    final maxPolls = _runTimeout.inMilliseconds ~/ _pollInterval.inMilliseconds;
    var queued = false;
    for (var poll = 0; poll < maxPolls; poll++) {
      if (!mounted || box.remote) return false;
      final busy = targets.any(box.subscriptionStates.containsKey);
      queued = queued || busy;
      if (!busy && (queued || poll >= gracePolls)) return true;
      await Future<void>.delayed(_pollInterval);
    }
    return false;
  }

  /// Folds the run's held reports into the same failure list as the enqueue
  /// refusals. Only `error` reports are failures; a popup/status line belongs to
  /// a profile that did download, and its change window was traded for this
  /// surface on purpose.
  void _foldReports(
    SubscriptionReportCollector collector,
    Set<String> failedNames,
    List<String> failures,
    List<String> otherErrors,
  ) {
    for (final report in collector.reports) {
      if (report['kind'] != 'error') continue;
      final text = report['text']?.toString() ?? '';
      final name = report['groupName']?.toString() ?? '';
      // An unnamed report cannot be pinned on a profile, so it must not count
      // as a failed profile. Its text is still surfaced through `otherErrors`.
      if (name.isEmpty) {
        otherErrors.add(text);
      } else if (failedNames.add(name)) {
        failures.add('$name: $text');
      }
    }
  }

  /// The run's one result: a banner when every profile made it, a dialog that
  /// lists the failures beside the success count when some did not.
  void _showUpdateResult(
    List<String> attempted,
    List<String> failures,
    List<String> otherErrors,
  ) {
    // The successes are the attempted profiles no failure names, so the count
    // can never claim more than the run actually started. Unnamed errors are
    // not profiles and are deliberately excluded from `failures`.
    final updated = (attempted.length - failures.length).clamp(
      0,
      attempted.length,
    );
    final details = [...failures, ...otherErrors];
    if (details.isEmpty) {
      showAppBanner(
        context,
        context
            .tr('Updated {count} profiles')
            .replaceAll('{count}', '$updated'),
      );
      return;
    }
    showAppDialog<void>(
      context,
      child: Builder(
        builder: (dialogContext) => AlertDialog(
          title: dialogContext.tr('Some profiles were not updated'),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 12,
              children: [
                Text(
                  dialogContext
                      .tr('Updated: {updated} · Failed: {failed}')
                      .replaceAll('{updated}', '$updated')
                      .replaceAll('{failed}', '${failures.length}'),
                ),
                // A long list scrolls inside the alert; the summary and the retry
                // hint stay put, so neither can be scrolled out of the message.
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 280),
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 8,
                      children: [
                        for (final failure in details) SelectableText(failure),
                      ],
                    ),
                  ),
                ),
                Text(
                  dialogContext.tr(
                    'Tap update all again to retry the failed profiles.',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () =>
                  Clipboard.setData(ClipboardData(text: details.join('\n'))),
              child: Text(dialogContext.tr('Copy')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(dialogContext.tr('OK')),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _export(Json profile) async {
    final box = ref.read(boxControllerProvider);
    try {
      final content = await box.configurationRead(profile['id']);
      await box.documentSave('${profile['name']}.json', content);
    } catch (error) {
      box.report(error);
    }
  }

  Future<void> _share(Json profile) async {
    final box = ref.read(boxControllerProvider);
    try {
      final content = profile['remote'] == true
          ? remoteConfigurationLink(profile)
          : await box.configurationRead(profile['id']);
      await box.shareText(content);
    } catch (error) {
      box.report(error);
    }
  }

  List<PopupMenuItem> _menu(Json profile) => [
    PopupMenuItem(
      glyph: AppGlyphs.edit,
      label: context.tr('Edit'),
      onPressed: () => openForm(
        context,
        ConfigurationDetailsPage(
          profile: profile,
          openProfilesPicker: (pickerContext) =>
              openForm(pickerContext, const ConfigurationsPage(picker: true)),
        ),
      ),
    ),
    if (profile['remote'] == true)
      PopupMenuItem(
        glyph: AppGlyphs.sync,
        label: context.tr('Update'),
        onPressed: () => _update(profile),
      ),
    if (profile['remote'] == true) ...[
      PopupMenuItem(
        glyph: AppGlyphs.copy,
        label: context.tr('Copy link'),
        onPressed: () async {
          await Clipboard.setData(
            ClipboardData(text: profile['url'].toString()),
          );
          if (mounted) showAppBanner(context, context.tr('Copied'));
        },
      ),
      PopupMenuItem(
        glyph: AppGlyphs.qrCode,
        label: context.tr('QR code'),
        onPressed: () => openForm(
          context,
          BoxPage(
            title: 'QR code',
            children: [
              Center(child: QrCodeView(data: remoteConfigurationLink(profile))),
            ],
          ),
        ),
      ),
    ],
    PopupMenuItem(
      glyph: AppGlyphs.upload,
      label: context.tr('Share'),
      onPressed: () => _share(profile),
    ),
    PopupMenuItem(
      glyph: AppGlyphs.export,
      label: context.tr('Export'),
      onPressed: () => _export(profile),
    ),
    PopupMenuItem(
      danger: true,
      glyph: AppGlyphs.delete,
      label: context.tr('Delete'),
      onPressed: () async {
        final box = ref.read(boxControllerProvider);
        // The General page offers "Skip delete confirmation"; honour it here, or
        // the toggle promised something the delete path never did.
        if (box.settings['skipDeleteConfirmation'] != true &&
            !await confirm(
              context,
              'Delete this profile?',
              message: 'This cannot be undone.',
            )) {
          return;
        }
        await box.configurationDelete(profile['id']);
      },
    ),
  ];

  /// The two pages this screen hosts: the profile grid and the selected
  /// profile's nodes. The switch is the screen's own header; a picker and a
  /// remote session keep the single-page layout, because neither has a node
  /// page to switch to.
  int _page = 0;

  /// The page the user left this screen on, persisted so reopening the app does
  /// not reset the mode to the profile grid. The selection itself is the host's
  /// (`DataStore.selectedProxy`), so the node page comes back on the container
  /// that was current.
  static const _modeKey = 'profilesMode';
  final _nodes = GlobalKey<NodesViewState>();

  /// The node page is built on first open: a profile screen that never visits it
  /// must not ask the host for a node list (or hold its scroll state).
  bool _nodesBuilt = false;

  Future<int> _reloadNodes() async => await _nodes.currentState?.reload() ?? 0;

  /// The configuration the user was on before entering the single-node mode, so
  /// leaving it restores that subscription. Session-scoped: a cold start that
  /// reopened in node mode falls back to the profile the user last picked.
  int? _previousGroupId;

  /// The two modes as one PageView, Bettbox 1.20's config screen: a header tap
  /// slides 300 ms easeOut, a horizontal swipe follows the finger, and a
  /// reduced-motion setting jumps instead.
  late final PageController _pages;

  /// The header switch lights its secondary container for 700 ms after a
  /// switch: 0→1 over the first quarter, back out over the rest.
  late final AnimationController _flash = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 700),
  );
  static final _flashCurve = TweenSequence<double>([
    TweenSequenceItem(
      tween: Tween(
        begin: 0.0,
        end: 1.0,
      ).chain(CurveTween(curve: Curves.easeOut)),
      weight: 25,
    ),
    TweenSequenceItem(
      tween: Tween(
        begin: 1.0,
        end: 0.0,
      ).chain(CurveTween(curve: Curves.easeIn)),
      weight: 75,
    ),
  ]);

  /// The page whose mode side effects (selection and node load) have run.
  /// A tap applies after its animation; a swipe after the scroll settles.
  int _appliedPage = 0;

  @override
  void initState() {
    super.initState();
    // Reopen on the page the user left: the mode is part of the screen's state,
    // and resetting to the grid on every launch was the "closes and starts over"
    // behaviour. The host selection already persists, so the node page comes
    // back on the container it was showing. An explicit [ConfigurationsPage.nodes]
    // open overrides the remembered mode and records it, exactly as a switch does.
    final box = ref.read(boxControllerProvider);
    final remembered = (box.preferences[_modeKey] as num?)?.toInt() ?? 0;
    final page = widget.nodes ? 1 : remembered;
    if (page == 1) {
      _page = 1;
      _nodesBuilt = true;
      if (widget.nodes && remembered != 1) {
        unawaited(box.setPreference(_modeKey, 1));
      }
      // Only an explicit nodes open re-applies the selection, the way a mode
      // switch does. Restoring the remembered view must not: the host already
      // persists the selection, and the container's group id is never the id the
      // dashboard reports for a subscription, so the guard inside _enterNodeMode
      // always passed and every open of this page rebuilt the core — two tunnel
      // restarts for one look at the list, and an action landing in the swap
      // window was refused with "instance is not running". The node page loads
      // its own rows on first build, so skipping the call loses nothing.
      if (widget.nodes) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _enterNodeMode(box),
        );
      }
    }
    _pages = PageController(initialPage: _page);
    _appliedPage = _page;
    // A single node imported by a form outside this screen raises the note; the
    // import itself does not rebuild this screen (it is a host write, and the
    // catalog refresh that follows is debounced), so the switch has to be
    // driven by the note rather than by a build.
    ConfigurationForm.pendingSingleNodeImport.addListener(
      _onPendingSingleNodeImport,
    );
    // A note raised while this screen did not exist yet (the import form opened
    // before this screen was built) is still waiting: consume it now.
    if (ConfigurationForm.pendingSingleNodeImport.value) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _onPendingSingleNodeImport(),
      );
    }
  }

  /// The node page is reachable as soon as there is something to attach nodes
  /// to — a profile card, or the single-node container itself. A picker and a
  /// remote session have no node page at all.
  bool get _hasNodePage {
    if (widget.picker || ref.read(boxControllerProvider).remote) return false;
    return true;
  }

  void _onPendingSingleNodeImport() {
    if (!ConfigurationForm.pendingSingleNodeImport.value) return;
    // Nothing to switch to on a picker or a remote session; drop the note
    // rather than leave it raised for a screen that can never consume it.
    if (!_hasNodePage) {
      ConfigurationForm.pendingSingleNodeImport.value = false;
      return;
    }
    // The container reaches box.configurations with the host's debounced
    // catalog refresh, which may not have landed yet; switching before then
    // would leave the node page empty. Wait for the refresh by retrying on the
    // next frames until the container is listed.
    _switchWhenNodeContainerLands();
  }

  Future<void> _switchWhenNodeContainerLands() async {
    for (var attempt = 0; attempt < 40; attempt++) {
      if (!mounted) return;
      final box = ref.read(boxControllerProvider);
      if (box.configurations.any((profile) => profile['single'] == true)) {
        ConfigurationForm.pendingSingleNodeImport.value = false;
        if (_page != 1) await _showPage(1);
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    // The refresh never listed a container (the import did not land): keep the
    // note raised, so a later build of this screen can still consume it.
  }

  /// Makes the single-node container the current configuration and loads its
  /// rows. Shared by the mode switch and the persisted-mode restore.
  Future<void> _enterNodeMode(BoxController box) async {
    // The page's own first load usually landed during the slide; reuse its
    // group id instead of asking for the same list a second time.
    var groupId = _nodes.currentState?.groupId ?? 0;
    if (groupId <= 0) groupId = await _reloadNodes();
    if (!mounted || _page != 1 || groupId <= 0) return;
    if (box.selectedConfigurationId != groupId) {
      await box.configurationSelect(groupId);
    }
  }

  /// The bar's page button: profiles ⇄ nodes.
  ///
  /// It switches the configuration too, which is what makes the two pages two
  /// modes: entering the node page makes the single-node container the current
  /// configuration, and going back restores the subscription the user was on.
  /// The node list follows the same switch — its container is the current
  /// configuration while it is on screen. The mode is persisted, so the next
  /// launch opens on the same page.
  Future<void> _showPage(int page) async {
    if (_page == page || !mounted) return;
    final box = ref.read(boxControllerProvider);
    unawaited(box.setPreference(_modeKey, page));
    setState(() {
      _page = page;
      if (page == 1) _nodesBuilt = true;
    });
    _flashSwitch();
    if (!_pages.hasClients) {
      // A fresh catalog has no PageView yet (the empty-state grid is showing), so there is
      // nothing to animate: keep _page=1 and jump as soon as the pager mounts, or the page
      // keeps saying "Nodes" while the pager still sits on the profiles page.
      _schedulePagerJump(page);
    } else if (_pages.hasClients) {
      if (context.disableAnimations) {
        _pages.jumpToPage(page);
      } else {
        try {
          await _pages.animateToPage(
            page,
            duration: context.motionDuration(const Duration(milliseconds: 300)),
            curve: Curves.easeOut,
          );
        } catch (_) {
          // A newer switch (or a dispose) took the page over; that switch owns
          // the mode application now.
          return;
        }
      }
    }
    if (!mounted || _page != page) return;
    await _applyMode(box, page);
  }

  /// Jumps [page] once the PageView is attached (the catalog can arrive after the tap).
  void _schedulePagerJump(int page, [int attempt = 0]) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_pages.hasClients) {
        if ((_pages.page?.round() ?? page) != page) _pages.jumpToPage(page);
      } else if (attempt < 30) {
        _schedulePagerJump(page, attempt + 1);
      }
    });
  }

  /// A finger swipe lands here when the PageView commits to the neighbour. The
  /// selection change waits for the scroll to settle ([_onPageScrollEnd]); only
  /// the page index, the persisted mode and the switch's flash move now.
  void _onPageChanged(int page) {
    if (_page == page || !mounted) return;
    final box = ref.read(boxControllerProvider);
    unawaited(box.setPreference(_modeKey, page));
    setState(() {
      _page = page;
      if (page == 1) _nodesBuilt = true;
    });
    _flashSwitch();
  }

  bool _onPageScrollEnd(ScrollEndNotification notification) {
    // Only the PageView's own horizontal scroll: the profile grid's vertical
    // list bubbles its own ScrollEndNotification through this listener too.
    if (notification.depth == 0 &&
        notification.metrics.axis == Axis.horizontal &&
        mounted) {
      unawaited(_applyMode(ref.read(boxControllerProvider), _page));
    }
    return false;
  }

  /// The switch's side effect, once per page and after the transition: entering
  /// the node mode loads its rows and makes their container the current
  /// configuration; leaving restores the profile the user was on. Applying it
  /// mid-slide rebuilt the catalog while the grid was still moving.
  Future<void> _applyMode(BoxController box, int page) async {
    if (_appliedPage == page) return;
    _appliedPage = page;
    if (page == 1) {
      final previous = box.selectedConfigurationId;
      if (previous > 0) _previousGroupId = previous;
      await _enterNodeMode(box);
      return;
    }
    // A cold start in node mode has no session-scoped previous id: fall back to
    // the group the selection document names, so leaving the node page does not
    // strand the selection on the hidden container.
    final previous = _previousGroupId ?? await box.rememberedGroupId();
    _previousGroupId = null;
    if (previous > 0) {
      await box.configurationSelect(previous);
    }
  }

  void _flashSwitch() {
    // F-UI-03: the 700 ms highlight is decoration around the switch; reduced
    // motion shows the new state without replaying it.
    if (!mounted || context.disableAnimations) return;
    _flash.forward(from: 0);
  }

  /// Opens the reorder sheet over the node page's current rows. The sheet edits
  /// this container's member order — not the profile grid's display order — and
  /// a successful save reloads the list in its new sequence.
  Future<void> _reorderNodes() async {
    final state = _nodes.currentState;
    final nodes = state?.nodes ?? const <Json>[];
    final groupId = state?.groupId ?? 0;
    if (nodes.length < 2 || groupId <= 0) return;
    final saved = await openForm<bool>(
      context,
      NodeOrderPage(groupId: groupId, nodes: nodes),
    );
    if (saved == true && state != null && state.mounted) await state.reload();
  }

  /// Imports single nodes from the clipboard: one link opens the editor on it,
  /// a list (a subscription body included) is added row by row with the
  /// importer's own refusals reported instead of failing the whole paste.
  Future<void> _importNodes() async {
    final box = ref.read(boxControllerProvider);
    try {
      final text =
          (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim() ?? '';
      if (!mounted) return;
      if (text.isEmpty) throw StateError(context.tr('Empty clipboard'));
      final data = await box.nodeParse(text);
      if (!mounted) return;
      final parsed = [
        for (final node in (data['nodes'] as List? ?? const [])) json(node),
      ];
      if (parsed.isEmpty) {
        throw StateError(context.tr('No supported node found'));
      }
      if (parsed.length == 1) {
        // One node is a review, not a bulk write: open the typed form on it. The
        // host puts it in the single-node container, not in a profile, and that
        // container is hidden from this grid — so a saved node has to bring the
        // node page forward, the way _createNode does. Without this the import
        // ended on a page that does not show what was just imported.
        final saved = await openForm<bool>(
          context,
          ProtocolFormPage(id: 0, draft: {'id': 0, ...parsed.single}),
        );
        if (saved == true && mounted) _showPage(1);
        return;
      }
      final failures = <String>[];
      var added = 0;
      try {
        final result = json(
          await box.nodeCreateBatch([
            for (final node in parsed)
              <String, dynamic>{'name': node['name'], 'content': node['json']},
          ]),
        );
        added = (result['added'] as num?)?.toInt() ?? 0;
        for (final failure in (result['failures'] as List? ?? const [])) {
          failures.add('$failure');
        }
      } catch (error) {
        failures.add(BoxController.describe(error));
      }
      if (!mounted) return;
      final skipped = (data['skipped'] as num?)?.toInt() ?? 0;
      showAppBanner(
        context,
        failures.isNotEmpty
            ? failures.first
            : context.tr(
                skipped > 0 ? 'Nodes imported, some skipped' : 'Nodes imported',
              ),
        level: failures.isNotEmpty ? BannerLevel.warning : BannerLevel.info,
      );
      // A batch lands in the single-node container too, which this grid does not
      // show; the node page is where the imported nodes are. Only when the host
      // actually added rows — a paste whose every node was refused (or that
      // threw) leaves nothing to look at.
      if (added > 0 && mounted) _showPage(1);
    } catch (error) {
      box.report(error);
    } finally {
      await _reloadNodes();
    }
  }

  /// A typed node of [type] in the selected profile, opened in the form.
  Future<void> _createNode(String type) async {
    final box = ref.read(boxControllerProvider);
    try {
      final info = json(await box.createNode(type));
      final saved = mounted
          ? await openForm<bool>(context, ProtocolFormPage(id: 0, draft: info))
          : null;
      // The row lands in the hidden single-node container; bring the node page
      // forward so a successful create is visible instead of a silent no-op.
      if (saved == true && mounted) _showPage(1);
    } catch (error) {
      box.report(error);
    } finally {
      await _reloadNodes();
    }
  }

  Widget _addProfileFab(PopupOpen open) {
    final label = context.tr('Add profile');
    final scheme = context.colorScheme;
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        label: label,
        child: ElasticPress(
          child: PressRegion(
            onTap: open,
            shape: AppShape.full,
            fill: scheme.primary,
            overlay: PressRegion.pressOverlay,
            child: SizedBox.square(
              dimension: 48,
              child: Center(
                child: GlyphIcon(AppGlyphs.addCircle, color: scheme.onPrimary),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _addNodeFab(PopupOpen open) {
    final label = context.tr('Add node');
    final scheme = context.colorScheme;
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        label: label,
        child: ElasticPress(
          child: PressRegion(
            onTap: open,
            shape: AppShape.full,
            fill: scheme.primary,
            overlay: PressRegion.pressOverlay,
            child: SizedBox.square(
              dimension: 48,
              child: Center(
                child: GlyphIcon(AppGlyphs.addCircle, color: scheme.onPrimary),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    ConfigurationForm.pendingSingleNodeImport.removeListener(
      _onPendingSingleNodeImport,
    );
    _pages.dispose();
    _flash.dispose();
    super.dispose();
  }

  /// The header switch. Its container lights for a moment after a switch, so a
  /// tap that only slides one page still reads as accepted (Bettbox's flash).
  Widget _switchButton(bool showNodes) {
    final colors = context.colorScheme;
    return AnimatedBuilder(
      animation: _flash,
      builder: (context, child) => IconButton(
        key: const ValueKey('profiles-mode-switch'),
        tooltip: context.tr(showNodes ? 'Profiles' : 'Nodes'),
        style: ButtonStyle(
          backgroundColor: WidgetStatePropertyAll(
            colors.secondaryContainer.withValues(
              alpha: _flashCurve.evaluate(_flash),
            ),
          ),
        ),
        onPressed: () => _showPage(showNodes ? 0 : 1),
        icon: child!,
      ),
      child: GlyphIcon(showNodes ? AppGlyphs.profiles : AppGlyphs.devices),
    );
  }

  /// The two modes as one pager. Each page keeps its state — a returned grid is
  /// where the user left it — and a swipe follows the finger instead of the old
  /// velocity-threshold jump.
  Widget _pagesView(Widget grid, bool showNodes) =>
      NotificationListener<ScrollEndNotification>(
        onNotification: _onPageScrollEnd,
        child: PageView(
          controller: _pages,
          onPageChanged: _onPageChanged,
          children: [
            KeepScope(child: grid),
            KeepScope(
              child: _nodesBuilt
                  ? NodesView(key: _nodes, fabClearance: showNodes)
                  : const SizedBox.shrink(),
            ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final box = ref.watchBoxState();
    // The selected configuration comes from the single selection source
    // (`selectionProvider`), not re-derived from the controller here. The
    // per-card `selected:` check below is the card's own id comparison and is
    // left untouched.
    final selection = ref.watch(selectionProvider);
    // The two modes: this grid is the profile list (subscriptions and local
    // configs); manually imported single nodes live in their own container and
    // have the node page. `single` marks that container so it never shows here.
    final profiles = [
      for (final profile in box.configurations)
        if (profile['single'] != true) profile,
    ];
    // A picker and a remote session have no node page; otherwise the node page is reachable as soon as
    // there is something to attach nodes to — a profile card, or the single-node container itself (an
    // install whose only content is imported nodes has no card, and the node page must still open).
    final hasNodeContainer = box.configurations.any(
      (profile) => profile['single'] == true,
    );
    final twoPages =
        !widget.picker &&
        !box.remote &&
        (profiles.isNotEmpty || hasNodeContainer);
    final showNodes = twoPages && _page == 1;
    final mobile = context.isMobileView;
    final canRefresh = !widget.picker && profiles.isNotEmpty;
    final refreshing = canRefresh && _updatingAll;
    final canUpdateAll =
        !_updatingAll &&
        !_anyUpdating(box) &&
        profiles.any((p) => p['remote'] == true);
    final grid = NullStatusSwitcher(
      isEmpty: profiles.isEmpty,
      nullStatus: NullStatus(
        label: context.tr('No profiles yet'),
        illustration: NullStatusIllustration.profile,
        description: context.tr(
          'Import a sing-box JSON configuration to get started.',
        ),
        action: AddConfigurationMenu(
          builder: (open) => TonalButton(
            size: TonalButtonSize.bar,
            glyph: AppGlyphs.addCircle,
            label: context.tr('Add profile'),
            onPressed: open,
          ),
          onNodeImported: () => _showPage(1),
        ),
      ),
      child: _ConfigurationsGrid(
        profiles: profiles,
        selectedId: selection.configurationId,
        picker: widget.picker,
        fabClearance: !showNodes && !box.remote && !widget.picker,
        onRefresh: mobile && canRefresh ? _updateAll : null,
        refreshing: refreshing,
        itemBuilder: (context, profile) => ConfigurationCard(
          key: ValueKey(profile['id']),
          profile: profile,
          selected: profile['id'] == box.selectedConfigurationId,
          updating: _isUpdating(box, profile['id']),
          menuItems: _menu(profile),
          onPressed: box.remote
              ? null
              : () async {
                  // FlClash never disables its profile cards on a transition —
                  // a swallowed tap used to leave the whole grid dead for seconds.
                  // New requests win; the selection epoch discards stale rebuilds
                  // (KernelService.onSelectionChanged).
                  if (box.remote) return;
                  final id = profile['id'];
                  if (await box.configurationSelect(id)) {
                    // The choice is remembered by the selection document
                    // configurationSelect writes; there is no preference copy.
                    if (widget.picker && context.mounted) {
                      context.safeNestedPop();
                    }
                  }
                },
        ),
      ),
    );
    final actions = <Widget>[
      // Bettbox keeps the sibling pages on one control: this bar button flips
      // between the configuration grid and its node page. The node page carries
      // the same switch, plus its own sort for the list it shows.
      if (twoPages) _switchButton(showNodes),
      if (showNodes)
        IconButton(
          key: const ValueKey('nodes-reorder'),
          tooltip: context.tr('Reorder'),
          icon: const GlyphIcon(AppGlyphs.sort),
          onPressed: _reorderNodes,
        ),
    ];
    final iconActions = <IconButtonData>[
      // FlClash's desktop profiles bar carries the sync button the phone gets
      // by pulling the grid down.
      if (!mobile && !showNodes && !box.remote && canRefresh)
        IconButtonData(
          glyph: AppGlyphs.sync,
          tooltip: context.tr('Update'),
          onPressed: canUpdateAll ? _updateAll : null,
        ),
      if (box.capabilities.of('tv') && twoPages && profiles.length > 1) ...[
        // The television has no notification shade, so the profiles toolbar carries the
        // previous / next server pair (TvControls.addServerSwitch gated on isTv there).
        IconButtonData(
          glyph: AppGlyphs.chevronBack,
          tooltip: context.tr('Previous server'),
          onPressed: () => box.configurationSwitchRelative(-1),
        ),
        IconButtonData(
          glyph: AppGlyphs.chevronForward,
          tooltip: context.tr('Next server'),
          onPressed: () => box.configurationSwitchRelative(1),
        ),
      ],
    ];
    return Scaffold(
      title: context.tr(showNodes ? 'Nodes' : 'Profiles'),
      actions: actions.isEmpty ? null : actions,
      iconActions: iconActions,
      isLoading: !mobile && refreshing,
      // Update all and Reorder live in the overflow menu: the bar keeps the
      // mode switch, add, and (on TV) the sibling-server pair.
      menuItems: showNodes
          ? const []
          : [
              PopupMenuItem(
                glyph: AppGlyphs.sync,
                label: context.tr('Update all'),
                onPressed: canUpdateAll ? _updateAll : null,
              ),
              PopupMenuItem(
                glyph: AppGlyphs.sort,
                label: context.tr('Reorder'),
                onPressed: profiles.length < 2
                    ? null
                    : () => openForm(context, const ConfigurationOrderPage()),
              ),
            ],
      body: Stack(
        children: [
          Positioned.fill(
            child: box.remote
                ? NullStatus(
                    label: context.tr(
                      'Disconnect remote session to edit local profiles',
                    ),
                    illustration: NullStatusIllustration.profile,
                  )
                : twoPages
                ? _pagesView(grid, showNodes)
                : grid,
          ),
          // The add action sits bottom-right over the grid (the proxies page's
          // latency FAB is the same 48 dp primary circle), leaving the bar to the
          // Profiles/Nodes switch.
          if (!showNodes &&
              !box.remote &&
              !widget.picker &&
              profiles.isNotEmpty)
            Positioned(
              right: 16,
              bottom: 16 + context.bottomInset,
              child: AddConfigurationMenu(
                builder: (open) => _addProfileFab(open),
                onNodeImported: () => _showPage(1),
              ),
            ),
          if (showNodes && !box.remote && !widget.picker)
            Positioned(
              right: 16,
              bottom: 16 + context.bottomInset,
              child: AddNodeMenu(
                builder: (open) => _addNodeFab(open),
                onImport: _importNodes,
                onCreate: _createNode,
              ),
            ),
        ],
      ),
    );
  }
}

class _ConfigurationsGrid extends StatefulWidget {
  const _ConfigurationsGrid({
    required this.profiles,
    required this.selectedId,
    required this.picker,
    required this.itemBuilder,
    this.fabClearance = false,
    this.onRefresh,
    this.refreshing = false,
  });
  final List<Json> profiles;
  final int selectedId;
  final bool picker;
  final bool fabClearance;
  final Future<void> Function()? onRefresh;
  final bool refreshing;
  final Widget Function(BuildContext context, Json profile) itemBuilder;
  @override
  State<_ConfigurationsGrid> createState() => _ConfigurationsGridState();
}

class _ConfigurationsGridState extends State<_ConfigurationsGrid> {
  late final _scroll = sheetScrollController(context);
  bool _revealed = false;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final active = PageActivityScope.isActiveOf(context);
    final spacing = (context.isMobileView ? 8.0 : 12.0).mAp(context);
    final padding = EdgeInsets.fromLTRB(
      16,
      context.contentTopPadding,
      16,
      16 + context.bottomInset + (widget.fabClearance ? 64 : 0),
    );
    final height = configurationCardHeight(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns =
            ((constraints.maxWidth - 32 + spacing) /
                    (300.ap(context) + spacing))
                .floor()
                .clamp(1, 3);
        if (!_revealed &&
            !widget.picker &&
            active &&
            widget.profiles.isNotEmpty) {
          _revealed = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || !_scroll.hasClients) return;
            final index = widget.profiles.indexWhere(
              (p) => p['id'] == widget.selectedId,
            );
            if (index < 0) return;
            final position = _scroll.position;
            final top = (index ~/ columns) * (height + spacing);
            final bottom =
                top + padding.vertical + height - position.viewportDimension;
            if (position.pixels >= bottom && position.pixels <= top) return;
            _scroll.jumpTo(
              ((top + bottom) / 2).clamp(
                position.minScrollExtent,
                position.maxScrollExtent,
              ),
            );
          });
        }
        return RefreshScrollView(
          key: PageStorageKey(widget.picker ? 'profile-picker' : 'profiles'),
          controller: _scroll,
          padding: padding,
          semanticChildCount: widget.profiles.length,
          bounces: !widget.picker,
          onArmed: HapticFeedback.selectionClick,
          onRefresh: widget.onRefresh,
          refreshing: widget.refreshing,
          label: context.tr('Update'),
          refreshingLabel: context.tr('Updating'),
          sliver: SliverGrid.builder(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              mainAxisSpacing: spacing,
              crossAxisSpacing: spacing,
              mainAxisExtent: height,
            ),
            itemCount: widget.profiles.length,
            itemBuilder: (context, index) =>
                widget.itemBuilder(context, widget.profiles[index]),
          ),
        );
      },
    );
  }
}
