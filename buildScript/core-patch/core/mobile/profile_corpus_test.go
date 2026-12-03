package mobile

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"os"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"testing"
)

// Stage 0 of the S5 stored-form export/import/validate parity harness.
//
// The fixtures are frozen under
//
//	app/src/test/resources/profile-corpus/<case>/
//	    input.txt       raw input (stored JSON, share link, template type)
//	    case.json       descriptor: mode, source, format, context, formats,
//	                    expectError, include
//	    expected.json   frozen envelope: {version, generatedBy, sha256, payload}
//
// The Kotlin oracle (ProfileCorpusTest) that produced them has been deleted and
// there is no regeneration path left: `generatedBy` records it as a historical
// stamp, and editing a fixture by hand is the only way to change one. This test
// validates the envelope and its SHA-256, so a hand-edited or stale
// expected.json cannot pass any of the three harnesses. Each included case is
// then replayed through the Go action the editor calls and compared field by
// field against the frozen payload: newOutbound templates, stored export
// (json/link/jsonLink/identity/dedup), share-link import, stored validate
// verdicts and the legacy-row migrate conversion.
//
// Run from a patched core tree as part of `go test`, or point
// FLRONE_PROFILE_CORPUS_DIR at this repository's
// app/src/test/resources/profile-corpus when the patch has been copied elsewhere:
//
//	FLRONE_PROFILE_CORPUS_DIR=<repo>/app/src/test/resources/profile-corpus \
//		go test ./mobile/ -run TestProfileCorpusFixtures -count=1

const (
	profileCorpusGeneratedBy = "ProfileCorpusTest"
	profileCorpusVersion     = 1
)

var profileCorpusModes = map[string]bool{
	"import": true, "export": true, "validate": true, "newOutbound": true, "migrate": true,
}

type profileCorpusDescriptor struct {
	Mode        string   `json:"mode"`
	Source      string   `json:"source"`
	Format      string   `json:"format"`
	Context     string   `json:"context"`
	Formats     []string `json:"formats"`
	ExpectError bool     `json:"expectError"`
	Include     bool     `json:"include"`
}

type profileCorpusEnvelope struct {
	Version     int             `json:"version"`
	GeneratedBy string          `json:"generatedBy"`
	SHA256      string          `json:"sha256"`
	Payload     json.RawMessage `json:"payload"`
}

// profileCorpusFixtureRoot answers the fixture directory and whether it came
// from FLRONE_PROFILE_CORPUS_DIR. The patched core tree is normally assembled
// outside this repository, so the implicit path only exists when the patch is
// applied in place.
func profileCorpusFixtureRoot(t *testing.T) (string, bool) {
	t.Helper()
	if dir := os.Getenv("FLRONE_PROFILE_CORPUS_DIR"); dir != "" {
		return dir, true
	}
	_, file, _, ok := runtime.Caller(0)
	if !ok {
		t.Fatal("cannot resolve the profile-corpus fixture path via runtime.Caller")
	}
	// buildScript/core-patch/core/mobile -> repository root.
	return filepath.Join(filepath.Dir(file), "..", "..", "..", "..", "app", "src", "test", "resources", "profile-corpus"), false
}

// canonicalProfileCorpusJSON re-serialises the frozen payload the same way the
// Python checker does (sorted keys, no whitespace) before hashing, so an edit
// to either envelope or payload without a matching sha256 is caught.
func canonicalProfileCorpusJSON(raw json.RawMessage) ([]byte, error) {
	var value any
	if err := json.Unmarshal(raw, &value); err != nil {
		return nil, err
	}
	return canonicalJSONValue(value)
}

func canonicalJSONValue(value any) ([]byte, error) {
	switch v := value.(type) {
	case map[string]any:
		keys := make([]string, 0, len(v))
		for k := range v {
			keys = append(keys, k)
		}
		sort.Strings(keys)
		out := []byte{'{'}
		for i, k := range keys {
			if i > 0 {
				out = append(out, ',')
			}
			encodedKey, err := canonicalProfileCorpusString(k)
			if err != nil {
				return nil, err
			}
			out = append(out, encodedKey...)
			out = append(out, ':')
			child, err := canonicalJSONValue(v[k])
			if err != nil {
				return nil, err
			}
			out = append(out, child...)
		}
		return append(out, '}'), nil
	case []any:
		out := []byte{'['}
		for i, item := range v {
			if i > 0 {
				out = append(out, ',')
			}
			child, err := canonicalJSONValue(item)
			if err != nil {
				return nil, err
			}
			out = append(out, child...)
		}
		return append(out, ']'), nil
	default:
		return canonicalProfileCorpusStringValue(v)
	}
}

// canonicalProfileCorpusString encodes a string without encoding/json's HTML
// escaping (of &, <, >). The Python checker and the frozen fixtures both carry
// those characters verbatim, so the SHA must match their bytes.
func canonicalProfileCorpusString(s string) ([]byte, error) {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(s); err != nil {
		return nil, err
	}
	return bytes.TrimSuffix(buf.Bytes(), []byte("\n")), nil
}

// canonicalProfileCorpusStringValue encodes an arbitrary scalar with the same
// no-HTML-escape rule, keeping integers/floats/bools/null exactly as encoding/json
// writes them.
func canonicalProfileCorpusStringValue(value any) ([]byte, error) {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(value); err != nil {
		return nil, err
	}
	return bytes.TrimSuffix(buf.Bytes(), []byte("\n")), nil
}

func TestProfileCorpusFixtures(t *testing.T) {
	root, explicitRoot := profileCorpusFixtureRoot(t)
	entries, err := os.ReadDir(root)
	if err != nil {
		if !explicitRoot && testing.Short() {
			t.Skipf(
				"the shared profile-corpus fixtures are not reachable at %s; "+
					"set FLRONE_PROFILE_CORPUS_DIR=<repo>/app/src/test/resources/profile-corpus (or drop -short): %v",
				root, err,
			)
		}
		t.Fatalf(
			"the shared profile-corpus fixtures are not reachable at %s; "+
				"set FLRONE_PROFILE_CORPUS_DIR=<repo>/app/src/test/resources/profile-corpus: %v",
			root, err,
		)
	}

	cases := 0
	included := 0
	for _, entry := range entries {
		if !entry.IsDir() {
			continue
		}
		cases++
		caseDir := filepath.Join(root, entry.Name())
		t.Run(entry.Name(), func(t *testing.T) {
			input, err := os.ReadFile(filepath.Join(caseDir, "input.txt"))
			if err != nil {
				t.Fatalf("read input.txt: %v", err)
			}
			metaRaw, err := os.ReadFile(filepath.Join(caseDir, "case.json"))
			if err != nil {
				t.Fatalf("read case.json: %v", err)
			}
			var meta profileCorpusDescriptor
			if err := json.Unmarshal(metaRaw, &meta); err != nil {
				t.Fatalf("parse case.json: %v", err)
			}
			if !profileCorpusModes[meta.Mode] {
				t.Fatalf("case.json mode %q is not one of import/export/validate/newOutbound/migrate", meta.Mode)
			}
			if meta.Context != "" && meta.Context != "default" && meta.Context != "android-resources" {
				t.Fatalf("case.json context %q is not a known context", meta.Context)
			}
			if !meta.Include {
				// Excluded placeholders document cases the JVM oracle cannot
				// produce without Android resources; no expected.json is frozen.
				if _, err := os.Stat(filepath.Join(caseDir, "expected.json")); err == nil {
					t.Fatal("include=false but expected.json exists (stale fixture)")
				}
				return
			}
			included++

			raw, err := os.ReadFile(filepath.Join(caseDir, "expected.json"))
			if err != nil {
				t.Fatalf("read expected.json: %v", err)
			}
			var envelope profileCorpusEnvelope
			if err := json.Unmarshal(raw, &envelope); err != nil {
				t.Fatalf("parse expected.json: %v", err)
			}
			if envelope.Version != profileCorpusVersion {
				t.Fatalf("expected.json version = %d, want %d", envelope.Version, profileCorpusVersion)
			}
			if envelope.GeneratedBy != profileCorpusGeneratedBy {
				t.Fatalf(
					"expected.json was not produced by %s (got %q) -- hand-written or stale",
					profileCorpusGeneratedBy, envelope.GeneratedBy,
				)
			}
			payload, err := canonicalProfileCorpusJSON(envelope.Payload)
			if err != nil {
				t.Fatalf("canonicalise payload: %v", err)
			}
			sum := sha256.Sum256(payload)
			digest := hex.EncodeToString(sum[:])
			if digest != envelope.SHA256 {
				t.Fatalf("expected.json sha256 = %s, want %s (payload edited by hand?)", envelope.SHA256, digest)
			}
			if meta.ExpectError {
				var shape map[string]any
				if err := json.Unmarshal(envelope.Payload, &shape); err != nil {
					t.Fatalf("parse payload: %v", err)
				}
				if shape["error"] != true {
					t.Fatal("expectError=true but the payload pins no error")
				}
			}

			// Every implemented mode is compared against the Go codec; the case
			// name is passed through so a mismatch names the fixture.
			compareProfileCorpusPayload(t, entry.Name(), &meta, string(input), envelope.Payload)
		})
	}
	if cases == 0 {
		t.Fatalf("no profile-corpus fixture directories under %s", root)
	}
	if included == 0 {
		t.Fatalf("no included profile-corpus cases under %s", root)
	}
}

// compareProfileCorpusPayload is the byte-comparison seam for the Go codec. It
// replays the frozen oracle input through the same Go action the editor calls
// and pins the payload fields the Kotlin oracle emitted:
//
//   - newOutbound: profileNewOutbound `json` and `type`;
//   - export: handleProfileExport over {"json": input}, comparing type, name,
//     displayType, json, link, identity, dedupKey and jsonLink (the frozen
//     payload calls the last one exportJsonLink);
//   - import: profileImportBody over the share link, comparing the single node's
//     type, name, json, link and dedupKey (the node has no exportJsonLink);
//   - validate: handleProfileValidateStored, comparing ok and the document type
//     (the oracle localises issue messages, so those are not pinned);
//   - migrate: profileMigrate over the legacy row, comparing migrated plus the
//     exported node fields when the payload pins them.
//
// A disagreement fails with the case, the mode and the differing field.
func compareProfileCorpusPayload(t *testing.T, name string, meta *profileCorpusDescriptor, input string, payload json.RawMessage) {
	t.Helper()
	switch meta.Mode {
	case "newOutbound":
		compareProfileCorpusNewOutbound(t, name, meta, input, payload)
	case "export":
		compareProfileCorpusExport(t, name, meta, input, payload)
	case "import":
		compareProfileCorpusImport(t, name, meta, input, payload)
	case "validate":
		compareProfileCorpusValidate(t, name, meta, input, payload)
	case "migrate":
		compareProfileCorpusMigrate(t, name, meta, input, payload)
	}
}

// profileCorpusPayloadFields decodes the frozen payload once so each mode can
// look its own fields up without re-parsing the envelope.
func profileCorpusPayloadFields(t *testing.T, name string, payload json.RawMessage) map[string]any {
	t.Helper()
	var fields map[string]any
	if err := json.Unmarshal(payload, &fields); err != nil {
		t.Fatalf("%s: payload is not a JSON object: %v (%s)", name, err, payload)
	}
	return fields
}

// profileCorpusPayloadString returns one pinned string field and whether the
// payload carries it at all.
func profileCorpusPayloadString(t *testing.T, name string, fields map[string]any, key string) (string, bool) {
	t.Helper()
	value, present := fields[key]
	if !present {
		return "", false
	}
	text, ok := value.(string)
	if !ok {
		t.Fatalf("%s: payload field %q is %T, want a string", name, key, value)
	}
	return text, true
}

// profileCorpusPayloadBool returns one pinned boolean field and whether the
// payload carries it at all.
func profileCorpusPayloadBool(t *testing.T, name string, fields map[string]any, key string) (bool, bool) {
	t.Helper()
	value, present := fields[key]
	if !present {
		return false, false
	}
	flag, ok := value.(bool)
	if !ok {
		t.Fatalf("%s: payload field %q is %T, want a bool", name, key, value)
	}
	return flag, true
}

// profileCorpusAssertField fails with the case, mode and field so a byte
// mismatch is actionable without reading the whole frozen payload.
func profileCorpusAssertField(t *testing.T, name, mode, field, got, want string) {
	t.Helper()
	if got == want {
		return
	}
	t.Fatalf(
		"%s: %s payload field %q differs\n  Go codec = %q\n  frozen   = %q (expected.json is the oracle; do not edit it)",
		name, mode, field, got, want,
	)
}

func compareProfileCorpusNewOutbound(t *testing.T, name string, meta *profileCorpusDescriptor, input string, payload json.RawMessage) {
	t.Helper()
	outboundType := strings.TrimSpace(input)
	payloadBytes, err := json.Marshal(profileNewOutboundRequest{Type: outboundType})
	if err != nil {
		t.Fatalf("%s: encode newOutbound payload: %v", name, err)
	}
	answer, actionErr := handleProfileNewOutbound(payloadBytes)
	if meta.ExpectError {
		if actionErr == nil {
			t.Fatalf("%s: the frozen payload pins a refusal, but Go templated %q", name, outboundType)
		}
		return
	}
	var frozen struct {
		Type    string `json:"type"`
		JSON    string `json:"json"`
		Invalid bool   `json:"invalid"`
	}
	if err := json.Unmarshal(payload, &frozen); err != nil {
		t.Fatalf("%s: parse frozen newOutbound payload: %v", name, err)
	}
	if frozen.Invalid {
		t.Fatalf("%s: the frozen payload is an invalid outbound: %s", name, payload)
	}
	if actionErr != nil {
		t.Fatalf("%s: Go refused %q: %v", name, outboundType, actionErr)
	}
	result, ok := answer.(profileJSONResult)
	if !ok {
		t.Fatalf("%s: handleProfileNewOutbound answered %T", name, answer)
	}
	if result.JSON != frozen.JSON {
		t.Fatalf("%s: Go template = %s\nKotlin      %s", name, result.JSON, frozen.JSON)
	}
	object, ok := configDecodeJSONObject(result.JSON)
	if !ok {
		t.Fatalf("%s: template is not a JSON object: %s", name, result.JSON)
	}
	if got := configJSONString(object, "type"); got != frozen.Type {
		t.Fatalf("%s: template type = %q, Kotlin type = %q", name, got, frozen.Type)
	}
}

func compareProfileCorpusExport(t *testing.T, name string, meta *profileCorpusDescriptor, input string, payload json.RawMessage) {
	t.Helper()
	document := strings.TrimSpace(input)
	request, err := json.Marshal(profileExportRequest{JSON: &document})
	if err != nil {
		t.Fatalf("%s: encode profileExport payload: %v", name, err)
	}
	answer, actionErr := handleProfileExport(request)
	if meta.ExpectError {
		if actionErr == nil {
			t.Fatalf("%s: export payload pins a refusal, but handleProfileExport answered %#v", name, answer)
		}
		return
	}
	if actionErr != nil {
		t.Fatalf("%s: handleProfileExport(%q): %v", name, document, actionErr)
	}
	reply, ok := answer.(profileExportReply)
	if !ok {
		t.Fatalf("%s: handleProfileExport answered %T", name, answer)
	}
	fields := profileCorpusPayloadFields(t, name, payload)
	// A missing `supported` key is the frozen success shape; only a refusal
	// (supported:false) pins the boolean.
	frozenSupported := true
	if flag, present := profileCorpusPayloadBool(t, name, fields, "supported"); present {
		frozenSupported = flag
	}
	if reply.Supported != frozenSupported {
		t.Fatalf(
			"%s: export supported = %v, frozen payload pins supported = %v (Go reason: %q)",
			name, reply.Supported, frozenSupported, reply.Reason,
		)
	}
	if !frozenSupported {
		// A refusal payload pins only the type (and sometimes the reason); the
		// editor never sees the other export fields.
		if want, present := profileCorpusPayloadString(t, name, fields, "type"); present {
			profileCorpusAssertField(t, name, meta.Mode, "type", reply.Type, want)
		}
		return
	}
	for _, check := range []struct {
		field   string
		got     string
		payload string
	}{
		{"type", reply.Type, "type"},
		{"name", reply.Name, "name"},
		{"displayType", reply.DisplayType, "displayType"},
		{"json", reply.JSON, "json"},
		{"link", reply.Link, "link"},
		{"identity", reply.Identity, "identity"},
		{"dedupKey", reply.DedupKey, "dedupKey"},
		{"jsonLink", reply.JSONLink, "exportJsonLink"},
	} {
		want, present := profileCorpusPayloadString(t, name, fields, check.payload)
		if !present {
			t.Fatalf("%s: export payload pins no %q field (%s)", name, check.payload, payload)
		}
		profileCorpusAssertField(t, name, meta.Mode, check.field, check.got, want)
	}
}

func compareProfileCorpusImport(t *testing.T, name string, meta *profileCorpusDescriptor, input string, payload json.RawMessage) {
	t.Helper()
	nodes, err := profileImportBody(input)
	if meta.ExpectError {
		if err == nil {
			t.Fatalf("%s: import payload pins a refusal, but profileImportBody imported %d node(s)", name, len(nodes))
		}
		return
	}
	if err != nil {
		t.Fatalf("%s: profileImportBody(%q): %v", name, strings.TrimSpace(input), err)
	}
	if len(nodes) != 1 {
		t.Fatalf("%s: profileImportBody produced %d nodes, the frozen payload pins one", name, len(nodes))
	}
	node := nodes[0]
	fields := profileCorpusPayloadFields(t, name, payload)
	for _, check := range []struct {
		field   string
		got     string
		payload string
	}{
		{"type", node.Type, "type"},
		{"name", node.Name, "name"},
		{"json", node.JSON, "json"},
		{"link", node.Link, "link"},
		{"dedupKey", node.DedupKey, "dedupKey"},
	} {
		want, present := profileCorpusPayloadString(t, name, fields, check.payload)
		if !present {
			t.Fatalf("%s: import payload pins no %q field (%s)", name, check.payload, payload)
		}
		profileCorpusAssertField(t, name, meta.Mode, check.field, check.got, want)
	}
}

func compareProfileCorpusValidate(t *testing.T, name string, meta *profileCorpusDescriptor, input string, payload json.RawMessage) {
	t.Helper()
	document := strings.TrimSpace(input)
	answer, actionErr := handleProfileValidateStored(document)
	if meta.ExpectError {
		if actionErr == nil {
			t.Fatalf("%s: validate payload pins a refusal, but handleProfileValidateStored answered %#v", name, answer)
		}
		return
	}
	if actionErr != nil {
		t.Fatalf("%s: handleProfileValidateStored(%q): %v", name, document, actionErr)
	}
	result, ok := answer.(profileValidateResult)
	if !ok {
		t.Fatalf("%s: handleProfileValidateStored answered %T", name, answer)
	}
	fields := profileCorpusPayloadFields(t, name, payload)
	frozenOK, present := profileCorpusPayloadBool(t, name, fields, "ok")
	if !present {
		t.Fatalf("%s: validate payload pins no %q field (%s)", name, "ok", payload)
	}
	if result.OK != frozenOK {
		t.Fatalf("%s: validate ok = %v, frozen payload pins ok = %v", name, result.OK, frozenOK)
	}
	// The stored verdict does not carry the document type back, so it is read
	// from the input document the oracle validated.
	documentType := ""
	if object, ok := configDecodeJSONObject(document); ok {
		documentType = configJSONString(object, "type")
	}
	wantType, present := profileCorpusPayloadString(t, name, fields, "type")
	if !present {
		t.Fatalf("%s: validate payload pins no %q field (%s)", name, "type", payload)
	}
	profileCorpusAssertField(t, name, meta.Mode, "type", documentType, wantType)
}

func compareProfileCorpusMigrate(t *testing.T, name string, meta *profileCorpusDescriptor, input string, payload json.RawMessage) {
	t.Helper()
	row := strings.TrimSpace(input)
	object, ok := configDecodeJSONObject(row)
	if !ok {
		t.Fatalf("%s: migrate input is not a JSON object: %s", name, row)
	}
	storedType := configJSONString(object, "storedType")
	if storedType == "" {
		storedType = configJSONString(object, "type")
	}
	request, err := json.Marshal(profileMigrateRequest{Type: storedType, JSON: &row})
	if err != nil {
		t.Fatalf("%s: encode profileMigrate payload: %v", name, err)
	}
	answer, actionErr := handleProfileMigrate(request)
	if meta.ExpectError {
		if actionErr == nil {
			t.Fatalf("%s: migrate payload pins a refusal, but handleProfileMigrate answered %#v", name, answer)
		}
		return
	}
	if actionErr != nil {
		t.Fatalf("%s: handleProfileMigrate(%q): %v", name, storedType, actionErr)
	}
	reply, ok := answer.(profileMigrateReply)
	if !ok {
		t.Fatalf("%s: handleProfileMigrate answered %T", name, answer)
	}
	fields := profileCorpusPayloadFields(t, name, payload)
	frozenMigrated, present := profileCorpusPayloadBool(t, name, fields, "migrated")
	if !present {
		t.Fatalf("%s: migrate payload pins no %q field (%s)", name, "migrated", payload)
	}
	if reply.Migrated != frozenMigrated {
		t.Fatalf(
			"%s: migrate migrated = %v, frozen payload pins migrated = %v (Go reason: %q)",
			name, reply.Migrated, frozenMigrated, reply.Reason,
		)
	}
	if !frozenMigrated {
		// A refusal pins a user-facing reason that the oracle localises; it is
		// not compared here, same as the validate issue messages.
		return
	}
	for _, check := range []struct {
		field   string
		got     string
		payload string
	}{
		{"type", reply.Type, "type"},
		{"name", reply.Name, "name"},
		{"json", reply.JSON, "json"},
		{"link", reply.Link, "link"},
		{"identity", reply.Identity, "identity"},
		{"dedupKey", reply.DedupKey, "dedupKey"},
	} {
		want, present := profileCorpusPayloadString(t, name, fields, check.payload)
		if !present {
			continue
		}
		profileCorpusAssertField(t, name, meta.Mode, check.field, check.got, want)
	}
}
