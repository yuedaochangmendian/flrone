/// Whether a saved configuration document needs the running service to be
/// restarted before the change takes effect.
///
/// The core reads its configuration once when it starts. Writing a profile
/// document — from the JSON editor page or the details page — does not reload
/// it, so only a running service shows the "restart to apply" notice. A stopped
/// service reads the new document on its next start, so it needs no hint.
///
/// This is a pure decision on the connection state, kept out of the pages so it
/// can be tested without a widget tree.
bool configChangeNeedsRestart(bool running) => running;
