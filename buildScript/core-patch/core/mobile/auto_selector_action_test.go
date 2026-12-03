package mobile

import (
	"encoding/json"
	"fmt"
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

func writeSelectorSelectionFixture(t *testing.T, base string, selectedProfileID int64) {
	t.Helper()
	writeDocumentFixture(t, base, profileSelectionDocumentName,
		fmt.Sprintf(`{"version":1,"selectedProfileId":%d,"currentGroupId":0,"updatedAt":1700000000123}`, selectedProfileID))
}

func selectorJSONInt(t *testing.T, value any) int64 {
	t.Helper()
	number, ok := value.(float64)
	if !ok {
		t.Fatalf("status field %#v is not a JSON number", value)
	}
	return int64(number)
}

// decodeAutoSelectorStatusSelectors unwraps the reply's `selectors` JSON string
// the same way the platform codec hands it to the client.
func decodeAutoSelectorStatusSelectors(t *testing.T, reply map[string]any) []map[string]any {
	t.Helper()
	encoded, err := json.Marshal(reply)
	if err != nil {
		t.Fatal(err)
	}
	var wire struct {
		Selectors string `json:"selectors"`
	}
	if err := json.Unmarshal(encoded, &wire); err != nil {
		t.Fatal(err)
	}
	var selectors []map[string]any
	if err := json.Unmarshal([]byte(wire.Selectors), &selectors); err != nil {
		t.Fatal(err)
	}
	return selectors
}

func loadSelectorSnapshotFixture(t *testing.T, selectedProfileID int64) *selectorDocumentSnapshot {
	t.Helper()
	base := withConfigInputBase(t)
	writeDocumentFixture(t, base, profilesDocumentName, selectorActionTestProfiles)
	writeSelectorSelectionFixture(t, base, selectedProfileID)
	snapshot, err := loadSelectorDocumentSnapshot()
	if err != nil {
		t.Fatalf("loadSelectorDocumentSnapshot: %v", err)
	}
	return snapshot
}

func TestSelectorIdentityUsesSelectionNotOutboundTag(t *testing.T) {
	snapshot := loadSelectorSnapshotFixture(t, 10)

	// The generated group tag is never a profile name. With no explicit id/name
	// the selection document identifies Sel B, not the first autoselector row.
	profileRow, ok := resolveSelectorRow(snapshot, autoSelectorIdentity{Tag: "proxy"})
	if !ok || rowInt64(profileRow, "id") != 10 {
		t.Fatalf("tag-only identity resolved id %d, want 10", rowInt64(profileRow, "id"))
	}
	profileRow, ok = resolveSelectorRow(snapshot, autoSelectorIdentity{Name: "Sel A"})
	if !ok || rowInt64(profileRow, "id") != 1 {
		t.Fatalf("explicit name resolved id %d, want 1", rowInt64(profileRow, "id"))
	}
	profileRow, ok = resolveSelectorRow(snapshot, autoSelectorIdentity{ProfileID: 1})
	if !ok || rowInt64(profileRow, "id") != 1 {
		t.Fatalf("explicit profile id resolved id %d, want 1", rowInt64(profileRow, "id"))
	}
}

func TestSelectorStatusReportsAllSelectorsAndCorePinnedID(t *testing.T) {
	snapshot := loadSelectorSnapshotFixture(t, 10)
	statuses := []*AutoSelectorStatus{
		{Tag: "proxy", Phase: "ready", Pinned: "pool-0-0", MembersTotal: 1,
			members: []*AutoSelectorMember{{Tag: "pool-0-0"}}},
		{Tag: "custom-sel", Phase: "ready", Pinned: "pool-0-0", MembersTotal: 1,
			members: []*AutoSelectorMember{{Tag: "pool-0-0"}}},
	}

	reply := buildAutoSelectorStatusReply(statuses, snapshot, autoSelectorIdentity{}, nil)
	encoded, err := json.Marshal(reply)
	if err != nil {
		t.Fatal(err)
	}
	var wire struct {
		Status    string `json:"status"`
		Selectors string `json:"selectors"`
	}
	if err := json.Unmarshal(encoded, &wire); err != nil {
		t.Fatal(err)
	}
	var primary map[string]any
	if err := json.Unmarshal([]byte(wire.Status), &primary); err != nil {
		t.Fatal(err)
	}
	var selectors []map[string]any
	if err := json.Unmarshal([]byte(wire.Selectors), &selectors); err != nil {
		t.Fatal(err)
	}
	if len(selectors) != 2 {
		t.Fatalf("selectors length = %d, want 2", len(selectors))
	}
	if primary["selector_name"] != "Sel B" || selectorJSONInt(t, primary["selector_id"]) != 10 {
		t.Fatalf("primary selector = %v / %v, want Sel B / 10", primary["selector_name"], primary["selector_id"])
	}
	if got := selectorJSONInt(t, primary["pinned_id"]); got != 3 {
		t.Fatalf("primary pinned_id = %d, want 3 from status.Pinned", got)
	}
	if selectors[1]["tag"] != "custom-sel" {
		t.Fatalf("second selector tag = %v, want custom-sel", selectors[1]["tag"])
	}
	// The second running group is a custom full config: it has no profiles
	// document row, so it must not borrow Sel B's plan for its ids. Its own
	// canonical-looking pin still reports -1 and stays visible as pinned_tag.
	if got := selectorJSONInt(t, selectors[1]["selector_id"]); got != -1 {
		t.Fatalf("non-primary selector_id = %d, want -1", got)
	}
	if selectors[1]["selector_name"] != "custom-sel" {
		t.Fatalf("non-primary selector_name = %v, want the kernel tag", selectors[1]["selector_name"])
	}
	members, ok := selectors[1]["members"].([]any)
	if !ok || len(members) != 1 {
		t.Fatalf("non-primary members = %#v, want one entry", selectors[1]["members"])
	}
	if got := selectorJSONInt(t, members[0].(map[string]any)["id"]); got != -1 {
		t.Fatalf("non-primary member id = %d, want -1", got)
	}
	if got := selectorJSONInt(t, selectors[1]["pinned_id"]); got != -1 {
		t.Fatalf("non-primary pinned_id = %d, want -1 (not Sel B's plan)", got)
	}
	if selectors[1]["pinned_tag"] != "pool-0-0" {
		t.Fatalf("pinned_tag = %v, want pool-0-0", selectors[1]["pinned_tag"])
	}
	// The generated group keeps the exact mapping.
	if got := selectorJSONInt(t, selectors[0]["selector_id"]); got != 10 {
		t.Fatalf("primary selector_id = %d, want 10", got)
	}
	primaryMembers, ok := selectors[0]["members"].([]any)
	if !ok || len(primaryMembers) != 1 {
		t.Fatalf("primary members = %#v, want one entry", selectors[0]["members"])
	}
	if got := selectorJSONInt(t, primaryMembers[0].(map[string]any)["id"]); got != 3 {
		t.Fatalf("primary member id = %d, want 3", got)
	}
}

// The primary status is not always the first one: the resolved plan may belong
// to a later group, and the earlier custom group must still report -1.
func TestSelectorStatusNonPrimarySelectorDoesNotReusePrimaryPlan(t *testing.T) {
	snapshot := loadSelectorSnapshotFixture(t, 10)
	statuses := []*AutoSelectorStatus{
		{Tag: "custom-sel", Phase: "ready", Pinned: "pool-0-0", MembersTotal: 1,
			members: []*AutoSelectorMember{{Tag: "pool-0-0"}}},
		{Tag: "warp-bypass", Phase: "ready", Pinned: "pool-0-0", MembersTotal: 1,
			members: []*AutoSelectorMember{{Tag: "pool-0-0"}}},
	}

	// Sel A is resolved explicitly and WARP is on, so its generated group tag is
	// warp-bypass — the second running status.
	reply := buildAutoSelectorStatusReply(statuses, snapshot,
		autoSelectorIdentity{Name: "Sel A"}, map[string]string{"enable_warp": "1"})
	selectors := decodeAutoSelectorStatusSelectors(t, reply)
	if len(selectors) != 2 {
		t.Fatalf("selectors length = %d, want 2", len(selectors))
	}
	if got := selectorJSONInt(t, selectors[0]["selector_id"]); got != -1 {
		t.Fatalf("custom selector_id = %d, want -1", got)
	}
	if got := selectorJSONInt(t, selectors[0]["pinned_id"]); got != -1 {
		t.Fatalf("custom pinned_id = %d, want -1 (not Sel A's plan)", got)
	}
	members, ok := selectors[0]["members"].([]any)
	if !ok || len(members) != 1 {
		t.Fatalf("custom members = %#v, want one entry", selectors[0]["members"])
	}
	if got := selectorJSONInt(t, members[0].(map[string]any)["id"]); got != -1 {
		t.Fatalf("custom member id = %d, want -1", got)
	}
	if selectors[1]["selector_name"] != "Sel A" || selectorJSONInt(t, selectors[1]["selector_id"]) != 1 {
		t.Fatalf("warp-bypass selector = %v / %v, want Sel A / 1",
			selectors[1]["selector_name"], selectors[1]["selector_id"])
	}
	if got := selectorJSONInt(t, selectors[1]["pinned_id"]); got != 2 {
		t.Fatalf("Sel A pinned_id = %d, want 2", got)
	}
}

// A settings write can change the derived group tag before the running core is
// rebuilt. With one running selector the identity is still unambiguous.
func TestSelectorStatusSingleRunningSelectorToleratesSettingsDrift(t *testing.T) {
	snapshot := loadSelectorSnapshotFixture(t, 10)
	statuses := []*AutoSelectorStatus{
		{Tag: "warp-bypass", Phase: "ready", Pinned: "pool-0-0", MembersTotal: 1,
			members: []*AutoSelectorMember{{Tag: "pool-0-0"}}},
	}

	// Settings say plain proxy, while the core still runs the WARP-tagged group.
	reply := buildAutoSelectorStatusReply(statuses, snapshot,
		autoSelectorIdentity{Name: "Sel B"}, map[string]string{"enable_warp": "0"})
	selectors := decodeAutoSelectorStatusSelectors(t, reply)
	if len(selectors) != 1 {
		t.Fatalf("selectors length = %d, want 1", len(selectors))
	}
	if selectors[0]["selector_name"] != "Sel B" || selectorJSONInt(t, selectors[0]["selector_id"]) != 10 {
		t.Fatalf("drifted single selector = %v / %v, want Sel B / 10",
			selectors[0]["selector_name"], selectors[0]["selector_id"])
	}
	if got := selectorJSONInt(t, selectors[0]["pinned_id"]); got != 3 {
		t.Fatalf("pinned_id = %d, want 3", got)
	}
}

// With several running groups and no group tag matching the resolved selector,
// nothing may claim the plan: attributing it to the first group would be the
// original wrong-mapping bug.
func TestSelectorStatusAmbiguousTagsMapNoPlan(t *testing.T) {
	snapshot := loadSelectorSnapshotFixture(t, 10)
	statuses := []*AutoSelectorStatus{
		{Tag: "custom-a", Phase: "ready", Pinned: "pool-0-0"},
		{Tag: "custom-b", Phase: "ready", Pinned: "pool-0-0"},
	}

	reply := buildAutoSelectorStatusReply(statuses, snapshot,
		autoSelectorIdentity{Name: "Sel B"}, map[string]string{"enable_warp": "0"})
	selectors := decodeAutoSelectorStatusSelectors(t, reply)
	if len(selectors) != 2 {
		t.Fatalf("selectors length = %d, want 2", len(selectors))
	}
	for index, selector := range selectors {
		if got := selectorJSONInt(t, selector["selector_id"]); got != -1 {
			t.Fatalf("selector %d selector_id = %d, want -1", index, got)
		}
		if got := selectorJSONInt(t, selector["pinned_id"]); got != -1 {
			t.Fatalf("selector %d pinned_id = %d, want -1", index, got)
		}
	}
}

func TestSelectorStatusPlanOwnerIndex(t *testing.T) {
	status := func(tag string) *AutoSelectorStatus { return &AutoSelectorStatus{Tag: tag} }
	cases := []struct {
		name       string
		statuses   []*AutoSelectorStatus
		primaryTag string
		planned    bool
		want       int
	}{
		{name: "no plan", statuses: []*AutoSelectorStatus{status("proxy")}, primaryTag: "proxy", planned: false, want: -1},
		{name: "no status", statuses: nil, primaryTag: "proxy", planned: true, want: -1},
		{name: "tag match first", statuses: []*AutoSelectorStatus{status("proxy"), status("custom")}, primaryTag: "proxy", planned: true, want: 0},
		{name: "tag match later", statuses: []*AutoSelectorStatus{status("custom"), status("warp-bypass")}, primaryTag: "warp-bypass", planned: true, want: 1},
		{name: "single status drift", statuses: []*AutoSelectorStatus{status("warp-bypass")}, primaryTag: "proxy", planned: true, want: 0},
		{name: "no match multi", statuses: []*AutoSelectorStatus{status("custom-a"), status("custom-b")}, primaryTag: "proxy", planned: true, want: -1},
		{name: "empty primary tag multi", statuses: []*AutoSelectorStatus{status("a"), status("b")}, primaryTag: "", planned: true, want: -1},
		{name: "empty primary tag single", statuses: []*AutoSelectorStatus{status("a")}, primaryTag: "", planned: true, want: 0},
	}
	for _, test := range cases {
		if got := selectorStatusPlanOwnerIndex(test.statuses, test.primaryTag, test.planned); got != test.want {
			t.Fatalf("%s: owner index = %d, want %d", test.name, got, test.want)
		}
	}
}

func TestSelectorStatusExplicitIdentitySelectsNamedSelector(t *testing.T) {
	snapshot := loadSelectorSnapshotFixture(t, 10)
	statuses := []*AutoSelectorStatus{
		{Tag: "warp-bypass", Phase: "ready", Pinned: "pool-0-0"},
		{Tag: "custom-sel", Phase: "ready", Pinned: ""},
	}
	// WARP is on, so Sel A's generated group carries the warp-bypass tag the
	// first running status reports; the explicit name still picks the profile.
	reply := buildAutoSelectorStatusReply(statuses, snapshot,
		autoSelectorIdentity{Name: "Sel A"}, map[string]string{"enable_warp": "1"})
	encoded, _ := json.Marshal(reply)
	var wire struct {
		Status    string `json:"status"`
		Selectors string `json:"selectors"`
	}
	if err := json.Unmarshal(encoded, &wire); err != nil {
		t.Fatal(err)
	}
	var primary map[string]any
	if err := json.Unmarshal([]byte(wire.Status), &primary); err != nil {
		t.Fatal(err)
	}
	if primary["selector_name"] != "Sel A" || selectorJSONInt(t, primary["selector_id"]) != 1 {
		t.Fatalf("explicit name selected %v / %v, want Sel A / 1", primary["selector_name"], primary["selector_id"])
	}
	if got := selectorJSONInt(t, primary["pinned_id"]); got != 2 {
		t.Fatalf("pinned_id = %d, want 2 for Sel A pool-0-0", got)
	}
	selectors := decodeAutoSelectorStatusSelectors(t, reply)
	if len(selectors) != 2 {
		t.Fatalf("selectors length = %d, want 2", len(selectors))
	}
	// The custom group is not described by the document: -1, tag as its name.
	if got := selectorJSONInt(t, selectors[1]["selector_id"]); got != -1 {
		t.Fatalf("custom selector_id = %d, want -1", got)
	}
	if selectors[1]["selector_name"] != "custom-sel" {
		t.Fatalf("custom selector_name = %v, want custom-sel", selectors[1]["selector_name"])
	}
}

func TestSelectorActionRuntimeTagResolution(t *testing.T) {
	plain := map[string]string{"enable_warp": "0"}
	warp := map[string]string{"enable_warp": "1"}

	if tag, err := autoSelectorActionRuntimeTag(autoSelectorIdentity{Tag: "custom"}, false,
		map[string]bool{"proxy": true}, plain); err != nil || tag != "custom" {
		t.Fatalf("explicit tag = %q, %v; want custom, nil", tag, err)
	}
	if tag, err := autoSelectorActionRuntimeTag(autoSelectorIdentity{}, false,
		map[string]bool{"proxy": true}, plain); err != nil || tag != "" {
		t.Fatalf("unresolved implicit tag = %q, %v; want empty, nil", tag, err)
	}
	if tag, err := autoSelectorActionRuntimeTag(autoSelectorIdentity{}, true,
		map[string]bool{"proxy": true}, plain); err != nil || tag != "proxy" {
		t.Fatalf("resolved implicit tag = %q, %v; want proxy, nil", tag, err)
	}
	if tag, err := autoSelectorActionRuntimeTag(autoSelectorIdentity{}, true,
		map[string]bool{"warp-bypass": true}, warp); err != nil || tag != "warp-bypass" {
		t.Fatalf("warp implicit tag = %q, %v; want warp-bypass, nil", tag, err)
	}
	if _, err := autoSelectorActionRuntimeTag(autoSelectorIdentity{ProfileID: 1}, true,
		map[string]bool{"proxy": true}, warp); err == nil {
		t.Fatal("an explicit identity with no matching running group tag must fail")
	}
}

func TestSelectorExplicitIdentityTagRoundTrip(t *testing.T) {
	snapshot := loadSelectorSnapshotFixture(t, 10)
	cases := []struct {
		identity   autoSelectorIdentity
		wantRowID  int64
		wantPlanID int64
	}{
		{identity: autoSelectorIdentity{ProfileID: 1}, wantRowID: 1, wantPlanID: 2},
		{identity: autoSelectorIdentity{Name: "Sel B"}, wantRowID: 10, wantPlanID: 3},
	}
	for _, test := range cases {
		profileRow, ok := resolveSelectorRow(snapshot, test.identity)
		if !ok || rowInt64(profileRow, "id") != test.wantRowID {
			t.Fatalf("identity %#v resolved id %d, want %d", test.identity, rowInt64(profileRow, "id"), test.wantRowID)
		}
		plan, profile, ok := selectorPlanForRow(snapshot, profileRow)
		if !ok || profile.ID != test.wantRowID {
			t.Fatalf("plan for %#v: profile id %d, ok=%v", test.identity, profile.ID, ok)
		}
		tag := selectorPoolTagForMember(plan, test.wantPlanID)
		if tag != "pool-0-0" {
			t.Fatalf("pin tag for %#v = %q, want pool-0-0", test.identity, tag)
		}
		if got := selectorMemberID(plan, tag); got != test.wantPlanID {
			t.Fatalf("tag round trip for %#v = %d, want %d", test.identity, got, test.wantPlanID)
		}
	}
}
