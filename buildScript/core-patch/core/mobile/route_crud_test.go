// The single global rule table and its wire normalisation (ADR 0002, phase 3c).
//
// The retired design had profile CRUD, a current-profile marker, batch add,
// reset and a per-profile opt-out. All of it collapsed into one document and
// three wire methods. These tests pin the parts that fail silently at runtime
// and are invisible to gofmt/CI compile: a save that loses a column, an id that
// changes on round-trip, a short list name stored verbatim (which builds as a
// match-all rule), and a delete that misses.
//
// The document store is exercised for real (t.TempDir + writeDocument). The
// `settings` table belongs to the host — Room is its only writer — so no test
// here watches a SQL write. The contract test at the bottom asserts the stronger
// property instead: no production Go file in this package names `settings` in
// SQL at all. A per-call foreign connection against that WAL file can
// checkpoint/truncate it under Room's reader, which is exactly what surfaced as
// SQLITE_IOERR_SHORT_READ (522) when VpnService started reading a setting.
package mobile

import (
	"encoding/json"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"testing"
)

// withRouteStore points the document store at a fresh temporary directory and
// restores the base path afterwards, so one test cannot see another's files.
func withRouteStore(t *testing.T) {
	t.Helper()
	previous := sBasePath
	sBasePath = t.TempDir()
	t.Cleanup(func() { sBasePath = previous })
}

func callJSON(t *testing.T, handler actionHandler, payload string) (any, error) {
	t.Helper()
	if payload == "" {
		return handler(nil)
	}
	return handler(json.RawMessage(payload))
}

func storedGlobalRules(t *testing.T) []row {
	t.Helper()
	rules, _, err := readDocument(globalRulesDoc)
	if err != nil {
		t.Fatalf("read %s: %v", globalRulesDoc, err)
	}
	return rules
}

func storedRevision(t *testing.T) uint64 {
	t.Helper()
	_, revision, err := readDocument(globalRulesDoc)
	if err != nil {
		t.Fatalf("read %s: %v", globalRulesDoc, err)
	}
	return revision
}

func TestMissingGlobalRulesReturnsBundledDefaults(t *testing.T) {
	withRouteStore(t)

	got, err := callJSON(t, handleGetGlobalRules, "")
	if err != nil {
		t.Fatalf("get: %v", err)
	}
	rules := got.(map[string]any)["rules"].([]any)
	if len(rules) != 7 {
		t.Fatalf("missing document must yield 7 defaults, got %d", len(rules))
	}
	first := rules[0].(map[string]any)
	if first["action"] != "hijack-dns" || first["protocol"] != "dns" {
		t.Fatalf("default DNS rule = %#v", first)
	}
	resolve := rules[4].(map[string]any)
	if resolve["action"] != "resolve" {
		t.Fatalf("the FakeDNS resolve rule must follow the private rules: %#v", resolve)
	}
	last := rules[6].(map[string]any)
	if last["name"] != "China" || last["outbound_id"] != OutboundDirect {
		t.Fatalf("default China rule = %#v", last)
	}
	tags := last["rule_set_json"].([]any)
	if len(tags) != 3 || tags[2] != "geoip-cn" {
		t.Fatalf("default China rule sets = %v", tags)
	}
	if _, err := os.Stat(filepath.Join(sBasePath, "documents", globalRulesDoc+".json")); !os.IsNotExist(err) {
		t.Fatalf("reading defaults must not write the document: %v", err)
	}
}

func TestExistingEmptyGlobalRulesStaysEmpty(t *testing.T) {
	withRouteStore(t)
	if err := writeDocument(globalRulesDoc, []row{}, 0); err != nil {
		t.Fatalf("write empty document: %v", err)
	}

	got, err := callJSON(t, handleGetGlobalRules, "")
	if err != nil {
		t.Fatalf("get: %v", err)
	}
	if rules := got.(map[string]any)["rules"].([]any); len(rules) != 0 {
		t.Fatalf("an existing empty document must stay empty, got %d rules", len(rules))
	}
}

// --- single table ------------------------------------------------------------

// A full table round trip: every column the client sends must survive save and
// come back through get, with a stable id and an `enabled` flag derived from
// the row's own `disabled` field.
func TestGlobalRulesSaveGetRoundTrip(t *testing.T) {
	withRouteStore(t)

	saved, err := callJSON(t, handleSaveGlobalRules, `{"rules":[
		{"id":1,"name":"CN","type":"custom","action":"route","outbound_id":-2,
		 "domain":["example.com"],"rule_set":["geoip-cn"],"tls_fragment":true},
		{"id":2,"name":"Block ads","type":"simple_address_block",
		 "action":"reject","domain_suffix":["ads.example"],"disabled":true}
	]}`)
	if err != nil {
		t.Fatalf("save: %v", err)
	}
	reply := saved.(map[string]any)["rules"].([]any)
	if len(reply) != 2 {
		t.Fatalf("want two rules in the save answer, got %d", len(reply))
	}

	// Read through the other handler: this is what a fresh app launch sees.
	got, err := callJSON(t, handleGetGlobalRules, "")
	if err != nil {
		t.Fatalf("get: %v", err)
	}
	wire := got.(map[string]any)["rules"].([]any)
	if len(wire) != 2 {
		t.Fatalf("want two rules, got %d", len(wire))
	}
	first := wire[0].(map[string]any)
	if first["id"] != int64(1) || first["name"] != "CN" || first["enabled"] != true {
		t.Fatalf("first rule lost its identity/enabled state: %#v", first)
	}
	if got := first["domain_json"].([]any); len(got) != 1 || got[0] != "example.com" {
		t.Fatalf("domain_json: %v", first["domain_json"])
	}
	if got := first["rule_set_json"].([]any); len(got) != 1 || got[0] != "geoip-cn" {
		t.Fatalf("rule_set_json: %v", first["rule_set_json"])
	}
	if first["tls_fragment"] != true {
		t.Fatalf("tls_fragment: %v", first["tls_fragment"])
	}
	second := wire[1].(map[string]any)
	if second["id"] != int64(2) || second["enabled"] != false {
		t.Fatalf("second rule must keep id 2 and be disabled: %#v", second)
	}
	if got := second["domain_suffix_json"].([]any); len(got) != 1 || got[0] != "ads.example" {
		t.Fatalf("domain_suffix_json: %v", second["domain_suffix_json"])
	}

	// The stored document is the authority, not the handler's own answer.
	if stored := storedGlobalRules(t); len(stored) != 2 {
		t.Fatalf("want two stored rules, got %d", len(stored))
	}
}

// A client that sends a plain rule object back by position keeps that row's
// id and every column it did not send, instead of getting a fresh identity
// with the conditions wiped.
func TestGlobalRulesSavePreservesIdsAndColumns(t *testing.T) {
	withRouteStore(t)

	if _, err := callJSON(t, handleSaveGlobalRules, `{"rules":[
		{"id":7,"name":"Kept","type":"custom","outbound_id":-2,
		 "port":["80","443"],"tls_spoof":"google"}
	]}`); err != nil {
		t.Fatalf("seed save: %v", err)
	}
	if _, err := callJSON(t, handleSaveGlobalRules, `{"rules":[
		{"id":7,"name":"Renamed","type":"custom"}
	]}`); err != nil {
		t.Fatalf("second save: %v", err)
	}

	stored := storedGlobalRules(t)
	if len(stored) != 1 {
		t.Fatalf("want one rule, got %d", len(stored))
	}
	if got := rowInt64(stored[0], "id"); got != 7 {
		t.Fatalf("id must survive a positional save, got %d", got)
	}
	if got := rowString(stored[0], "name"); got != "Renamed" {
		t.Fatalf("name did not change: %q", got)
	}
	if got := jsonList(rowString(stored[0], "port_json")); len(got) != 2 {
		t.Fatalf("port_json was wiped: %v", stored[0]["port_json"])
	}
	if got := rowString(stored[0], "tls_spoof"); got != "google" {
		t.Fatalf("tls_spoof was wiped: %q", got)
	}
}

// The editor's save spells a cleared condition out as an empty list / string /
// false instead of omitting the column, because an omitted column keeps the
// stored value (the test above). This pins the other half of that contract: the
// spelled-out empty value really clears the column through the patch path, so
// clearing a field in the rule page lands instead of being a silent no-op.
func TestGlobalRulesPatchClearsSpelledOutEmptyColumns(t *testing.T) {
	withRouteStore(t)

	saved, err := callJSON(t, handleSaveGlobalRules, `{"rules":[
		{"id":1,"name":"CN","action":"route","outbound_id":-2,
		 "domain_json":["example.com"],"rule_set_json":["geoip-cn"],
		 "tls_spoof":"google","invert":true}
	]}`)
	if err != nil {
		t.Fatalf("seed save: %v", err)
	}
	version := saved.(map[string]any)["version"].(uint64)

	payload := `{"baseVersion":` + strconv.FormatUint(version, 10) + `,
		"updated":[{"id":1,"name":"CN","action":"route","outbound_id":-2,
		 "domain_json":[],"rule_set_json":[],"tls_spoof":"","invert":false}],
		"order":[1]}`
	if _, err := callJSON(t, handleSaveGlobalRulesPatch, payload); err != nil {
		t.Fatalf("patch: %v", err)
	}

	stored := storedGlobalRules(t)
	if len(stored) != 1 {
		t.Fatalf("want one stored rule, got %d", len(stored))
	}
	if got := jsonList(rowString(stored[0], "domain_json")); len(got) != 0 {
		t.Fatalf("domain_json was not cleared: %v", got)
	}
	if got := jsonList(rowString(stored[0], "rule_set_json")); len(got) != 0 {
		t.Fatalf("rule_set_json was not cleared: %v", got)
	}
	if got := rowString(stored[0], "tls_spoof"); got != "" {
		t.Fatalf("tls_spoof was not cleared: %q", got)
	}
	if rowBool(stored[0], "invert") {
		t.Fatal("invert was not cleared")
	}
}

// A row without an explicit id is always a new row. There is no positional
// fallback: a client must echo ids for existing rules. Otherwise a deletion or
// reorder could transplant one row's preserved columns onto an unrelated rule
// that happens to occupy the same index.
func TestGlobalRulesSaveWithoutIDDoesNotPreserveAnotherRow(t *testing.T) {
	withRouteStore(t)

	// Seed two rules with distinct preserved columns. Both echo ids, so the
	// seed save itself does not rely on positional reuse.
	if _, err := callJSON(t, handleSaveGlobalRules, `{"rules":[
		{"id":1,"name":"First","port":["80"],"tls_spoof":"first-only"},
		{"id":2,"name":"Second","port":["443"],"tls_spoof":"second-only"}
	]}`); err != nil {
		t.Fatalf("seed save: %v", err)
	}

	// Delete the first rule, then save a single id-less row. The old positional
	// fallback would match it to surviving id 2 and copy that row's port /
	// tls_spoof onto an unrelated rule; it must instead get a fresh id with no
	// preserved conditions.
	if _, err := callJSON(t, handleDeleteGlobalRule, `{"id":1}`); err != nil {
		t.Fatalf("delete: %v", err)
	}
	if _, err := callJSON(t, handleSaveGlobalRules, `{"rules":[
		{"name":"Fresh","type":"custom"}
	]}`); err != nil {
		t.Fatalf("save without id: %v", err)
	}

	stored := storedGlobalRules(t)
	if len(stored) != 1 {
		t.Fatalf("want one stored rule, got %d", len(stored))
	}
	got := stored[0]
	if id := rowInt64(got, "id"); id == 0 || id == 2 {
		t.Fatalf("id-less row must get a fresh id, got %d", id)
	}
	if name := rowString(got, "name"); name != "Fresh" {
		t.Fatalf("name = %q, want Fresh", name)
	}
	if ports := jsonList(rowString(got, "port_json")); len(ports) != 0 {
		t.Fatalf("port_json was preserved from another row: %v", ports)
	}
	if spoof := rowString(got, "tls_spoof"); spoof != "" {
		t.Fatalf("tls_spoof was preserved from another row: %q", spoof)
	}
}

func TestDeleteGlobalRuleRemovesById(t *testing.T) {
	withRouteStore(t)

	if _, err := callJSON(t, handleSaveGlobalRules, `{"rules":[
		{"id":1,"name":"First"},{"id":2,"name":"Second"},{"id":3,"name":"Third"}
	]}`); err != nil {
		t.Fatalf("save: %v", err)
	}
	if _, err := callJSON(t, handleDeleteGlobalRule, `{"id":2}`); err != nil {
		t.Fatalf("delete: %v", err)
	}

	got, err := callJSON(t, handleGetGlobalRules, "")
	if err != nil {
		t.Fatalf("get: %v", err)
	}
	wire := got.(map[string]any)["rules"].([]any)
	if len(wire) != 2 {
		t.Fatalf("want two survivors, got %d", len(wire))
	}
	for _, entry := range wire {
		id := entry.(map[string]any)["id"]
		if id == int64(2) {
			t.Fatal("the deleted id is still in the table")
		}
	}
	if stored := storedGlobalRules(t); len(stored) != 2 {
		t.Fatalf("want two stored survivors, got %d", len(stored))
	}

	// Deleting an absent id is a no-op, not a rewrite that disturbs the table.
	if _, err := callJSON(t, handleDeleteGlobalRule, `{"id":404}`); err != nil {
		t.Fatalf("delete of an unknown id: %v", err)
	}
	if stored := storedGlobalRules(t); len(stored) != 2 {
		t.Fatalf("a no-op delete changed the table: %d", len(stored))
	}
}

// The backup restore's payload is the container's row shape, not the editor's.
// The container carries the stored document rows verbatim (Dart's
// `_readGlobalRouteRows` reads `readTable`), so every `*_json` column arrives as
// the JSON text the document already holds instead of an array. Restoring must
// land those rows as they are: encoding the text a second time makes `jsonList`
// answer an empty list, which silently drops every domain / ip / port / rule-set
// condition — and a rule whose only condition was a rule set then builds as a
// match-all.
func TestRestoreGlobalRulesKeepsStoredColumnText(t *testing.T) {
	withRouteStore(t)

	if _, err := callJSON(t, handleRestoreGlobalRules, `{"rules":[
		{"rule_id":1,"rule_order":0,"name":"CN","type":0,"action":"route",
		 "outbound_id":-2,"domain_json":"[\"example.com\"]",
		 "rule_set_json":"[\"geoip-cn\"]","port_json":"[\"80\"]","invert":0}
	]}`); err != nil {
		t.Fatalf("restore: %v", err)
	}

	got, err := callJSON(t, handleGetGlobalRules, "")
	if err != nil {
		t.Fatalf("get: %v", err)
	}
	wire := got.(map[string]any)["rules"].([]any)
	if len(wire) != 1 {
		t.Fatalf("want one restored rule, got %d", len(wire))
	}
	rule := wire[0].(map[string]any)
	if domains := rule["domain_json"].([]any); len(domains) != 1 || domains[0] != "example.com" {
		t.Fatalf("domain_json = %v, want [example.com]", rule["domain_json"])
	}
	if sets := rule["rule_set_json"].([]any); len(sets) != 1 || sets[0] != "geoip-cn" {
		t.Fatalf("rule_set_json = %v, want [geoip-cn]", rule["rule_set_json"])
	}
	if ports := rule["port_json"].([]any); len(ports) != 1 || ports[0] != "80" {
		t.Fatalf("port_json = %v, want [80]", rule["port_json"])
	}
}

// A legacy caller still sends profileId; the collapsed reader ignores it.
func TestGetGlobalRulesIgnoresProfileId(t *testing.T) {
	withRouteStore(t)
	if _, err := callJSON(t, handleSaveGlobalRules, `{"rules":[{"id":1,"name":"Only"}]}`); err != nil {
		t.Fatalf("save: %v", err)
	}
	first, err := callJSON(t, handleGetGlobalRules, "")
	if err != nil {
		t.Fatalf("get: %v", err)
	}
	second, err := callJSON(t, handleGetGlobalRules, `{"profileId":42,"ids":[1]}`)
	if err != nil {
		t.Fatalf("get with legacy payload: %v", err)
	}
	firstJSON, _ := json.Marshal(first)
	secondJSON, _ := json.Marshal(second)
	if string(firstJSON) != string(secondJSON) {
		t.Fatalf("a stale profileId changed the answer:\n%s\n%s", firstJSON, secondJSON)
	}
}

// --- revision + incremental patch --------------------------------------------

// The envelope carries a version and the digest of the stored rows. A legacy
// caller only reads `rules`; both shapes must coexist in the same answer.
func TestGetGlobalRulesEnvelopeShape(t *testing.T) {
	withRouteStore(t)
	if _, err := callJSON(t, handleSaveGlobalRules, `{"rules":[
		{"id":1,"name":"One"},{"id":2,"name":"Two"}
	]}`); err != nil {
		t.Fatalf("save: %v", err)
	}
	got, err := callJSON(t, handleGetGlobalRules, "")
	if err != nil {
		t.Fatalf("get: %v", err)
	}
	reply := got.(map[string]any)
	if _, ok := reply["rules"].([]any); !ok {
		t.Fatalf("rules must stay an array for legacy callers: %#v", reply["rules"])
	}
	if reply["version"] != uint64(1) {
		t.Fatalf("version = %#v, want 1 after one save", reply["version"])
	}
	etag, ok := reply["etag"].(string)
	if !ok || len(etag) != 64 {
		t.Fatalf("etag must be a 64-char sha256 hex string, got %#v", reply["etag"])
	}
	// Same rows at a different revision: the etag identifies content, not the
	// counter, so a client can tell "my rules are still current".
	second, _ := callJSON(t, handleGetGlobalRules, "")
	if second.(map[string]any)["etag"] != etag {
		t.Fatal("etag must be stable across identical reads")
	}
}

// A version 1 document (revision 0 implicit) must keep working; the first write
// through any handler upgrades it to version 2 and revision 1.
func TestLegacyV1DocumentAcceptsFirstWrite(t *testing.T) {
	withRouteStore(t)
	dir, err := documentsDir()
	if err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, globalRulesDoc+".json"), []byte(
		`{"version":1,"name":"global_route_rules","rows":[{"id":9,"name":"Legacy","rule_order":0}]}`),
		0o644); err != nil {
		t.Fatal(err)
	}
	before, err := callJSON(t, handleGetGlobalRules, "")
	if err != nil {
		t.Fatalf("get v1: %v", err)
	}
	if before.(map[string]any)["version"] != uint64(0) {
		t.Fatalf("a v1 file must answer revision 0: %#v", before.(map[string]any)["version"])
	}
	patch, err := callJSON(t, handleSaveGlobalRulesPatch, `{
		"baseVersion":0,"added":[{"name":"New","type":"custom","action":"route","outbound_id":-2}],
		"order":[9,10]
	}`)
	if err != nil {
		t.Fatalf("patch on a v1 document: %v", err)
	}
	if patch.(map[string]any)["version"] != uint64(1) {
		t.Fatalf("first write must bump 0 -> 1: %#v", patch)
	}
	stored := storedGlobalRules(t)
	if len(stored) != 2 || rowString(stored[0], "name") != "Legacy" {
		t.Fatalf("v1 row was lost: %#v", stored)
	}
	raw, err := os.ReadFile(filepath.Join(dir, globalRulesDoc+".json"))
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(raw), `"version":2`) {
		t.Fatalf("write must upgrade the schema to version 2: %s", raw)
	}
}

// Every write path increments the revision exactly once. A no-op delete is not
// a write and leaves it alone.
func TestRevisionMonotonicAcrossWrites(t *testing.T) {
	withRouteStore(t)
	if _, err := callJSON(t, handleSaveGlobalRules, `{"rules":[{"id":1,"name":"One"},{"id":2,"name":"Two"}]}`); err != nil {
		t.Fatal(err)
	}
	if got := storedRevision(t); got != 1 {
		t.Fatalf("save revision = %d, want 1", got)
	}
	if _, err := callJSON(t, handleDeleteGlobalRule, `{"id":2}`); err != nil {
		t.Fatal(err)
	}
	if got := storedRevision(t); got != 2 {
		t.Fatalf("delete revision = %d, want 2", got)
	}
	if _, err := callJSON(t, handleDeleteGlobalRule, `{"id":404}`); err != nil {
		t.Fatal(err)
	}
	if got := storedRevision(t); got != 2 {
		t.Fatalf("a no-op delete must not bump the revision, got %d", got)
	}
	if _, err := callJSON(t, handleSaveGlobalRulesPatch, `{"baseVersion":2,"updated":[{"id":1,"name":"Renamed"}]}`); err != nil {
		t.Fatalf("patch: %v", err)
	}
	if got := storedRevision(t); got != 3 {
		t.Fatalf("patch revision = %d, want 3", got)
	}
}

// One patch applies adds, updates, deletes and an explicit order atomically.
// Shorthand list names must normalise on every patch-created row, exactly as in
// the whole-table save (a short name stored verbatim builds as a match-all).
func TestPatchAddsUpdatesDeletesAndOrders(t *testing.T) {
	withRouteStore(t)
	if _, err := callJSON(t, handleSaveGlobalRules, `{"rules":[
		{"id":1,"name":"Keep","port":["80"]},
		{"id":2,"name":"Gone"},
		{"id":3,"name":"Move"}
	]}`); err != nil {
		t.Fatalf("seed: %v", err)
	}
	answer, err := callJSON(t, handleSaveGlobalRulesPatch, `{
		"baseVersion":1,
		"added":[{"name":"Fresh","type":"custom","action":"route","outbound_id":-2,"rule_set":["geoip-cn"]}],
		"updated":[{"id":1,"name":"Kept","port":["443"]}],
		"deleted":[2],
		"order":[3,1,4]
	}`)
	if err != nil {
		t.Fatalf("patch: %v", err)
	}
	counts := answer.(map[string]any)
	if counts["added"] != 1 || counts["updated"] != 1 || counts["deleted"] != 1 {
		t.Fatalf("patch counts = %#v", counts)
	}
	stored := storedGlobalRules(t)
	if len(stored) != 3 {
		t.Fatalf("want three survivors, got %d", len(stored))
	}
	names := make([]string, 0, 3)
	for _, rule := range stored {
		names = append(names, rowString(rule, "name"))
	}
	if strings.Join(names, ",") != "Move,Kept,Fresh" {
		t.Fatalf("explicit order was not preserved: %v", names)
	}
	if ids := []int64{rowInt64(stored[0], "id"), rowInt64(stored[1], "id"), rowInt64(stored[2], "id")}; ids[0] != 3 || ids[1] != 1 || ids[2] != 4 {
		t.Fatalf("ids/order = %v, want [3 1 4]", ids)
	}
	// The updated row keeps unspecified columns but the new port wins.
	if ports := jsonList(rowString(stored[1], "port_json")); len(ports) != 1 || ports[0] != "443" {
		t.Fatalf("updated ports = %v", ports)
	}
	// The added row's short list name landed in its column, not verbatim.
	if sets := jsonList(rowString(stored[2], "rule_set_json")); len(sets) != 1 || sets[0] != "geoip-cn" {
		t.Fatalf("rule_set_json = %v", stored[2]["rule_set_json"])
	}
	if _, verbatim := stored[2]["rule_set"]; verbatim {
		t.Fatal("rule_set was stored verbatim in a patch-added row")
	}
}

// A patch without `order` keeps the surviving display order and appends adds.
func TestPatchWithoutOrderAppends(t *testing.T) {
	withRouteStore(t)
	if _, err := callJSON(t, handleSaveGlobalRules, `{"rules":[
		{"id":1,"name":"First"},{"id":2,"name":"Second"}]}`); err != nil {
		t.Fatal(err)
	}
	if _, err := callJSON(t, handleSaveGlobalRulesPatch, `{
		"baseVersion":1,"added":[{"name":"Third"}],"deleted":[1]
	}`); err != nil {
		t.Fatalf("patch: %v", err)
	}
	stored := storedGlobalRules(t)
	if len(stored) != 2 || rowString(stored[0], "name") != "Second" ||
		rowString(stored[1], "name") != "Third" {
		t.Fatalf("unexpected order: %#v", stored)
	}
	if got := rowInt(stored[1], "rule_order"); got != 1 {
		t.Fatalf("rule_order = %d, want 1", got)
	}
}

// A client cannot know the id Go assigns to a row it adds, so `order` accepts
// 0 placeholders resolved left-to-right to the freshly allocated ids. This
// lets an edit both add a row and place it mid-list in one patch.
func TestPatchOrderResolvesAddedPlaceholders(t *testing.T) {
	withRouteStore(t)
	if _, err := callJSON(t, handleSaveGlobalRules, `{"rules":[
		{"id":1,"name":"First"},{"id":2,"name":"Last"}]}`); err != nil {
		t.Fatal(err)
	}
	if _, err := callJSON(t, handleSaveGlobalRulesPatch, `{
		"baseVersion":1,
		"added":[{"name":"Middle"},{"name":"End"}],
		"order":[1,0,2,0]
	}`); err != nil {
		t.Fatalf("patch: %v", err)
	}
	stored := storedGlobalRules(t)
	names := make([]string, 0, len(stored))
	for _, rule := range stored {
		names = append(names, rowString(rule, "name"))
	}
	if strings.Join(names, ",") != "First,Middle,Last,End" {
		t.Fatalf("placeholder order = %v", names)
	}
}

// The stale refusal is typed and self-describing: the client learns the
// current version + etag and is told to reload, with no silent merge.
func TestPatchRefusesStaleBase(t *testing.T) {
	withRouteStore(t)
	if _, err := callJSON(t, handleSaveGlobalRules, `{"rules":[{"id":1,"name":"One"}]}`); err != nil {
		t.Fatal(err)
	}
	if _, err := callJSON(t, handleDeleteGlobalRule, `{"id":1}`); err != nil {
		t.Fatal(err)
	}
	_, err := callJSON(t, handleSaveGlobalRulesPatch, `{
		"baseVersion":1,"added":[{"name":"Should not land"}]
	}`)
	if err == nil {
		t.Fatal("a patch on version 1 must be refused at current version 2")
	}
	stale, ok := staleRulesFrom(err)
	if !ok {
		t.Fatalf("error is not typed: %T: %v", err, err)
	}
	if stale.baseVersion != 1 || stale.current != 2 {
		t.Fatalf("stale base/current = %d/%d, want 1/2", stale.baseVersion, stale.current)
	}
	payload := stale.payload()
	if payload["version"] != uint64(2) || payload["kind"] != "stale" {
		t.Fatalf("stale payload = %#v", payload)
	}
	if got := storedRevision(t); got != 2 {
		t.Fatalf("a refused patch must not write, revision = %d", got)
	}
	if stored := storedGlobalRules(t); len(stored) != 0 {
		t.Fatalf("a refused patch changed the table: %#v", stored)
	}
	// The error text alone carries enough for a caller that only renders it.
	if !strings.Contains(err.Error(), "baseVersion=1") ||
		!strings.Contains(err.Error(), "current=2") {
		t.Fatalf("stale error text is not self-describing: %s", err)
	}
}

// The typed payload must survive RunAction's string boundary so a Kotlin client
// can read the current version without parsing a human sentence.
func TestRunActionStalePatchCarriesVersion(t *testing.T) {
	withRouteStore(t)
	if _, err := callJSON(t, handleSaveGlobalRules, `{"rules":[{"id":1,"name":"One"}]}`); err != nil {
		t.Fatal(err)
	}
	answer := RunAction(`{"id":"stale","method":"saveGlobalRulesPatch",` +
		`"data":{"baseVersion":0,"added":[{"name":"Nope"}]}}`)
	decoded := ActionResult{}
	if err := json.Unmarshal([]byte(answer), &decoded); err != nil {
		t.Fatalf("the answer must be JSON: %v (%s)", err, answer)
	}
	if decoded.Code == actionCodeSuccess {
		t.Fatalf("stale patch must be refused: %s", answer)
	}
	// RunAction carries the typed refusal as a JSON object on the wire: the
	// client can read version/etag without parsing a human sentence.
	payload, ok := decoded.Data.(map[string]any)
	if !ok {
		t.Fatalf("RunAction lost the typed stale payload: %#v (%T)", decoded.Data, decoded.Data)
	}
	if payload["version"] != float64(1) || payload["kind"] != "stale" {
		t.Fatalf("stale payload = %#v, want version 1 / kind stale", payload)
	}
	message, _ := payload["error"].(string)
	if !strings.Contains(message, "baseVersion=0") || !strings.Contains(message, "current=1") {
		t.Fatalf("stale payload error text is not self-describing: %s", message)
	}
	if got := storedRevision(t); got != 1 {
		t.Fatalf("a refused patch must not write, revision = %d", got)
	}
}

// The patch path must use the same normalisation as the whole-table save: an
// updated row's unspecified columns survive, and a shorthand condition on the
// update lands in its column rather than wiping its neighbours.
func TestPatchUpdatePreservesUnspecifiedColumns(t *testing.T) {
	withRouteStore(t)
	if _, err := callJSON(t, handleSaveGlobalRules, `{"rules":[
		{"id":1,"name":"Full","port":["80"],"tls_spoof":"google","domain":["a.test"]}
	]}`); err != nil {
		t.Fatal(err)
	}
	if _, err := callJSON(t, handleSaveGlobalRulesPatch, `{
		"baseVersion":1,"updated":[{"id":1,"name":"Renamed","domain_suffix":["b.test"]}]
	}`); err != nil {
		t.Fatalf("patch: %v", err)
	}
	stored := storedGlobalRules(t)
	row := stored[0]
	if rowString(row, "name") != "Renamed" || rowString(row, "tls_spoof") != "google" {
		t.Fatalf("preserved columns were lost: %#v", row)
	}
	if ports := jsonList(rowString(row, "port_json")); len(ports) != 1 || ports[0] != "80" {
		t.Fatalf("port_json = %v", ports)
	}
	if domains := jsonList(rowString(row, "domain_json")); len(domains) != 1 || domains[0] != "a.test" {
		t.Fatalf("domain_json = %v", domains)
	}
	if suffixes := jsonList(rowString(row, "domain_suffix_json")); len(suffixes) != 1 || suffixes[0] != "b.test" {
		t.Fatalf("domain_suffix_json = %v", suffixes)
	}
}

// --- the Kotlin entry point --------------------------------------------------

// RunAction is the gobind face Kotlin calls when it has nowhere to post a
// message-port reply. The global rules are kernel-owned, so Kotlin writes them
// through the action bus; a wrong code or a lost payload here shows up as a
// silently failed update on the device.
func TestRunActionAnswersAnEncodedResult(t *testing.T) {
	withRouteStore(t)

	answer := RunAction(`{"id":"kt-1","method":"saveGlobalRules","data":{"rules":[{"id":1,"name":"From Kotlin"}]}}`)
	decoded := ActionResult{}
	if err := json.Unmarshal([]byte(answer), &decoded); err != nil {
		t.Fatalf("the answer must be JSON: %v (%s)", err, answer)
	}
	if decoded.Code != actionCodeSuccess {
		t.Fatalf("save through RunAction failed: code=%d data=%v", decoded.Code, decoded.Data)
	}
	if decoded.Id != "kt-1" || decoded.Method != saveGlobalRulesMethod {
		t.Fatalf("the answer must echo the request: %+v", decoded)
	}
	rules := storedGlobalRules(t)
	if len(rules) != 1 || rowString(rules[0], "name") != "From Kotlin" {
		t.Fatalf("RunAction did not persist the rule: %v", rules)
	}
}

func TestRunActionReportsFailuresAsCodes(t *testing.T) {
	withRouteStore(t)
	for _, action := range []string{
		`{"id":"a","method":"nosuchMethod"}`,
		`{"id":"b","method":"saveGlobalRules","data":{"rules":"not an array"}}`,
		`not json at all`,
	} {
		decoded := ActionResult{}
		if err := json.Unmarshal([]byte(RunAction(action)), &decoded); err != nil {
			t.Fatalf("a failure must still answer JSON: %v", err)
		}
		if decoded.Code == actionCodeSuccess {
			t.Fatalf("%s must fail, got code 0", action)
		}
	}
}

// --- rule columns ------------------------------------------------------------

// A list condition sent under its short name must land in its `_json` column.
//
// Only the columns are read back (Kotlin's RouteJsonStore, the config generator), so a short
// name outside the five the routing screen aliased used to be stored verbatim: the rule then
// built as a match-all, which is the routing loss this pins.
func TestRuleRowFromWireNormalisesEveryListColumn(t *testing.T) {
	for _, key := range []string{"rule_set", "domain_keyword", "port", "sniffers", "inbound"} {
		stored := ruleRowFromWire(0, map[string]any{key: []any{"v1"}}, nil)
		if _, verbatim := stored[key]; verbatim {
			t.Fatalf("%s must not be stored verbatim", key)
		}
		if got := jsonList(rowString(stored, key+"_json")); len(got) != 1 || got[0] != "v1" {
			t.Fatalf("%s: want %s_json=[v1], got %v", key, key, got)
		}
	}
	// The five aliases keep landing in the column they always did.
	stored := ruleRowFromWire(0, map[string]any{"domain": []any{"example.com"}}, nil)
	if got := jsonList(rowString(stored, "domain_json")); len(got) != 1 || got[0] != "example.com" {
		t.Fatalf("domain: want domain_json=[example.com], got %v", got)
	}
}

// The stored row read back through the wire carries the value under the column name, which is
// what the rule list renders and what an editor round trip re-reads.
func TestWireRulesEchoesANormalisedShorthand(t *testing.T) {
	stored := ruleRowFromWire(0, map[string]any{"rule_set": []any{"geoip-cn"}}, nil)
	wire := wireRules([]row{stored})[0].(map[string]any)
	got, ok := wire["rule_set_json"].([]any)
	if !ok || len(got) != 1 || got[0] != "geoip-cn" {
		t.Fatalf("want rule_set_json=[geoip-cn], got %#v", wire["rule_set_json"])
	}
	if _, verbatim := wire["rule_set"]; verbatim {
		t.Fatal("wireRules aliases only five conditions; rule_set must not be one")
	}
}

// End to end through the handler the routing screen and the import path both call.
func TestSaveGlobalRulesStoresShorthandConditions(t *testing.T) {
	withRouteStore(t)
	if _, err := callJSON(t, handleSaveGlobalRules, `{"rules":[
		{"id":1,"name":"CN","type":"custom","action":"route","outbound_id":-2,
		 "rule_set":["geoip-cn","geosite-cn"],"domain_keyword":["baidu"]}
	]}`); err != nil {
		t.Fatalf("save rules: %v", err)
	}
	rules := storedGlobalRules(t)
	if len(rules) != 1 {
		t.Fatalf("want one rule, got %d", len(rules))
	}
	if got := jsonList(rowString(rules[0], "rule_set_json")); len(got) != 2 || got[0] != "geoip-cn" {
		t.Fatalf("rule_set_json: want [geoip-cn geosite-cn], got %v", got)
	}
	if got := jsonList(rowString(rules[0], "domain_keyword_json")); len(got) != 1 || got[0] != "baidu" {
		t.Fatalf("domain_keyword_json: want [baidu], got %v", got)
	}
	for _, key := range []string{"rule_set", "domain_keyword"} {
		if _, verbatim := rules[0][key]; verbatim {
			t.Fatalf("%s must not be stored verbatim", key)
		}
	}
}

// --- the backup restore path --------------------------------------------------

// The backup restore's whole-set replace goes through handleRestoreGlobalRules
// now, so a restore obeys every invariant the editor path enforces: rows are
// normalised through ruleRowFromWire, ids are re-allocated when the payload
// omits or duplicates them, the revision moves forward, and a null rules
// pointer leaves the live document untouched.
func TestRestoreGlobalRulesReplacesAndNormalises(t *testing.T) {
	withRouteStore(t)

	// Seed the live table so the replace has something to overwrite and a
	// revision to move past.
	if _, err := callJSON(t, handleSaveGlobalRules, `{"rules":[
		{"id":1,"name":"Old","type":"custom","action":"route","outbound_id":-2}
	]}`); err != nil {
		t.Fatalf("seed save: %v", err)
	}
	before := storedRevision(t)

	saved, err := callJSON(t, handleRestoreGlobalRules, `{"rules":[
		{"id":7,"name":"CN","type":"custom","action":"route","outbound_id":-2,
		 "domain":["example.com"],"rule_set":["geoip-cn"]},
		{"name":"No id","type":"simple_address_block","action":"reject",
		 "domain_suffix":["ads.example"]},
		{"id":7,"name":"Duplicate","type":"custom","action":"route"}
	]}`)
	if err != nil {
		t.Fatalf("restore: %v", err)
	}
	wire := saved.(map[string]any)["rules"].([]any)
	if len(wire) != 3 {
		t.Fatalf("want three rules in the reply, got %d", len(wire))
	}
	first := wire[0].(map[string]any)
	if first["id"] != int64(7) || first["name"] != "CN" {
		t.Fatalf("explicit id lost: %#v", first)
	}
	if got := first["domain_json"].([]any); len(got) != 1 || got[0] != "example.com" {
		t.Fatalf("domain_json: %v", first["domain_json"])
	}
	if got := jsonList(rowString(storedGlobalRules(t)[0], "rule_set_json")); len(got) != 1 || got[0] != "geoip-cn" {
		t.Fatalf("short rule_set name must land in its column, got %v", got)
	}
	if _, verbatim := storedGlobalRules(t)[0]["rule_set"]; verbatim {
		t.Fatal("rule_set must not be stored verbatim")
	}
	if storedRevision(t) != before+1 {
		t.Fatalf("revision = %d, want %d (restore must bump past the current value)", storedRevision(t), before+1)
	}

	// The stale-patch guard sees the restore: an editor snapshot taken before
	// the restore is refused rather than silently overwriting the restored rows.
	_, err = callJSON(t, handleSaveGlobalRulesPatch,
		`{"baseVersion":`+strconv.FormatUint(before, 10)+`,
		  "updated":[{"id":7,"name":"Sneaky"}]}`)
	if err == nil {
		t.Fatal("a patch based on the pre-restore revision was accepted")
	}
	if _, ok := staleRulesFrom(err); !ok {
		t.Fatalf("want a typed stale refusal, got %v", err)
	}
}

// A container that predates the global route table answers no rows: the live
// document survives untouched and the revision does not move.
func TestRestoreGlobalRulesNullIsANoop(t *testing.T) {
	withRouteStore(t)

	if _, err := callJSON(t, handleSaveGlobalRules, `{"rules":[
		{"id":1,"name":"Keep","type":"custom","action":"route"}
	]}`); err != nil {
		t.Fatalf("seed save: %v", err)
	}
	revision := storedRevision(t)

	reply, err := callJSON(t, handleRestoreGlobalRules, `{}`)
	if err != nil {
		t.Fatalf("restore null: %v", err)
	}
	if reply != nil {
		t.Fatalf("a no-op answers nothing, got %#v", reply)
	}
	if storedRevision(t) != revision {
		t.Fatalf("revision moved on a null restore: %d -> %d", revision, storedRevision(t))
	}
	if rules := storedGlobalRules(t); len(rules) != 1 || rowString(rules[0], "name") != "Keep" {
		t.Fatalf("the live table was overwritten: %v", rules)
	}
}

// An empty array genuinely means "no rules": the document is replaced.
func TestRestoreGlobalRulesEmptyReplacesTheTable(t *testing.T) {
	withRouteStore(t)

	if _, err := callJSON(t, handleSaveGlobalRules, `{"rules":[
		{"id":1,"name":"Gone","type":"custom","action":"route"}
	]}`); err != nil {
		t.Fatalf("seed save: %v", err)
	}

	if _, err := callJSON(t, handleRestoreGlobalRules, `{"rules":[]}`); err != nil {
		t.Fatalf("restore empty: %v", err)
	}
	if rules := storedGlobalRules(t); len(rules) != 0 {
		t.Fatalf("want an empty table, got %v", rules)
	}
}

// --- the settings-table contract ---------------------------------------------

// settingsSQL is an SQL statement against the host's `settings` table. It is
// matched inside the concatenated string literals of a file (see stringLiterals),
// never across two unrelated literals, and the gap is bounded so a SELECT far
// above a table name cannot pair with it.
var settingsSQL = regexp.MustCompile(`(?i)\b(select|insert|replace|update|delete)\b[^\x00]{0,400}?\bsettings\b`)

// settingsKey is the row the routing selection used to write from Go. It only
// has to appear inside a literal to be real SQL: an identifier of that name
// would be snake_case in a camelCase codebase.
var settingsKey = regexp.MustCompile(`current_route_id`)

// stringLiterals returns every string literal in a Go file, with comments and
// all other code elided. Literals joined by `+` (the usual way a long SQL
// statement is spelled) are concatenated too, so a statement split across lines
// or into a table name of its own still reads as one; `\x00` separates literals
// that are not concatenated, which is what bounds [settingsSQL]'s gap.
//
// Scanning literals rather than the file is what keeps a doc comment that names
// the table (all of them do now) from tripping the test, and what keeps Go code
// like `delete(rule, "disabled")` from pairing with a table name much later.
func stringLiterals(src string) string {
	var (
		out  strings.Builder
		gap  strings.Builder // the code since the previous literal ended
		seen bool
		i    int
	)
	flushGap := func() {
		if !seen {
			gap.Reset()
			return
		}
		// Only a `+` chain continues the same statement: anything else (a comma
		// in a composite literal, a new statement) is a different string.
		if strings.Trim(gap.String(), " \t\r\n+") != "" {
			out.WriteByte(0)
		}
		gap.Reset()
	}
	for i < len(src) {
		switch c := src[i]; c {
		case '/':
			if i+1 < len(src) && src[i+1] == '/' {
				for i < len(src) && src[i] != '\n' {
					i++
				}
				gap.WriteByte('\n')
				continue
			}
			if i+1 < len(src) && src[i+1] == '*' {
				end := strings.Index(src[i+2:], "*/")
				if end < 0 {
					i = len(src)
					continue
				}
				i += 2 + end + 2
				gap.WriteByte('\n')
				continue
			}
			gap.WriteByte(c)
			i++
		case '"', '\'':
			quote := c
			flushGap()
			seen = true
			i++
			for i < len(src) {
				if src[i] == '\\' && i+1 < len(src) {
					out.WriteByte(src[i])
					i++
					out.WriteByte(src[i])
					i++
					continue
				}
				if src[i] == quote {
					i++
					break
				}
				out.WriteByte(src[i])
				i++
			}
		case '`':
			flushGap()
			seen = true
			i++
			for i < len(src) && src[i] != '`' {
				out.WriteByte(src[i])
				i++
			}
			i++
		default:
			gap.WriteByte(c)
			i++
		}
	}
	return out.String()
}

// TestStringLiteralsKeepsStatementsWhole pins the scan's two properties: a
// statement split into concatenated literals reads as one, and a literal in one
// statement cannot pair with a name in the next.
func TestStringLiteralsKeepsStatementsWhole(t *testing.T) {
	joined := stringLiterals("const q = \"INSERT OR REPLACE INTO `set\" +\n\t\"tings` (`key`, `value\")")
	if !settingsSQL.MatchString(joined) {
		t.Fatalf("a concatenated statement must read as one, got %q", joined)
	}
	split := stringLiterals("delete(rule, \"disabled\")\nconst other = \"settings\"")
	if settingsSQL.MatchString(split) {
		t.Fatalf("unrelated literals must not pair, got %q", split)
	}
	commented := stringLiterals("// SELECT `value` FROM `settings` WHERE `key` = 'x'\nconst v = 1")
	if settingsSQL.MatchString(commented) {
		t.Fatalf("a comment must not count as SQL, got %q", commented)
	}
	// A statement spelled inside a comment must still be caught when it is really
	// code, so the helper must not have eaten the literal that follows.
	if got := stringLiterals("const a = 1 // hint\nconst b = \"current_route_id\""); !settingsKey.MatchString(got) {
		t.Fatalf("a literal after a comment must survive, got %q", got)
	}
}

// TestNoGoFileWritesTheSettingsTable is the regression guard for SQLite error
// 522: Go must never open its own connection against `sager_net.db` to touch
// `settings`.
//
// Room is the only writer of that table, and the framework connection reads it
// (VpnService calls SettingsStore.getBoolean on start). A per-call foreign
// connection close can checkpoint and truncate the shared WAL file while that
// reader is mid-page, which surfaced as SQLITE_IOERR_SHORT_READ (522) in
// `SettingsStore.getBoolean` right after a route selection. The fix removed the
// one `INSERT OR REPLACE INTO settings` this package had; this test keeps it
// gone — a reintroduction is otherwise invisible until a device crashes.
func TestNoGoFileWritesTheSettingsTable(t *testing.T) {
	entries, err := os.ReadDir(".")
	if err != nil {
		t.Fatalf("read the package directory: %v", err)
	}
	scanned := 0
	for _, entry := range entries {
		name := entry.Name()
		if entry.IsDir() || !strings.HasSuffix(name, ".go") || strings.HasSuffix(name, "_test.go") {
			continue
		}
		raw, err := os.ReadFile(name)
		if err != nil {
			t.Fatalf("read %s: %v", name, err)
		}
		scanned++
		literals := stringLiterals(string(raw))
		if match := settingsSQL.FindString(literals); match != "" {
			t.Errorf("%s performs SQL against the settings table: %q", name, strings.TrimSpace(match))
		}
		if settingsKey.MatchString(literals) {
			t.Errorf("%s names the settings.current_route_id row in SQL; the host writes it", name)
		}
	}
	if scanned == 0 {
		t.Fatal("the scan found no Go files; it is looking in the wrong directory")
	}
}
