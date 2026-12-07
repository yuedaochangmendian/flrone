package mobile

import "testing"

// A C-style IPv4 number above 0xFFFFFFFF must be rejected (Kotlin Hosts.parseCNumber).
func TestProfileHostRejectsIPv4Overflow(t *testing.T) {
	for _, host := range []string{"4294967296", "0x100000000", "040000000000", "99999999999999999999999999"} {
		if got, ok := profileHostNormalize(host); ok {
			t.Fatalf("%s: expected rejection, got %q", host, got)
		}
	}
}
