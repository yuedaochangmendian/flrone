package mobile

import "testing"

// settingSpecs mirrors SettingsSchema.kt and has no runtime role in Go: the host
// resolves a bridge key to its rows before anything crosses, and the builder reads
// the resolved rows. Without a reader the table could rot unnoticed, so this test
// is its consumer. It pins the invariants that make it a faithful mirror; the
// Python contract pins the other half, against SettingsRegistry.kt.
func TestSettingsSchemaMirrorIsWellFormed(t *testing.T) {
	if len(settingSpecs) == 0 {
		t.Fatal("the mirrored schema is empty")
	}
	seen := make(map[string]bool, len(settingSpecs))
	for _, spec := range settingSpecs {
		if spec.bridgeKey == "" {
			t.Fatal("a spec has no bridge key")
		}
		if seen[spec.bridgeKey] {
			t.Fatalf("duplicate bridge key %q", spec.bridgeKey)
		}
		seen[spec.bridgeKey] = true
		if spec.apply < 0 || spec.apply > 3 {
			t.Fatalf("%s: apply %d is outside 0..3", spec.bridgeKey, spec.apply)
		}
		if len(spec.rowKeys) == 0 {
			t.Fatalf("%s: no row key", spec.bridgeKey)
		}
		for _, row := range spec.rowKeys {
			if row == "" {
				t.Fatalf("%s: an empty row key", spec.bridgeKey)
			}
		}
		// A direct row mirrors one column, so its width must be that column's.
		// Split and computed codecs legitimately differ (clashApiPort crosses as an
		// Int over the signed core_box_clash_api pair), so they are out of scope.
		if spec.codec != codecDirect {
			continue
		}
		if len(spec.rowKeys) != 1 {
			t.Fatalf("%s: a direct codec must map one row, got %d", spec.bridgeKey, len(spec.rowKeys))
		}
		definition, ok := configSettingDefinitionsByKey[spec.rowKeys[0]]
		if !ok {
			// Host-only rows (a UI preference the config never reads) have no Go
			// definition; the registry contract covers those.
			continue
		}
		if want := settingKindForConfigKind(definition.kind); want != spec.kind {
			t.Fatalf("%s: row %s is stored as kind %d but the mirror says %d",
				spec.bridgeKey, spec.rowKeys[0], want, spec.kind)
		}
	}
}

// settingKindForConfigKind maps a stored column's kind to the mirror's kind.
func settingKindForConfigKind(kind configSettingKind) settingKind {
	switch kind {
	case configSettingBool:
		return kindBool
	case configSettingInt:
		return kindInt
	case configSettingLong:
		return kindLong
	case configSettingStringList:
		return kindList
	default:
		return kindText
	}
}
