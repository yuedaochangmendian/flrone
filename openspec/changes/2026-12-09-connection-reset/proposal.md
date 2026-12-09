# Connection reset on wake, on network change, and from the notification

## Why

The user reported that connections are not reset on wake or on a network change.
Three defects explained it, all confirmed in the source rather than inferred:

1. The notification's "Reset connections" action only collapsed the status bar and
   toasted "Reset upstream connections done". `BaseService` said so in a comment:
   "the running core belongs to Dart now; there is no host box whose connections
   can be reset". The button reported a success it never performed.
2. `wakeResetConnections` (default **on**) was read by nothing. The wake path
   existed only as a side effect of resuming from doze, and doze needs the screen
   off AND the device idle (`DozePolicy.shouldDoze`). A plain screen-off/on cycle
   never entered doze, and the resume in `handleSetDoze` is edge-triggered on that
   state (`resume := dozeMode.Swap(enabled) && !enabled`), so it never fired.
3. `networkChangeResetConnections` (default **on**) was read by nothing either. The
   kernel's own interface monitor resets on an interface change, but that is the
   kernel's mechanism, not this setting.

## What Changes

- `KernelActions.resetConnections()` dispatches the existing `connectionsCloseAll`
  action (close every tracked connection, then `Instance.ResetNetwork()`). It is
  fire-and-forget like the other host hints, and drops the request when no process
  core exists — a reset only means something for the instance running now.
- The notification action now performs that reset and says so honestly: the toast
  names the action rather than claiming it finished.
- A wake (screen on / user present) resets when `wakeResetConnections` is on, on
  every wake, not only when doze had been entered.
- A default-network transition resets when `networkChangeResetConnections` is on.
  Only a real transition counts: not the listener's first answer, and not a
  capabilities refresh of the same network.
- Both decisions live in `ConnectionResetPolicy`, a pure object with a JVM test,
  following the existing `DozePolicy` seam.

## Decision worth recording

The settings gate the **app-forced** reset. The kernel's own reset on an interface
change stays in place when `networkChangeResetConnections` is off: it is a
correctness mechanism inside the core, not a user preference, and suppressing it
would let a switch break the tunnel's own recovery.

## Verification

- `:app:compileOssReleaseKotlin` clean.
- `ConnectionResetPolicyTest` and `DozePolicyTest` pass: the wake flag, the first
  answer, the same-network refresh, a real transition, and the off case.
