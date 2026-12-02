package mobile

import (
	"encoding/json"
	"testing"
)

// In-tree replacement for the review overlay probes: a valid autoselector row
// must produce a plan, and both selector directions must use the kernel's
// canonical member chain ingress `pool-<i>-0`.
const selectorActionTestProfiles = `{
  "version": 1,
  "profiles": [
    {"id": 1, "type": "autoselector", "name": "Sel A", "gid": 0, "user_order": 0,
     "outbound_json": "{\"type\":\"autoselector\",\"gids\":[1],\"pinned_id\":2}"},
    {"id": 10, "type": "autoselector", "name": "Sel B", "gid": 0, "user_order": 1,
     "outbound_json": "{\"type\":\"autoselector\",\"gids\":[2],\"pinned_id\":3}"},
    {"id": 2, "type": "shadowsocks", "name": "A1", "gid": 1, "user_order": 0,
     "outbound_json": "{\"type\":\"shadowsocks\",\"server\":\"198.51.100.31\",\"server_port\":8388,\"method\":\"aes-256-gcm\",\"password\":\"a1\"}"},
    {"id": 3, "type": "shadowsocks", "name": "B1", "gid": 2, "user_order": 1,
     "outbound_json": "{\"type\":\"shadowsocks\",\"server\":\"198.51.100.32\",\"server_port\":8389,\"method\":\"aes-256-gcm\",\"password\":\"b1\"}"}
  ],
  "groups": [
    {"id": 1, "name": "G1", "display_order": 0},
    {"id": 2, "name": "G2", "display_order": 1}
  ]
}`

const selectorActionInvalidProfiles = `{
  "version": 1,
  "profiles": [
    {"id": 1, "type": "autoselector", "name": "Bad", "gid": 0, "user_order": 0,
     "outbound_json": "{not json"}
  ],
  "groups": []
}`

func TestSelectorPlanForValidRow(t *testing.T) {
	base := withConfigInputBase(t)
	writeDocumentFixture(t, base, profilesDocumentName, selectorActionTestProfiles)

	document, err := readProfilesDocument()
	if err != nil {
		t.Fatalf("readProfilesDocument: %v", err)
	}
	if len(document.Profiles) == 0 {
		t.Fatal("selector fixture has no profiles")
	}
	profile, ok := simpleConfigProfileFromRow(document.Profiles[0])
	if !ok {
		t.Fatal("autoselector row did not parse")
	}
	if _, invalid := configParseSelectorProfile(profile); invalid {
		t.Fatal("a valid autoselector row must report invalid=false")
	}

	plan := selectorPlanFor(profile.Name)
	if plan == nil {
		t.Fatal("a valid autoselector row must produce a non-nil plan")
	}
	if got := selectorMemberID(plan, "pool-0-0"); got != 2 {
		t.Fatalf("selectorMemberID(pool-0-0) = %d, want 2", got)
	}
}

func TestSelectorPlanForInvalidRow(t *testing.T) {
	base := withConfigInputBase(t)
	writeDocumentFixture(t, base, profilesDocumentName, selectorActionInvalidProfiles)

	document, err := readProfilesDocument()
	if err != nil {
		t.Fatalf("readProfilesDocument: %v", err)
	}
	profile, ok := simpleConfigProfileFromRow(document.Profiles[0])
	if !ok {
		t.Fatal("autoselector row did not parse")
	}
	if _, invalid := configParseSelectorProfile(profile); !invalid {
		t.Fatal("a malformed autoselector row must report invalid=true")
	}
	if plan := selectorPlanFor(profile.Name); plan != nil {
		t.Fatalf("an invalid autoselector row must produce no plan, got %#v", plan)
	}
}

func TestSelectorMemberTagMapping(t *testing.T) {
	plan := &configSelectorPlan{build: []int64{11, 22, 33}}
	cases := map[string]int64{
		"pool-0-0":   11,
		"pool-1-0":   22,
		"pool-2-0":   33,
		"pool-3-0":   -1,
		"pool-0":     -1,
		"pool-1":     -1,
		"pool-x-0":   -1,
		"pool-1-x":   -1,
		"pool-1-x-y": -1,
		"other":      -1,
		"":           -1,
	}
	for tag, want := range cases {
		if got := selectorMemberID(plan, tag); got != want {
			t.Fatalf("selectorMemberID(%q) = %d, want %d", tag, got, want)
		}
	}
	if got, want := configSelectorMemberTag(1), "pool-1-0"; got != want {
		t.Fatalf("configSelectorMemberTag(1) = %q, want %q", got, want)
	}
	if got := selectorPoolTagForMember(plan, 22); got != "pool-1-0" {
		t.Fatalf("selectorPoolTagForMember = %q, want pool-1-0", got)
	}
	if got := selectorPoolTagForMember(plan, 99); got != "" {
		t.Fatalf("unknown member tag = %q, want empty", got)
	}
	if got := selectorMemberID(nil, "pool-0-0"); got != -1 {
		t.Fatalf("nil plan = %d", got)
	}
}

func TestSelectorMemberTagRoundTrip(t *testing.T) {
	plan := &configSelectorPlan{build: []int64{11, 22, 33}}
	tags := []string{"pool-0-0", "pool-1-0", "pool-2-0"}
	for index, wantTag := range tags {
		wantID := plan.build[index]
		if got := selectorMemberID(plan, wantTag); got != wantID {
			t.Fatalf("selectorMemberID(%q) = %d, want %d", wantTag, got, wantID)
		}
		if got := selectorPoolTagForMember(plan, wantID); got != wantTag {
			t.Fatalf("selectorPoolTagForMember(%d) = %q, want %q", wantID, got, wantTag)
		}
	}
	for _, tag := range []string{"pool-1", "pool-1-x-y", "", "pool-999-0"} {
		if got := selectorMemberID(plan, tag); got != -1 {
			t.Fatalf("non-canonical tag %q mapped to %d, want -1", tag, got)
		}
	}
	if got := selectorPoolTagForMember(nil, 11); got != "" {
		t.Fatalf("nil plan generated tag %q", got)
	}
}

func TestSelectorTagMatchesConfigBuild(t *testing.T) {
	writeConfigBuildFixture(t, selectorActionTestProfiles, baseSettingsJSON(t, "1", nil), `[]`)

	data, code := configBuildActionWire(t, `{}`)
	if code != actionCodeSuccess {
		t.Fatalf("configBuild code = %d", code)
	}
	coreConfig, _, _ := configBuildReplyDecode(t, data)
	var config struct {
		Outbounds []struct {
			Type      string   `json:"type"`
			Outbounds []string `json:"outbounds"`
		} `json:"outbounds"`
	}
	if err := json.Unmarshal([]byte(coreConfig), &config); err != nil {
		t.Fatalf("decode generated config: %v", err)
	}
	wantTag := configSelectorMemberTag(0)
	found := false
	for _, outbound := range config.Outbounds {
		if outbound.Type != "auto-selector" {
			continue
		}
		for _, memberTag := range outbound.Outbounds {
			if memberTag == wantTag {
				found = true
			}
		}
	}
	if !found {
		t.Fatalf("generated auto-selector outbounds do not contain canonical member tag %q: %s", wantTag, coreConfig)
	}
}
