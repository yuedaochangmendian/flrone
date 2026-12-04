import 'dart:async';

import 'package:flrone/services/connectivity_store.dart';

/// Global test setup.
///
/// The dashboard's connectivity card and the connectivity page warm their
/// services on visibility. In the real app that is a network probe; in the test
/// suite it would fire against the mocked HTTP client from every test that
/// mounts the app, polluting results across tests and surfacing layout churn.
/// Disable auto-probing once per test isolate; tests that exercise `ensureFresh`
/// construct their own [ConnectivityStore] with `autoProbe: true`.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  ConnectivityStore.instance.autoProbe = false;
  await testMain();
}
