package probe

import (
	"time"
)

// The DNS-tunnel outbound types (dnstt, masterdns) were a Throne-fork addition;
// the MiChongs xiaoba kernel has no such outbounds, so no chain in it needs a
// longer startup allowance and the allowance is always zero.
func startupAllowance(i Box, tag string) time.Duration {
	return 0
}

// routeProbeTimeout keeps the upstream probe call shape. The Xray finalmask
// floors live in upstream's copy of this file, but this fork removes the Xray
// sidecar, so only the sing-box DNS-tunnel allowance remains.
func routeProbeTimeout(i Box, tag string, timeout time.Duration) (regular, startup time.Duration) {
	return timeout, startupAllowance(i, tag)
}
