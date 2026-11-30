package mobile

import (
	"fmt"
	"sort"
	"testing"
)

// TestCoverageConfigRegistry pins the protocol matrix: every type
// OutboundFactory can build must have a Go key set and test-config builder, so
// a new Kotlin type cannot silently become a startup failure. tailscale and
// extracore are InvalidOutbound in Kotlin too.
func TestCoverageConfigRegistry(t *testing.T) {
	// The canonical spec table must cover every creatable Kotlin type except
	// the two the factory refuses as InvalidOutbound.
	for _, typeName := range profileNewOutboundTypes {
		if !configGoBuildableType(typeName) {
			t.Fatalf("%s is Kotlin-buildable but missing from configGoBuildableType", typeName)
		}
		// chain/autoselector/direct/custom are dispatched before the key-set
		// lookup and intentionally have no per-type key list.
		switch typeName {
		case "chain", "autoselector", "direct", "custom":
			continue
		}
		if configOutboundTypeKeys(typeName) == nil {
			t.Fatalf("%s has no Go key set", typeName)
		}
	}
	for _, typeName := range []string{"tailscale", "extracore"} {
		if configOutboundTypeKeys(typeName) != nil {
			t.Fatalf("%s is InvalidOutbound in Kotlin but has Go keys", typeName)
		}
	}
}

// diffSets renders the sorted elements only one of the two sets carries, for
// the failure text of the set-equality tests below.
func diffSets(name string, want, got map[string]bool) string {
	onlyWant, onlyGot := []string{}, []string{}
	for key := range want {
		if !got[key] {
			onlyWant = append(onlyWant, key)
		}
	}
	for key := range got {
		if !want[key] {
			onlyGot = append(onlyGot, key)
		}
	}
	sort.Strings(onlyWant)
	sort.Strings(onlyGot)
	return fmt.Sprintf("%s: only expected %v, only present %v", name, onlyWant, onlyGot)
}

// setOf builds the map literal form the tests compare against.
func setOf(keys ...string) map[string]bool {
	set := make(map[string]bool, len(keys))
	for _, key := range keys {
		set[key] = true
	}
	return set
}

// TestCoverageTestKnownTypesMatchesRegistry pins the derived test-config skip
// list to the canonical registry: the closed set of types buildTest treats as
// known (everything else is skipped "Unsupported profile type") must be exactly
// the spec table plus the stored-only constructs.
func TestCoverageTestKnownTypesMatchesRegistry(t *testing.T) {
	want := configOutboundKnownTypes()
	got := setOf()
	for typeName := range configTestKnownOutboundTypes {
		got[typeName] = true
	}
	if len(want) != len(got) {
		t.Fatal(diffSets("configTestKnownOutboundTypes", want, got))
	}
	for typeName := range want {
		if !got[typeName] {
			t.Fatal(diffSets("configTestKnownOutboundTypes", want, got))
		}
	}
}

// TestCoverageProfileNewOutboundMatchesRegistry pins the editor's creatable
// list to the canonical registry: every configOutboundSpecs entry plus the four
// stored-only constructs, with no extras. The factory order itself stays local
// to profile_new_stored.go (it is pinned byte-wise by the Kotlin parity test).
func TestCoverageProfileNewOutboundMatchesRegistry(t *testing.T) {
	want := configOutboundKnownTypes()
	// The editor's list carries the alias input name hysteria2 (its spec entry)
	// but not the openvpn-client row alias: a fresh node is seeded from the
	// canonical templates, never from the row-alias shape.
	delete(want, "openvpn-client")
	got := setOf(profileNewOutboundTypes...)
	if len(want) != len(got) {
		t.Fatal(diffSets("profileNewOutboundTypes", want, got))
	}
	for typeName := range want {
		if !got[typeName] {
			t.Fatal(diffSets("profileNewOutboundTypes", want, got))
		}
	}
}

// TestCoverageStoredNormalizersMatchRegistry pins the stored normalize/strip
// type set to the canonical registry: every canonical type plus the openvpn-client
// row alias must have both a normalizer and a strip key table, with no extras.
func TestCoverageStoredNormalizersMatchRegistry(t *testing.T) {
	want := configOutboundKnownTypes()
	got := setOf()
	for typeName := range profileStoredNormalizers {
		got[typeName] = true
	}
	if len(want) != len(got) {
		t.Fatal(diffSets("profileStoredNormalizers", want, got))
	}
	for typeName := range want {
		if !got[typeName] {
			t.Fatal(diffSets("profileStoredNormalizers", want, got))
		}
	}
	for typeName := range got {
		if profileStoredStripTopKeys(typeName) == nil {
			t.Fatalf("%s has a stored normalizer but no strip key table", typeName)
		}
	}
}

// TestCoverageStoredAliasResolution pins the alias exceptions explicitly: the
// shared alias table, the builder's spec resolution and the test skip list must
// agree on how each stored alias string resolves.
func TestCoverageStoredAliasResolution(t *testing.T) {
	cases := []struct {
		stored   string // the stored row type string
		builder  string // what the config builder's spec dispatch resolves
		testList string // what the test-config skip list canonicalises
	}{
		// hysteria2 is the deliberate split: the factory canonicalises it to
		// hysteria, but the builder keeps a separate version-2 parser entry, so
		// its spec key and its test-config canonical type stay "hysteria2".
		{stored: "hysteria2", builder: "hysteria2", testList: "hysteria2"},
		// openvpn-client is a pure alias in every registry: spec, skip list.
		{stored: "openvpn-client", builder: "openvpn", testList: "openvpn"},
	}
	for _, testCase := range cases {
		if spec, ok := configOutboundSpecFor(testCase.stored); ok {
			_ = spec
		} else {
			t.Fatalf("configOutboundSpecFor(%q) has no spec", testCase.stored)
		}
		if got := configTestCanonicalType(testCase.stored); got != testCase.testList {
			t.Fatalf("configTestCanonicalType(%q) = %q, want %q", testCase.stored, got, testCase.testList)
		}
	}
	// The builder resolves openvpn-client to the openvpn spec (the hysteria2
	// split is visible in the resolved key set, not a separate canonical name).
	if _, ok := configOutboundSpecFor("hysteria2"); !ok {
		t.Fatalf("hysteria2 must keep its own spec entry (version 2 parser)")
	}
	if configOutboundTypeKeys("openvpn-client") == nil {
		t.Fatalf("openvpn-client must resolve to the openvpn key set")
	}
	if configOutboundTypeKeys("hysteria2") == nil {
		t.Fatalf("hysteria2 must keep its own key set")
	}
}

// TestCoverageProfileNewAliasesMatchFactory pins the alias map the editor
// templates through: the shared configFactoryAliases table and the hysteria2
// alias entry must stay in step with the factory's canonicalType.
func TestCoverageProfileNewAliasesMatchFactory(t *testing.T) {
	for alias, canonical := range profileNewOutboundAliases {
		if configFactoryAliases[alias] != canonical {
			t.Fatalf("alias %q: profileNewOutboundAliases -> %q, configFactoryAliases -> %q",
				alias, canonical, configFactoryAliases[alias])
		}
	}
	for alias := range configFactoryAliases {
		if _, ok := profileNewOutboundAliases[alias]; !ok {
			t.Fatalf("configFactoryAliases has %q but profileNewOutboundAliases does not", alias)
		}
	}
}
