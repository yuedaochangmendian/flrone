import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../widgets.dart';
import 'managed_policy_sections.dart';

/// The managed policy on its own page.
///
/// The managed-configuration screen shows the same sections inline; this page
/// stays for callers that open the policy directly. Both render
/// [ManagedPolicySections], so there is one editor, not two.
class ManagedPolicyPage extends ConsumerStatefulWidget {
  const ManagedPolicyPage({super.key});

  @override
  ConsumerState<ManagedPolicyPage> createState() => _ManagedPolicyPageState();
}

class _ManagedPolicyPageState extends ConsumerState<ManagedPolicyPage> {
  ManagedPolicyState? _policy;

  @override
  Widget build(BuildContext context) {
    final policy = _policy;
    final saving = policy?.saving ?? false;
    return BoxPage(
      title: 'Managed policy',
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
