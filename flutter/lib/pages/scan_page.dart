import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';
import '../widgets.dart';
import 'configuration_form.dart';

class ScanPage extends ConsumerStatefulWidget {
  const ScanPage({super.key});
  @override
  ConsumerState<ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends ConsumerState<ScanPage> {
  BoxController? _box;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _startScan());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _box ??= ref.read(boxControllerProvider);
  }

  /// The camera now lives in the host's ZXing activity, not in a Flutter plugin:
  /// one channel call opens it and the decoded payload (multi-frame symbols are
  /// assembled on the host) comes back when it closes. A refused permission or a
  /// dismissed activity leaves a retry on screen instead of a black preview.
  Future<void> _startScan() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final granted = await _box!.ensureCameraPermission();
      if (!mounted) return;
      if (!granted) {
        setState(
          () => _error = 'The camera permission is denied. Grant it in the system settings, then try again.',
        );
        return;
      }
      final text = await _box!.scanQrCode();
      if (!mounted) return;
      if (text == null || text.isEmpty) {
        setState(
          () => _error =
              'Scanning was cancelled. Tap retry to open the camera again.',
        );
        return;
      }
      final profile = await decodeImport(_box!, text);
      if (mounted) context.safeNestedPop(profile);
    } catch (error) {
      if (mounted) setState(() => _error = BoxController.describe(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    title: context.tr('Scan QR code'),
    body: AppBarClearance(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 16,
            children: [
              if (_error != null)
                ErrorState(context.tr(_error!), retry: _startScan)
              else ...[
                if (_busy) const ActivityIndicator(),
                Text(
                  context.tr(
                    'The camera opens in the scanning screen. Point it at a configuration QR code.',
                  ),
                  textAlign: TextAlign.center,
                  style: AppTextStyle.subheadline.of(context),
                ),
                if (_busy)
                  Text(
                    context.tr('Waiting for a QR code…'),
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: context.colorScheme.onSurfaceVariant),
                  ),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}
