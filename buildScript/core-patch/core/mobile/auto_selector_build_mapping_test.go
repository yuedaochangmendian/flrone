// The auto-selector status/pin mapping must describe the running kernel, not a
// plan recomputed from a documents snapshot that has since moved. Two things
// make the recomputed plan diverge: a member the build rejected (the kernel's
// pool tags keep the plan index, not a dense sequence over survivors) and a
// latency result that reorders the members after the build. Both made the UI
// show the wrong profile for a running member and made "pin" select a server
// the user did not tap; these tests pin the corrected behaviour.
package mobile

import (
	"encoding/json"
	"reflect"
	"testing"
)

const autoSelectorMappingProfiles = `{
  "version": 1,
  "nextProfileId": 6,
  "nextGroupId": 2,
  "profiles": [
    {"id": 1, "type": "autoselector", "name": "Mapping Selector", "gid": 0, "user_order": 0, "latency": 0, "latency_at": 0,
     "outbound_json": "{\"gids\":[1],\"pinned_id\":-1,\"type\":\"autoselector\"}"},
    {"id": 2, "type": "shadowsocks", "name": "Alpha", "gid": 1, "user_order": 0, "latency": 0, "latency_at": 0,
     "outbound_json": "{\"method\":\"aes-256-gcm\",\"password\":\"p\",\"server\":\"198.51.100.61\",\"server_port\":8388,\"tag\":\"Alpha\",\"type\":\"shadowsocks\"}"},
    {"id": 3, "type": "shadowsocks", "name": "Broken", "gid": 1, "user_order": 1, "latency": 0, "latency_at": 0,
     "outbound_json": ""},
    {"id": 4, "type": "socks", "name": "Gamma", "gid": 1, "user_order": 2, "latency": 0, "latency_at": 0,
     "outbound_json": "{\"server\":\"198.51.100.62\",\"server_port\":1080,\"tag\":\"Gamma\",\"type\":\"socks\"}"},
    {"id": 5, "type": "shadowsocks", "name": "Delta", "gid": 1, "user_order": 3, "latency": 0, "latency_at": 0,
     "outbound_json": "{\"method\":\"aes-256-gcm\",\"password\":\"p\",\"server\":\"198.51.100.63\",\"server_port\":8388,\"tag\":\"Delta\",\"type\":\"shadowsocks\"}"}
  ],
  "groups": [
    {"id": 1, "name": "Pool", "display_order": 0, "landing_proxy_id": -1, "front_proxy_id": -1, "single": false}
  ]
}`

// autoSelectorMappingProfilesReordered is the same document after manual latency
// tests: the plan now orders the members 4, 5, 2, 3 instead of 2, 3, 4, 5. The
// validity window is enormous so the stored timestamps stay fresh in a test.
const autoSelectorMappingProfilesReordered = `{
  "version": 1,
  "nextProfileId": 6,
  "nextGroupId": 2,
  "profiles": [
    {"id": 1, "type": "autoselector", "name": "Mapping Selector", "gid": 0, "user_order": 0, "latency": 0, "latency_at": 0,
     "outbound_json": "{\"gids\":[1],\"pinned_id\":-1,\"result_validity_mins\":100000000,\"type\":\"autoselector\"}"},
    {"id": 2, "type": "shadowsocks", "name": "Alpha", "gid": 1, "user_order": 0, "latency": 500, "latency_at": 1700000000,
     "outbound_json": "{\"method\":\"aes-256-gcm\",\"password\":\"p\",\"server\":\"198.51.100.61\",\"server_port\":8388,\"tag\":\"Alpha\",\"type\":\"shadowsocks\"}"},
    {"id": 3, "type": "shadowsocks", "name": "Broken", "gid": 1, "user_order": 1, "latency": 0, "latency_at": 0,
     "outbound_json": ""},
    {"id": 4, "type": "socks", "name": "Gamma", "gid": 1, "user_order": 2, "latency": 10, "latency_at": 1700000000,
     "outbound_json": "{\"server\":\"198.51.100.62\",\"server_port\":1080,\"tag\":\"Gamma\",\"type\":\"socks\"}"},
    {"id": 5, "type": "shadowsocks", "name": "Delta", "gid": 1, "user_order": 3, "latency": 20, "latency_at": 1700000000,
     "outbound_json": "{\"method\":\"aes-256-gcm\",\"password\":\"p\",\"server\":\"198.51.100.63\",\"server_port\":8388,\"tag\":\"Delta\",\"type\":\"shadowsocks\"}"}
  ],
  "groups": [
    {"id": 1, "name": "Pool", "display_order": 0, "landing_proxy_id": -1, "front_proxy_id": -1, "single": false}
  ]
}`

func autoSelectorMappingPlan(t *testing.T) *configSelectorPlan {
	t.Helper()
	snapshot, err := loadSelectorDocumentSnapshot()
	if err != nil {
		t.Fatalf("loadSelectorDocumentSnapshot: %v", err)
	}
	profileRow, ok := resolveSelectorRow(snapshot, autoSelectorIdentity{ProfileID: 1})
	if !ok {
		t.Fatal("the selector fixture row did not resolve")
	}
	plan, _, ok := selectorPlanForRow(snapshot, profileRow)
	if !ok {
		t.Fatal("the selector fixture did not produce a plan")
	}
	return plan
}

func autoSelectorMappingBuild(t *testing.T) string {
	t.Helper()
	data, code := configBuildActionWire(t, `{}`)
	if code != actionCodeSuccess {
		t.Fatalf("configBuild failed: %s", configBuildActionError(t, `{}`))
	}
	coreConfig, _, _ := configBuildReplyDecode(t, data)
	return coreConfig
}

func autoSelectorMappingBuiltTags(t *testing.T, coreConfig string) []string {
	t.Helper()
	var config struct {
		Outbounds []struct {
			Type      string   `json:"type"`
			Tag       string   `json:"tag"`
			Outbounds []string `json:"outbounds"`
		} `json:"outbounds"`
	}
	if err := json.Unmarshal([]byte(coreConfig), &config); err != nil {
		t.Fatalf("decode generated config: %v", err)
	}
	for _, outbound := range config.Outbounds {
		if outbound.Type == "auto-selector" && outbound.Tag == "proxy" {
			return outbound.Outbounds
		}
	}
	t.Fatalf("generated config has no auto-selector group: %s", coreConfig)
	return nil
}

func autoSelectorMappingStatusReply(t *testing.T, snapshot *selectorDocumentSnapshot, tags []string, pinned string) []map[string]any {
	t.Helper()
	members := make([]*AutoSelectorMember, 0, len(tags))
	for _, tag := range tags {
		members = append(members, &AutoSelectorMember{Tag: tag})
	}
	statuses := []*AutoSelectorStatus{{
		Tag:          "proxy",
		Phase:        "ready",
		Pinned:       pinned,
		MembersTotal: int32(len(tags)),
		members:      members,
	}}
	return decodeAutoSelectorStatusSelectors(t, buildAutoSelectorStatusReply(
		statuses, snapshot, autoSelectorIdentity{ProfileID: 1}, nil))
}

// A member the build rejects (here: an empty outbound_json, which the plan's
// eligibility check treats as a known-type row and only the build refuses) must
// leave its plan index free in the kernel tags. A dense sequence made
// pool-1-0 name the rejected profile while the kernel routed through the next
// member, so the ranking list showed the wrong node and pinning the next node
// addressed a tag the kernel did not have.
func TestAutoSelectorRejectedMemberKeepsPlanIndexTags(t *testing.T) {
	t.Cleanup(resetConfigSelectorBuildRecord)
	writeConfigBuildFixture(t, autoSelectorMappingProfiles, baseSettingsJSON(t, "1", nil), `[]`)

	coreConfig := autoSelectorMappingBuild(t)
	if got, want := autoSelectorMappingBuiltTags(t, coreConfig), []string{"pool-0-0", "pool-2-0", "pool-3-0"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("built member tags = %v, want %v", got, want)
	}

	plan := autoSelectorMappingPlan(t)
	if want := []int64{2, 3, 4, 5}; !reflect.DeepEqual(plan.build, want) {
		t.Fatalf("plan.build = %v, want %v (the broken row is eligible; only the build rejects it)", plan.build, want)
	}
	wantMembers := []configSelectorBuiltMember{{index: 0, id: 2}, {index: 2, id: 4}, {index: 3, id: 5}}
	if got := selectorRuntimeMembers(plan, 1); !reflect.DeepEqual(got, wantMembers) {
		t.Fatalf("running members = %v, want %v", got, wantMembers)
	}
	if tag := selectorPoolTagForMemberIn(selectorRuntimeMembers(plan, 1), 5); tag != "pool-3-0" {
		t.Fatalf("pin tag for Delta = %q, want pool-3-0 (the kernel's own tag)", tag)
	}

	snapshot, err := loadSelectorDocumentSnapshot()
	if err != nil {
		t.Fatal(err)
	}
	selectors := autoSelectorMappingStatusReply(t, snapshot,
		[]string{"pool-0-0", "pool-2-0", "pool-3-0"}, "pool-2-0")
	if len(selectors) != 1 {
		t.Fatalf("selectors length = %d, want 1", len(selectors))
	}
	members, _ := selectors[0]["members"].([]any)
	if len(members) != 3 {
		t.Fatalf("members length = %d, want 3", len(members))
	}
	gamma, _ := members[1].(map[string]any)
	if gamma == nil || selectorJSONInt(t, gamma["id"]) != 4 || gamma["name"] != "Gamma" {
		t.Fatalf("pool-2-0 mapped to %v, want profile 4 (Gamma)", gamma)
	}
	if got := selectorJSONInt(t, selectors[0]["pinned_id"]); got != 4 {
		t.Fatalf("pinned_id = %d, want 4 for pool-2-0", got)
	}
}

// A latency test can reorder plan.build after the kernel was built. The status
// and pin actions must keep using the build's member order, or every running
// tag maps to whichever profile now happens to sit at that plan position.
func TestAutoSelectorStatusMappingSurvivesLatencyReorder(t *testing.T) {
	t.Cleanup(resetConfigSelectorBuildRecord)
	base := writeConfigBuildFixture(t, autoSelectorMappingProfiles, baseSettingsJSON(t, "1", nil), `[]`)

	coreConfig := autoSelectorMappingBuild(t)
	if got, want := autoSelectorMappingBuiltTags(t, coreConfig), []string{"pool-0-0", "pool-2-0", "pool-3-0"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("built member tags = %v, want %v", got, want)
	}

	writeDocumentFixture(t, base, profilesDocumentName, autoSelectorMappingProfilesReordered)
	plan := autoSelectorMappingPlan(t)
	if len(plan.build) < 3 || plan.build[0] != 4 {
		t.Fatalf("plan.build = %v, want the latency reorder to lead with profile 4", plan.build)
	}
	wantMembers := []configSelectorBuiltMember{{index: 0, id: 2}, {index: 2, id: 4}, {index: 3, id: 5}}
	if got := selectorRuntimeMembers(plan, 1); !reflect.DeepEqual(got, wantMembers) {
		t.Fatalf("running members = %v, want the build-time mapping %v", got, wantMembers)
	}

	snapshot, err := loadSelectorDocumentSnapshot()
	if err != nil {
		t.Fatal(err)
	}
	selectors := autoSelectorMappingStatusReply(t, snapshot,
		[]string{"pool-0-0", "pool-2-0", "pool-3-0"}, "pool-0-0")
	members, _ := selectors[0]["members"].([]any)
	alpha, _ := members[0].(map[string]any)
	if alpha == nil || selectorJSONInt(t, alpha["id"]) != 2 || alpha["name"] != "Alpha" {
		t.Fatalf("pool-0-0 mapped to %v after the reorder, want profile 2 (Alpha)", alpha)
	}
	if got := selectorJSONInt(t, selectors[0]["pinned_id"]); got != 2 {
		t.Fatalf("pinned_id = %d after the reorder, want 2", got)
	}
	if tag := selectorPoolTagForMemberIn(selectorRuntimeMembers(plan, 1), 4); tag != "pool-2-0" {
		t.Fatalf("pin tag for Gamma = %q, want pool-2-0 (the kernel's own tag)", tag)
	}
}
