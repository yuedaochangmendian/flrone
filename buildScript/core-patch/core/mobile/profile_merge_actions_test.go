// The profileMerge action's tests (profile_merge_actions.go).
//
// The merge core is pure over resolved documents, so most cases drive
// profileMergeRows through a profiles document built in memory; the handler
// path gets one end-to-end case over a written profiles.json, because the
// read is the only I/O the action does and it must stay wired to the same
// document every other profile consumer reads.
package mobile

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// fullConfigDocument wraps one whole-config text the way a stored custom row
// does: the document lives in the `config` member as JSON text.
func fullConfigDocument(config string) string {
	return `{"config":` + quoteGoJSON(config) + `,"name":"","subtype":"fullconfig","type":"custom"}`
}

// quoteGoJSON encodes text as one canonical JSON string literal.
func quoteGoJSON(text string) string {
	encoded, err := MarshalCanonicalJSON(text)
	if err != nil {
		panic(err)
	}
	return string(encoded)
}

// mergeFullConfigs builds a profiles document of `custom`/`fullconfig` rows
// and merges them in order, ids 1..n.
func mergeFullConfigs(t *testing.T, configs ...string) profileMergeResult {
	t.Helper()
	rows := make([]row, 0, len(configs))
	ids := make([]int64, 0, len(configs))
	for index, config := range configs {
		// Some cases hand in a raw full config, others an already wrapped
		// stored custom row (they were written before this helper existed).
		// Accept both shapes so the merge logic is what the test exercises.
		stored := fullConfigDocument(config)
		if object, ok := configDecodeJSONObject(config); ok && configJSONString(object, "subtype") != "" {
			stored = config
		}
		rows = append(rows, row{
			"id":            int64(index + 1),
			"type":          "custom",
			"outbound_json": stored,
		})
		ids = append(ids, int64(index+1))
	}
	return mergeDocumentRows(t, rows, ids)
}

func mergeDocumentRows(t *testing.T, rows []row, ids []int64) profileMergeResult {
	t.Helper()
	result := profileMergeRows(&profilesDocument{Profiles: rows}, ids)
	merged, ok := result.(profileMergeResult)
	if !ok {
		t.Fatalf("profileMergeRows answered %T, want profileMergeResult", result)
	}
	return merged
}

func TestProfileMergeTwoFullConfigs(t *testing.T) {
	first := fullConfigDocument(`{"inbounds":[{"type":"mixed","tag":"in","listen":"127.0.0.1","listen_port":2080}],
		"outbounds":[{"type":"direct","tag":"direct"}],
		"route":{"rules":[{"protocol":"dns","outbound":"dns-out"}],"rule_set":[{"tag":"geoip","type":"local","paths":["a.srs"]}]}}`)
	second := fullConfigDocument(`{"dns":{"servers":[{"tag":"remote","address":"1.1.1.1"}]},
		"outbounds":[{"type":"shadowsocks","tag":"proxy","server":"s","server_port":8388,"cipher":"aes-128-gcm","password":"p"}]}`)
	merged := mergeFullConfigs(t, first, second)
	if !merged.Supported {
		t.Fatalf("merge refused: %s", merged.Reason)
	}
	if merged.Outbounds != 2 || merged.Rules != 1 {
		t.Fatalf("counts: outbounds=%d rules=%d, want 2 and 1", merged.Outbounds, merged.Rules)
	}
	// The second profile declares dns and the first does not: the union takes it.
	for _, want := range []string{
		`"dns":{"servers":[{"address":"1.1.1.1","tag":"remote"}]}`,
		`"inbounds":[{"listen":"127.0.0.1","listen_port":2080,"tag":"in","type":"mixed"}]`,
		`{"cipher":"aes-128-gcm","password":"p","server":"s","server_port":8388,"tag":"proxy","type":"shadowsocks"}`,
		`"rules":[{"outbound":"dns-out","protocol":"dns"}]`,
		`"rule_set":[{"paths":["a.srs"],"tag":"geoip","type":"local"}]`,
	} {
		if !strings.Contains(merged.JSON, want) {
			t.Errorf("merged document misses %s\ngot: %s", want, merged.JSON)
		}
	}
	if len(merged.Warnings) != 0 {
		t.Errorf("unexpected warnings: %v", merged.Warnings)
	}
}

func TestProfileMergeTagCollisionRewritesReferences(t *testing.T) {
	first := fullConfigDocument(`{"outbounds":[
		{"type":"direct","tag":"direct"},
		{"type":"selector","tag":"proxy","outbounds":["direct"],"default":"direct"}]}`)
	second := fullConfigDocument(`{"outbounds":[{"type":"http","tag":"proxy","server":"h","server_port":8080}],
		"route":{"final":"proxy","rules":[{"inbound":["in"],"outbound":"proxy"}]}}`)
	merged := mergeFullConfigs(t, first, second)
	if !merged.Supported {
		t.Fatalf("merge refused: %s", merged.Reason)
	}
	// The second profile's "proxy" became "proxy-2", and every reference the
	// second profile made to it followed — the route rule, the route final and
	// the outbound's own tag. The first profile's selector still names
	// "direct" and its own "proxy" tag is untouched.
	for _, want := range []string{
		`{"default":"direct","outbounds":["direct"],"tag":"proxy","type":"selector"}`,
		`{"server":"h","server_port":8080,"tag":"proxy-2","type":"http"}`,
		`"final":"proxy-2"`,
		`{"inbound":["in"],"outbound":"proxy-2"}`,
	} {
		if !strings.Contains(merged.JSON, want) {
			t.Errorf("merged document misses %s\ngot: %s", want, merged.JSON)
		}
	}
	renames := 0
	for _, warning := range merged.Warnings {
		if strings.Contains(warning, `renamed to "proxy-2"`) {
			renames++
		}
	}
	if renames != 1 {
		t.Errorf("warnings = %v, want one proxy-2 rename", merged.Warnings)
	}
	if strings.Contains(merged.JSON, `"outbounds":["proxy-2"]`) {
		t.Errorf("the first profile's selector was rewritten: %s", merged.JSON)
	}
}

func TestProfileMergeTripleCollisionAndRulesDedupe(t *testing.T) {
	first := fullConfigDocument(`{"outbounds":[{"type":"direct","tag":"out"}],
		"route":{"rules":[{"protocol":"dns","outbound":"dns-out"}]}}`)
	second := fullConfigDocument(`{"outbounds":[{"type":"direct","tag":"out"}]}`)
	third := fullConfigDocument(`{"outbounds":[{"type":"direct","tag":"out"}],
		"route":{"rules":[{"protocol":"dns","outbound":"dns-out"},{"domain":["example.org"],"outbound":"out"}]}}`)
	merged := mergeFullConfigs(t, first, second, third)
	if !merged.Supported {
		t.Fatalf("merge refused: %s", merged.Reason)
	}
	for _, want := range []string{`"tag":"out"`, `"tag":"out-2"`, `"tag":"out-3"`} {
		if !strings.Contains(merged.JSON, want) {
			t.Errorf("merged document misses %s\ngot: %s", want, merged.JSON)
		}
	}
	// The identical dns rule appears in the first and third profile: one copy.
	// The third profile's second rule is new and its "out" reference follows
	// that profile's rename.
	if !strings.Contains(merged.JSON, `"rules":[{"outbound":"dns-out","protocol":"dns"},{"domain":["example.org"],"outbound":"out-3"}]`) {
		t.Errorf("rules were not merged and deduped: %s", merged.JSON)
	}
	if merged.Rules != 2 {
		t.Errorf("rules = %d, want 2", merged.Rules)
	}
}

func TestProfileMergeRuleSetDedupesByTag(t *testing.T) {
	first := fullConfigDocument(`{"outbounds":[{"type":"direct","tag":"direct"}],
		"route":{"rule_set":[{"tag":"geo","type":"local","paths":["a.srs"]}]}}`)
	second := fullConfigDocument(`{"outbounds":[{"type":"direct","tag":"direct-2"}],
		"route":{"rule_set":[{"tag":"geo","type":"local","paths":["a.srs"]},{"tag":"net","type":"local","paths":["b.srs"]}]}}`)
	merged := mergeFullConfigs(t, first, second)
	if !merged.Supported {
		t.Fatalf("merge refused: %s", merged.Reason)
	}
	if !strings.Contains(merged.JSON, `"rule_set":[{"paths":["a.srs"],"tag":"geo","type":"local"},{"paths":["b.srs"],"tag":"net","type":"local"}]`) {
		t.Errorf("rule sets were not deduped by tag: %s", merged.JSON)
	}
}

func TestProfileMergeRuleSetTagConflictWarns(t *testing.T) {
	first := fullConfigDocument(`{"outbounds":[{"type":"direct","tag":"direct"}],
		"route":{"rule_set":[{"tag":"geo","type":"local","paths":["a.srs"]}]}}`)
	second := fullConfigDocument(`{"outbounds":[{"type":"direct","tag":"direct-2"}],
		"route":{"rule_set":[{"tag":"geo","type":"local","paths":["b.srs"]}]}}`)
	merged := mergeFullConfigs(t, first, second)
	if !merged.Supported {
		t.Fatalf("merge refused: %s", merged.Reason)
	}
	if !strings.Contains(merged.JSON, `"paths":["a.srs"]`) || strings.Contains(merged.JSON, `"paths":["b.srs"]`) {
		t.Errorf("the first rule_set was not kept: %s", merged.JSON)
	}
	found := false
	for _, warning := range merged.Warnings {
		if strings.Contains(warning, "rule_set") && strings.Contains(warning, "differs") {
			found = true
		}
	}
	if !found {
		t.Errorf("warnings miss the conflicting rule_set: %v", merged.Warnings)
	}
}

func TestProfileMergePlainRowsAndCustomOutbound(t *testing.T) {
	rows := []row{
		// A plain node row: its outbound_json is the sing-box outbound itself.
		{"id": int64(1), "type": "socks", "outbound_json": `{"type":"socks","tag":"socks","server":"s","server_port":1080}`},
		// A custom outbound wrapper: the inner config member is the outbound,
		// and it carries no tag, so the merge synthesizes one from the row id.
		{"id": int64(2), "type": "custom",
			"outbound_json": `{"config":"{\"type\":\"http\",\"server\":\"h\",\"server_port\":80}","name":"Relay","subtype":"outbound","type":"custom"}`},
		// A full config donates the sections plain rows cannot.
		{"id": int64(3), "type": "custom", "outbound_json": fullConfigDocument(
			`{"inbounds":[{"type":"mixed","tag":"in","listen":"127.0.0.1","listen_port":2080}],
			  "outbounds":[{"type":"direct","tag":"direct"}]}`)},
	}
	merged := mergeDocumentRows(t, rows, []int64{1, 2, 3})
	if !merged.Supported {
		t.Fatalf("merge refused: %s", merged.Reason)
	}
	for _, want := range []string{
		`{"server":"s","server_port":1080,"tag":"socks","type":"socks"}`,
		`{"server":"h","server_port":80,"tag":"node-2","type":"http"}`,
		`{"tag":"direct","type":"direct"}`,
		`"inbounds":[{"listen":"127.0.0.1","listen_port":2080,"tag":"in","type":"mixed"}]`,
	} {
		if !strings.Contains(merged.JSON, want) {
			t.Errorf("merged document misses %s\ngot: %s", want, merged.JSON)
		}
	}
	if merged.Outbounds != 3 {
		t.Errorf("outbounds = %d, want 3", merged.Outbounds)
	}
}

func TestProfileMergeConflictingSectionsWarn(t *testing.T) {
	first := fullConfigDocument(`{"dns":{"servers":[{"tag":"a","address":"1.1.1.1"}]},
		"inbounds":[{"type":"mixed","tag":"in","listen":"127.0.0.1","listen_port":2080}],
		"outbounds":[{"type":"direct","tag":"direct"}]}`)
	second := fullConfigDocument(`{"dns":{"servers":[{"tag":"b","address":"8.8.8.8"}]},
		"inbounds":[{"type":"mixed","tag":"in","listen":"127.0.0.1","listen_port":7890}],
		"outbounds":[{"type":"direct","tag":"direct"}],
		"log":{"level":"warn"}}`)
	merged := mergeFullConfigs(t, first, second)
	if !merged.Supported {
		t.Fatalf("merge refused: %s", merged.Reason)
	}
	// dns and inbounds are kept from the first profile and the drops are named;
	// the log section only the second profile declares is unioned in.
	for _, want := range []string{
		`"dns":{"servers":[{"address":"1.1.1.1","tag":"a"}]}`,
		`"listen_port":2080`,
		`"log":{"level":"warn"}`,
	} {
		if !strings.Contains(merged.JSON, want) {
			t.Errorf("merged document misses %s\ngot: %s", want, merged.JSON)
		}
	}
	if strings.Contains(merged.JSON, "8.8.8.8") || strings.Contains(merged.JSON, "7890") {
		t.Errorf("the second profile's conflicting sections leaked in: %s", merged.JSON)
	}
	joined := strings.Join(merged.Warnings, "\n")
	for _, want := range []string{`top-level "dns" differs`, `top-level "inbounds" differs`} {
		if !strings.Contains(joined, want) {
			t.Errorf("warnings miss %q: %v", want, merged.Warnings)
		}
	}
}

func TestProfileMergeNoInboundsWarns(t *testing.T) {
	merged := mergeFullConfigs(t,
		`{"outbounds":[{"type":"direct","tag":"direct"}]}`,
		`{"outbounds":[{"type":"direct","tag":"direct-2"}]}`)
	if !merged.Supported {
		t.Fatalf("merge refused: %s", merged.Reason)
	}
	found := false
	for _, warning := range merged.Warnings {
		if strings.Contains(warning, "no profile declares inbounds") {
			found = true
		}
	}
	if !found {
		t.Errorf("warnings miss the inbound notice: %v", merged.Warnings)
	}
}

func TestProfileMergeBytePinsCanonicalOutput(t *testing.T) {
	config := `{"outbounds":[{"type":"direct","tag":"direct"}]}`
	merged := mergeFullConfigs(t, config, config)
	if !merged.Supported {
		t.Fatalf("merge refused: %s", merged.Reason)
	}
	// Key order is canonical and stable; two identical profiles keep one tag
	// and rename the other.
	want := `{"outbounds":[{"tag":"direct","type":"direct"},{"tag":"direct-2","type":"direct"}]}`
	if merged.JSON != want {
		t.Errorf("merged JSON =\n%s\nwant\n%s", merged.JSON, want)
	}
	// Two merges of the same input are identical bytes.
	again := mergeFullConfigs(t, config, config)
	if again.JSON != merged.JSON {
		t.Errorf("the merge is not deterministic:\n%s\n%s", merged.JSON, again.JSON)
	}
}

func TestProfileMergeRefusals(t *testing.T) {
	cases := []struct {
		name string
		ids  []int64
		want string
	}{
		{"no ids", nil, "at least two"},
		{"one id", []int64{1}, "at least two"},
		{"same id twice", []int64{1, 1}, "at least two"},
		{"unknown id", []int64{1, 99}, "unknown profile id 99"},
		{"empty stored document", []int64{1, 3}, "empty stored document"},
		{"non-object config", []int64{1, 4}, "full config is not a JSON object"},
		{"invalid wrapper JSON", []int64{1, 5}, "not a JSON object"},
		{"outbounds not an array", []int64{1, 6}, `"outbounds" is not an array`},
	}
	for _, testCase := range cases {
		t.Run(testCase.name, func(t *testing.T) {
			rows := []row{
				{"id": int64(1), "type": "custom", "outbound_json": fullConfigDocument(`{"outbounds":[]}`)},
				// An id the document does not carry, a row with no stored
				// document, a config member that is not an object, a wrapper
				// that is not JSON at all, and an outbounds member that is not
				// an array.
				{"id": int64(3), "type": "custom", "outbound_json": ""},
				{"id": int64(4), "type": "custom", "outbound_json": fullConfigDocument(`[1,2]`)},
				{"id": int64(5), "type": "custom", "outbound_json": "not json"},
				{"id": int64(6), "type": "custom", "outbound_json": fullConfigDocument(`{"outbounds":{}}`)},
			}
			merged := mergeDocumentRows(t, rows, testCase.ids)
			if merged.Supported {
				t.Fatalf("merge succeeded: %s", merged.JSON)
			}
			if !strings.Contains(merged.Reason, testCase.want) {
				t.Errorf("reason = %q, want it to contain %q", merged.Reason, testCase.want)
			}
		})
	}
}

func TestProfileMergeHandlerReadsProfilesDocument(t *testing.T) {
	restoreSetup(t)
	base := t.TempDir()
	if err := Setup(&SetupOptions{BasePath: base, WorkingPath: t.TempDir(), TempPath: t.TempDir()}); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(base, "documents"), 0o700); err != nil {
		t.Fatal(err)
	}
	// Before the document exists the read fails: an action error, not a
	// refusal, because the kernel could not answer at all.
	if reply := RunAction(`{"id":"t","method":"profileMerge","data":{"ids":[1,2]}}`); !strings.Contains(reply, `"code":-1`) {
		t.Errorf("a missing profiles document answered %s, want an action error", reply)
	}
	// A missing payload is an action error too.
	if reply := RunAction(`{"id":"t","method":"profileMerge"}`); !strings.Contains(reply, `"code":-1`) {
		t.Errorf("missing payload answered %s, want an action error", reply)
	}
	profiles := `{"version":1,"profiles":[
		{"id":1,"type":"custom","outbound_json":` + quoteGoJSON(fullConfigDocument(`{"outbounds":[{"type":"direct","tag":"direct"}]}`)) + `},
		{"id":2,"type":"custom","outbound_json":` + quoteGoJSON(fullConfigDocument(`{"outbounds":[{"type":"direct","tag":"direct"}]}`)) + `}],
		"groups":[]}`
	if err := os.WriteFile(filepath.Join(base, "documents", "profiles.json"), []byte(profiles), 0o600); err != nil {
		t.Fatal(err)
	}
	reply := RunAction(`{"id":"t","method":"profileMerge","data":{"ids":[1,2],"name":"Merged"}}`)
	if !strings.Contains(reply, `"supported":true`) {
		t.Fatalf("handler refused: %s", reply)
	}
	if !strings.Contains(reply, `"outbounds":2`) {
		t.Errorf("handler reply misses the outbound count: %s", reply)
	}
}
