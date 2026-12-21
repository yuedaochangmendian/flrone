package mobile

import (
	"encoding/json"
	"testing"
)

// A backup carries every routing table, so the attached restore path replaces
// the whole library. The legacy `{"route":...}` form (covered by
// TestRestoreRouteObjectDispatchesThroughTheBus) still replaces the active
// profile only; this pins the library form the Dart backup path now sends.
func TestRestoreRouteObjectReplacesWholeLibrary(t *testing.T) {
	withRouteStore(t)
	payload := `{"profiles":[` +
		`{"id":1,"name":"Home","route":{"rules":[{"action":"reject","network":"udp","port":[443]}],"final":"proxy"}},` +
		`{"id":2,"name":"Away","route":{"rules":[{"action":"route","outbound":"direct","ip_is_private":true}],"final":"direct"}}` +
		`]}`
	answer := RunAction(`{"id":"restore-library","method":"restoreRouteObject","data":` + payload + `}`)
	var decoded ActionResult
	if err := json.Unmarshal([]byte(answer), &decoded); err != nil {
		t.Fatalf("decode action result: %v (%s)", err, answer)
	}
	if decoded.Id != "restore-library" || decoded.Code != actionCodeSuccess {
		t.Fatalf("restore result = %#v", decoded)
	}

	dir, err := documentsDir()
	if err != nil {
		t.Fatalf("documents dir: %v", err)
	}
	profiles, revision, err := readRouteLibraryAt(dir)
	if err != nil {
		t.Fatalf("read back the library: %v", err)
	}
	if len(profiles) != 2 {
		t.Fatalf("library = %d profiles, want 2", len(profiles))
	}
	if profiles[0].ID != 1 || profiles[0].Name != "Home" {
		t.Fatalf("profile 0 = %+v, want id 1 named Home", profiles[0])
	}
	if profiles[1].ID != 2 || profiles[1].Name != "Away" {
		t.Fatalf("profile 1 = %+v, want id 2 named Away", profiles[1])
	}
	if revision != 1 {
		t.Fatalf("revision = %d, want 1 (the restore bumps the stored revision)", revision)
	}
	if got := profiles[1].Route["final"]; got != "direct" {
		t.Fatalf("profile 1 final = %v, want direct", got)
	}
}

// A library payload whose profiles do not validate must leave the document
// untouched: the whole set is checked before anything is written.
func TestRestoreRouteLibraryRefusesInvalidProfile(t *testing.T) {
	withRouteStore(t)
	// Seed a valid single-route library so "untouched" is observable.
	seed := `{"route":{"rules":[{"action":"reject","network":"udp","port":[443]}],"final":"proxy"}}`
	if answer := RunAction(`{"id":"seed","method":"restoreRouteObject","data":` + seed + `}`); !actionSucceeded(t, answer) {
		t.Fatalf("seed restore failed: %s", answer)
	}
	before, beforeRevision, err := readRouteObject()
	if err != nil {
		t.Fatalf("read the seeded route: %v", err)
	}

	bad := `{"profiles":[` +
		`{"id":1,"name":"Good","route":{"rules":[{"action":"reject"}],"final":"proxy"}},` +
		`{"id":2,"name":"Bad","route":{"rules":[{"action":"not-an-action"}],"final":"proxy"}}` +
		`]}`
	answer := RunAction(`{"id":"bad","method":"restoreRouteObject","data":` + bad + `}`)
	var decoded ActionResult
	if err := json.Unmarshal([]byte(answer), &decoded); err != nil {
		t.Fatalf("decode action result: %v (%s)", err, answer)
	}
	if decoded.Code == actionCodeSuccess {
		t.Fatalf("an invalid profile must not restore: %#v", decoded)
	}

	after, afterRevision, err := readRouteObject()
	if err != nil {
		t.Fatalf("read back: %v", err)
	}
	if afterRevision != beforeRevision {
		t.Fatalf("revision moved to %d from %d; nothing should have been written", afterRevision, beforeRevision)
	}
	if len(nativeRuleObjects(after)) != len(nativeRuleObjects(before)) {
		t.Fatalf("the stored route changed: %#v", after)
	}
}

// Two profiles sharing an id would make current_route_id ambiguous, so the
// restore refuses the set.
func TestRestoreRouteLibraryRefusesDuplicateIDs(t *testing.T) {
	withRouteStore(t)
	dup := `{"profiles":[` +
		`{"id":1,"name":"One","route":{"rules":[{"action":"reject"}],"final":"proxy"}},` +
		`{"id":1,"name":"Two","route":{"rules":[{"action":"reject"}],"final":"proxy"}}` +
		`]}`
	answer := RunAction(`{"id":"dup","method":"restoreRouteObject","data":` + dup + `}`)
	var decoded ActionResult
	if err := json.Unmarshal([]byte(answer), &decoded); err != nil {
		t.Fatalf("decode action result: %v (%s)", err, answer)
	}
	if decoded.Code == actionCodeSuccess {
		t.Fatalf("a duplicate profile id must not restore: %#v", decoded)
	}
}

func actionSucceeded(t *testing.T, answer string) bool {
	t.Helper()
	var decoded ActionResult
	if err := json.Unmarshal([]byte(answer), &decoded); err != nil {
		t.Fatalf("decode action result: %v (%s)", err, answer)
	}
	return decoded.Code == actionCodeSuccess
}
