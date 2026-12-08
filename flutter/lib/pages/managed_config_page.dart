import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../widgets.dart';
import 'managed_policy_sections.dart';

/// The managed-configuration screen (Bettbox-style).
///
/// The policy items are the whole page: the switches are shown directly, with no
/// profile or node rows in between. Go owns `managed_config.json`; the sections
/// read and write it under its revision.
class ManagedConfigPage extends ConsumerStatefulWidget {
  const ManagedConfigPage({super.key});

  @override
  ConsumerState<ManagedConfigPage> createState() => _ManagedConfigPageState();
}

class _ManagedConfigPageState extends ConsumerState<ManagedConfigPage> {
  ManagedPolicyState? _policy;

  @override
  Widget build(BuildContext context) {
    final policy = _policy;
    final saving = policy?.saving ?? false;
    return BoxPage(
      title: 'Managed configuration',
      loading: policy?.loading ?? true,
      actions: [
        IconButtonData(
          glyph: AppGlyphs.refresh,
          tooltip: context.tr('Reload'),
          onPressed: saving || policy == null
              ? null
              : () => policy.reload(confirmDiscard: true),
        ),
      ],
      confirmationAction: (policy?.dirty ?? false)
          ? IconButtonData(
              glyph: AppGlyphs.check,
              tooltip: context.tr('Save'),
              isLoading: saving,
              onPressed: saving ? null : policy!.save,
            )
          : null,
      children: [
        // The policy itself, inline: the switches are the configuration items.
        ManagedPolicySections(
          onStateChanged: (state) {
            if (!mounted) return;
            setState(() => _policy = state);
          },
        ),
      ],
    );
  }
}
