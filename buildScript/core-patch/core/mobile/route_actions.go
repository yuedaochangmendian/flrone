// The global route rules: one table, owned by the kernel (ADR 0002, phase 3c).
//
// The retired design had a profile list, a per-profile rule set, a current-profile
// marker, a global pool with per-profile opt-outs, and batch/reset conveniences.
// All of that collapsed into a single document, `global_route_rules.json`. Go is
// the only writer; the write path keeps the temp-file / Sync / rename atomicity
// from route_store.go.
//
// The rule normalisation here is the part that must not be simplified away:
// short list names land in their `_json` columns, tokens map to the stored type
// ids, and every unspecified column is preserved from the prior row on a save.
// A rule that loses a condition silently builds as a match-all.
//
// The wire methods are getGlobalRules / saveGlobalRules / deleteGlobalRule plus
// the incremental saveGlobalRulesPatch. The Dart wrappers speak these names.
// `getGlobalRules` still answers the whole table (with a revision + etag
// envelope) for compatibility; the editor commits through the patch path so one
// edit no longer ships and receives all ~200 KB of rules. There is no legacy
// route format: a missing `global_route_rules.json` reads as the bundled
// default table (route_defaults.go); an existing empty document stays empty.

package mobile

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
)

// The stored ids of the four built-in match targets (desktop OutboundIds).
// Kept exported: they are part of the gobind surface even though this file no
// longer parses the editor's `prefix:value -> outbound` text.
const (
	OutboundProxy      int64 = -1
	OutboundDirect     int64 = -2
	OutboundBlock      int64 = -3
	OutboundWarpBypass int64 = -5
)

// RuleType ids (RuleType.kt). Only the simple-address family is edited as text.
const (
	ruleTypeCustom                      = 0
	ruleTypeSimpleAddrProxy             = 1
	ruleTypeSimpleAddrBypass            = 2
	ruleTypeSimpleAddrBlock             = 3
	ruleTypeSimpleProcessNameProxy      = 4
	ruleTypeSimpleProcessNameBypass     = 5
	ruleTypeSimpleProcessNameBlock      = 6
	ruleTypeSimpleProcessPathProxy      = 7
	ruleTypeSimpleProcessPathBypass     = 8
	ruleTypeSimpleProcessPathBlock      = 9
	ruleTypeSimpleAddrWarp              = 10
	ruleTypeSimpleProcessNameWarpBypass = 11
	ruleTypeSimpleProcessPathWarpBypass = 12
)

const (
	getGlobalRulesMethod       Method = "getGlobalRules"
	saveGlobalRulesMethod      Method = "saveGlobalRules"
	deleteGlobalRuleMethod     Method = "deleteGlobalRule"
	saveGlobalRulesPatchMethod Method = "saveGlobalRulesPatch"
	restoreGlobalRulesMethod   Method = "restoreGlobalRules"
)

func init() {
	register(getGlobalRulesMethod, handleGetGlobalRules)
	register(saveGlobalRulesMethod, handleSaveGlobalRules)
	register(deleteGlobalRuleMethod, handleDeleteGlobalRule)
	register(saveGlobalRulesPatchMethod, handleSaveGlobalRulesPatch)
	register(restoreGlobalRulesMethod, handleRestoreGlobalRules)
}

// --- the single rule table ----------------------------------------------------

const globalRulesDoc = "global_route_rules"

// lockRouteDocument takes the cross-process route document lock
// (`documents/global_route_rules.json.lock`, document_lock.go: the Go half of
// the Dart `ConfigurationStoreFs.withExclusiveLock` / Kotlin
// `SelectionDocumentLock` protocol). It is the D-10 §5.2 closure: a whole-set
// replace writer that shares this lock can no longer race a kernel
// read-modify-write into the re-check/rename window — the kernel's whole
// read-decide-write critical section now runs under the same lock that writer
// holds.
//
// Lock order for every route handler is route-document lock first, then
// routeStoreMu; nothing takes them the other way round, so there is no
// lock-order cycle. A writer that cannot get the lock (unwritable directory,
// or the 5 s deadline passing with a foreign holder) degrades to the unlocked
// critical section exactly like Dart's `withExclusiveLock` — the pre-lock
// §5.2 window is back for that write, which is the registered degrade.
// Callers must treat the return as a release func and defer it.
func lockRouteDocument() (release func()) {
	dir, err := documentsDir()
	if err != nil {
		return func() {}
	}
	// The documents directory is created by Setup (and again by writeDocument),
	// but a first write after a wiped directory would fail the exclusive
	// create with ENOENT and silently degrade for this one save; make the
	// directory like writeDocument does, and degrade only if that is
	// impossible too.
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return func() {}
	}
	release, locked := acquireDocumentLock(filepath.Join(dir, globalRulesDoc+".json.lock"))
	if !locked {
		return func() {}
	}
	return release
}

// readGlobalRulesLocked loads the one rule table in display order plus its
// revision. A missing document is an empty table at revision 0 — there is no
// fallback to a retired route format. Caller holds routeStoreMu.
func readGlobalRulesLocked() ([]row, uint64, error) {
	dir, err := documentsDir()
	if err != nil {
		return nil, 0, err
	}
	rows, revision, err := readGlobalRulesIn(dir)
	if err != nil {
		return nil, 0, err
	}
	// One-time upgrade for the pre-QUIC default table: the document already exists,
	// so the new seed in route_defaults.go can never reach it. Only the exact old
	// default is rewritten; any user edit leaves the table alone.
	if upgraded := upgradeDefaultRuleTable(rows); upgraded != nil {
		if writeErr := writeDocument(globalRulesDoc, upgraded, revision+1); writeErr != nil {
			log.Printf("route defaults migration failed: %v", writeErr)
		} else {
			return upgraded, revision + 1, nil
		}
	}
	return rows, revision, nil
}

// readGlobalRulesIn loads the one rule table from an explicit directory in
// display order plus its revision. A missing document is the bundled default
// table at revision 0; an existing document with empty rows stays empty,
// so a user who deleted every rule does not get them back.
func readGlobalRulesIn(dir string) ([]row, uint64, error) {
	rows, revision, err := readDocumentAt(dir, globalRulesDoc)
	if err != nil {
		return nil, 0, err
	}
	if rows == nil {
		exists, existsErr := documentExistsAt(dir, globalRulesDoc)
		if existsErr != nil {
			return nil, 0, existsErr
		}
		if !exists {
			rows = defaultGlobalRuleRows()
		}
	}
	sort.SliceStable(rows, func(i, j int) bool {
		return rowInt(rows[i], "rule_order") < rowInt(rows[j], "rule_order")
	})
	return rows, revision, nil
}

// canonicalRulesJSON recomputes the etag from the stored rows in display order.
// `wireRules` is deliberately not used: it renders a map whose key order is not
// stable across Go versions, and the etag only has to identify the same table
// to both the server and the client (which never recomputes it). Sorting the
// row keys makes the digest a pure function of the rows' content and order.
func canonicalRulesJSON(rows []row) string {
	stable := make([]map[string]any, 0, len(rows))
	for _, r := range rows {
		entry := make(map[string]any, len(r))
		keys := make([]string, 0, len(r))
		for key := range r {
			keys = append(keys, key)
		}
		sort.Strings(keys)
		for _, key := range keys {
			// JSON numbers from a document round-trip as float64; marshal them
			// through a normalised form so the digest is independent of the
			// file's original int-vs-float spelling.
			entry[key] = normaliseJSON(r[key])
		}
		stable = append(stable, entry)
	}
	encoded, _ := json.Marshal(stable)
	return string(encoded)
}

func normaliseJSON(value any) any {
	switch typed := value.(type) {
	case float64:
		if typed == float64(int64(typed)) {
			return int64(typed)
		}
		return typed
	case []any:
		for i, item := range typed {
			typed[i] = normaliseJSON(item)
		}
		return typed
	case map[string]any:
		for key, item := range typed {
			typed[key] = normaliseJSON(item)
		}
		return typed
	}
	return value
}

func rulesETag(rows []row) string {
	sum := sha256.Sum256([]byte(canonicalRulesJSON(rows)))
	return hex.EncodeToString(sum[:])
}

// globalRulesPayloadLocked renders the table for the wire: every rule carries
// its id and an `enabled` flag derived from the row's own `disabled` field.
// The envelope also carries `version` (the document revision) and `etag` (the
// digest of the canonical rows) so a client can detect a stale view without a
// second round trip. There is no per-profile opt-out any more, so a client
// cannot pass a profile id to change what this answers. Caller holds routeStoreMu.
func globalRulesPayloadLocked() (any, error) {
	rows, revision, err := readGlobalRulesLocked()
	if err != nil {
		return nil, err
	}
	wire := wireRules(rows)
	for index, entry := range wire {
		reply := entry.(map[string]any)
		reply["id"] = rowInt64(rows[index], "id")
		reply["enabled"] = !rowBool(rows[index], "disabled")
	}
	return map[string]any{
		"rules":   wire,
		"version": revision,
		"etag":    rulesETag(rows),
	}, nil
}

// handleGetGlobalRules answers the whole table. The payload a legacy caller
// still sends (`profileId`) is deliberately ignored.
func handleGetGlobalRules(_ json.RawMessage) (any, error) {
	routeStoreMu.Lock()
	defer routeStoreMu.Unlock()
	return globalRulesPayloadLocked()
}

// staleRulesError is a typed refusal: the client's baseVersion is behind the
// store's revision, so its patch cannot be applied to the rows it was built
// from. The message is self-describing for callers that only render err.Error()
// (the gobind RunAction and every legacy handler), while the struct fields are
// what an incremental client reads to refresh its snapshot.
type staleRulesError struct {
	baseVersion uint64
	current     uint64
	etag        string
}

func (e *staleRulesError) Error() string {
	return "stale global rules view: baseVersion=" + strconv.FormatUint(e.baseVersion, 10) +
		", current=" + strconv.FormatUint(e.current, 10) +
		", etag=" + e.etag +
		"; reload getGlobalRules and reapply your edit"
}

func (e *staleRulesError) payload() map[string]any {
	return map[string]any{
		"error":   e.Error(),
		"kind":    "stale",
		"version": e.current,
		"etag":    e.etag,
	}
}

func staleRulesFrom(err error) (*staleRulesError, bool) {
	stale, ok := err.(*staleRulesError)
	return stale, ok
}

// actionErrorData turns a handler error into the ActionResult's `data`. A typed
// stale refusal carries its current version + etag as a JSON object so the
// client can refresh without a second read; every other error keeps the plain
// string shape the action bus has always used. Both the generated dispatcher
// (bridge_runtime.go) and RunAction call this, so no caller can accidentally
// flatten the typed payload with err.Error().
func actionErrorData(err error) any {
	if stale, ok := staleRulesFrom(err); ok {
		return stale.payload()
	}
	return err.Error()
}

// ruleIDAllocator owns the id bookkeeping shared by the whole-table save and
// the incremental patch. It is deliberately stateful: both writers scan the
// existing table, reserve every explicit id in the incoming rows *before*
// allocating any fresh id, and then hand out ids monotonically above the
// highest one seen. Keeping that order in one place prevents a later row's
// explicit id from being stolen by an earlier row that omitted one.
//
// occupied reports ids that must not be handed out; each caller supplies its
// own view (the save tracks used ids in a map, the patch consults its byID map
// and its deleted-id set).
type ruleIDAllocator struct {
	maxID    int64
	occupied func(int64) bool
}

func newRuleIDAllocator(rows []row, occupied func(int64) bool) *ruleIDAllocator {
	a := &ruleIDAllocator{occupied: occupied}
	for _, rule := range rows {
		if id := rowInt64(rule, "id"); id > a.maxID {
			a.maxID = id
		}
	}
	return a
}

// reserveExplicit records the explicit ids in the incoming rows, in order, and
// raises maxID past all of them. Rows with no usable id get a zero entry.
func (a *ruleIDAllocator) reserveExplicit(incoming []map[string]any) []int64 {
	explicit := make([]int64, len(incoming))
	for index, rule := range incoming {
		if raw, ok := rule["id"]; ok {
			if candidate := int64Of(raw); candidate > 0 {
				explicit[index] = candidate
				if candidate > a.maxID {
					a.maxID = candidate
				}
			}
		}
	}
	return explicit
}

// next returns the lowest free id strictly above the highest one seen so far,
// marking it occupied before returning. The caller is responsible for also
// recording the id in its own row map.
func (a *ruleIDAllocator) next() int64 {
	for a.occupied(a.maxID + 1) {
		a.maxID++
	}
	a.maxID++
	return a.maxID
}

// handleSaveGlobalRules replaces the whole table. Rows that echo an existing
// id keep it (and keep every column the client did not send). Every row without
// an explicit id is genuinely new and gets a fresh id — there is deliberately
// no positional fallback: matching an id-less row to a different existing row
// by index would let a deletion/reorder silently transplant that row's
// conditions onto another rule. `rule_order` is the global display order.
func handleSaveGlobalRules(data json.RawMessage) (any, error) {
	var payload struct {
		Rules *[]map[string]any `json:"rules"`
	}
	if err := json.Unmarshal(data, &payload); err != nil {
		return nil, err
	}
	if payload.Rules == nil {
		// Missing/null is a caller bug, not a request to clear the table. Only
		// an explicit `[]` may delete every row.
		return nil, fmt.Errorf("saveGlobalRules: the payload has no \"rules\" field")
	}
	rules := *payload.Rules
	// D-10 §5.2: the read-decide-write critical section below runs under the
	// cross-process route document lock, so a whole-set replace writer holding
	// the same `$path.lock` cannot publish between the read and the write.
	defer lockRouteDocument()()
	routeStoreMu.Lock()
	defer routeStoreMu.Unlock()

	existing, revision, err := readGlobalRulesLocked()
	if err != nil {
		return nil, err
	}
	byID := map[int64]row{}
	used := map[int64]bool{}
	for _, rule := range existing {
		if id := rowInt64(rule, "id"); id > 0 {
			byID[id] = rule
			used[id] = true
		}
	}
	ids := newRuleIDAllocator(existing, func(id int64) bool { return used[id] })
	explicit := ids.reserveExplicit(rules)

	rows := make([]row, 0, len(rules))
	// claimed collects the ids this payload has already assigned. A duplicate echo
	// of an id that exists in the document must still be reallocated: `used` alone
	// cannot tell it apart from a legitimate update, so two rows echoing one existing
	// id would both keep it and the document would hold a duplicate primary key
	// (deleting either row then drops both).
	claimed := map[int64]bool{}
	for index, incoming := range rules {
		var id int64
		var preserve row
		if candidate := explicit[index]; candidate > 0 {
			// An echoed id keeps that row's identity and every column the client
			// did not send. A brand-new id starts a fresh row.
			id, preserve = candidate, byID[candidate]
			if claimed[id] {
				// Duplicate id in one payload: treat the later occurrence as new.
				id, preserve = 0, nil
			}
		}
		if id == 0 {
			id = ids.next()
		}
		claimed[id] = true
		used[id] = true
		stored := ruleRowFromWire(index, incoming, preserve)
		stored["id"] = id
		stored["rule_order"] = index
		rows = append(rows, stored)
	}
	if err := writeDocument(globalRulesDoc, rows, revision+1); err != nil {
		return nil, err
	}
	return globalRulesPayloadLocked()
}

// handleDeleteGlobalRule removes one row by id and rewrites the table.
func handleDeleteGlobalRule(data json.RawMessage) (any, error) {
	var payload struct {
		ID int64 `json:"id"`
	}
	if err := json.Unmarshal(data, &payload); err != nil {
		return nil, err
	}
	// D-10 §5.2, same critical section discipline as the whole-table save.
	defer lockRouteDocument()()
	routeStoreMu.Lock()
	defer routeStoreMu.Unlock()

	rows, revision, err := readGlobalRulesLocked()
	if err != nil {
		return nil, err
	}
	kept := make([]row, 0, len(rows))
	for _, rule := range rows {
		if rowInt64(rule, "id") != payload.ID {
			kept = append(kept, rule)
		}
	}
	if len(kept) == len(rows) {
		return nil, nil // unknown id: nothing to write
	}
	if err := writeDocument(globalRulesDoc, kept, revision+1); err != nil {
		return nil, err
	}
	return nil, nil
}

// handleRestoreGlobalRules is the backup restore's whole-set replace: the one
// privileged write a caller outside the editor performs, moved here from the
// direct file writes the Dart restore used to make.
//
// Restoring through the kernel's own writer keeps every invariant the editor
// path enforces — `routeStoreMu` serialises against concurrent saves, rows
// pass through `ruleRowFromWire` (so a short list name a backup carried is
// mapped onto its stored column instead of building as a match-all), ids are
// re-allocated when the payload omits or duplicates them, and the revision
// bumps past the current value so any editor snapshot taken before the
// restore is refused by the patch path instead of overwriting the restored
// rows with its stale view.
//
// The Dart restore keeps a raw-bytes snapshot/rollback around this call, so
// the wire contract is minimal: `null` rows means "the container carried no
// route table" and is a no-op (the live document survives), an empty array
// genuinely means "no rules" and replaces the document. The reply is the same
// envelope `getGlobalRules` answers, so the restore can log what landed.
func handleRestoreGlobalRules(data json.RawMessage) (any, error) {
	var payload struct {
		Rules *[]map[string]any `json:"rules"`
	}
	if err := json.Unmarshal(data, &payload); err != nil {
		return nil, err
	}
	if payload.Rules == nil {
		// A container predating the global table: the restore decided this
		// before calling; the live document survives untouched.
		return nil, nil
	}
	// D-10 §5.2, same critical section discipline as the whole-table save: the
	// privileged whole-set replace is the write that most needs the shared
	// `$path.lock`, because its Dart twin is the one writer outside this
	// process.
	defer lockRouteDocument()()
	routeStoreMu.Lock()
	defer routeStoreMu.Unlock()

	rows := make([]row, 0, len(*payload.Rules))
	maxID := int64(0)
	for _, incoming := range *payload.Rules {
		if candidate := int64Of(incoming["id"]); candidate > maxID {
			maxID = candidate
		}
	}
	used := map[int64]bool{}
	for index, incoming := range *payload.Rules {
		id := int64Of(incoming["id"])
		if id <= 0 || used[id] {
			// A row without an id (or a duplicate): allocate the next free one,
			// the same allocation path the whole-table save uses.
			for used[maxID+1] {
				maxID++
			}
			maxID++
			id = maxID
		}
		used[id] = true
		stored := ruleRowFromWire(index, incoming, nil)
		stored["id"] = id
		stored["rule_order"] = index
		rows = append(rows, stored)
	}
	_, revision, err := readGlobalRulesLocked()
	if err != nil {
		return nil, err
	}
	if err := writeDocument(globalRulesDoc, rows, revision+1); err != nil {
		return nil, err
	}
	return globalRulesPayloadLocked()
}

// handleSaveGlobalRulesPatch applies an incremental edit to the one rule table.
//
// The payload is `{baseVersion, added:[rule], updated:[rule], deleted:[id],
// order:[id]}`. Go is the sole writer, so the only way a client's view can be
// out of date is a write from another client since it loaded its snapshot:
// under routeStoreMu we require baseVersion == the stored revision, and refuse
// with a typed staleRulesError carrying the current version + etag otherwise.
// The client must reload and reapply its edit; we never silently merge or
// renumber, because a stale patch would overwrite rows the user never saw.
//
// `added` rows without an id get one from the same allocation path as the
// whole-table save. `updated` rows must echo the id they were loaded with (a
// missing/unknown id is an error rather than an accidental insert), and their
// unspecified columns are preserved from that row. `order` is explicit: when
// present it is the complete display order by id, and every surviving row must
// appear exactly once. When it is absent the existing order is kept and newly
// added rows append.
func handleSaveGlobalRulesPatch(data json.RawMessage) (any, error) {
	var payload struct {
		BaseVersion uint64            `json:"baseVersion"`
		Added       []map[string]any  `json:"added"`
		Updated     []map[string]any  `json:"updated"`
		Deleted     []json.RawMessage `json:"deleted"`
		Order       []json.RawMessage `json:"order"`
	}
	if err := json.Unmarshal(data, &payload); err != nil {
		return nil, err
	}
	// D-10 §5.2, same critical section discipline as the whole-table save.
	defer lockRouteDocument()()
	routeStoreMu.Lock()
	defer routeStoreMu.Unlock()

	rows, revision, err := readGlobalRulesLocked()
	if err != nil {
		return nil, err
	}
	if payload.BaseVersion != revision {
		return nil, &staleRulesError{
			baseVersion: payload.BaseVersion,
			current:     revision,
			etag:        rulesETag(rows),
		}
	}

	byID := map[int64]row{}
	for _, rule := range rows {
		if id := rowInt64(rule, "id"); id > 0 {
			byID[id] = rule
		}
	}

	deleted := map[int64]bool{}
	for _, raw := range payload.Deleted {
		id := patchID(raw)
		if id > 0 {
			deleted[id] = true
		}
	}
	for id := range deleted {
		delete(byID, id)
	}

	// Reserve every explicit id in the added rows before allocating fresh ones,
	// exactly like the whole-table save: a later row's id must not be handed to
	// an earlier row that omitted one.
	ids := newRuleIDAllocator(rows, func(id int64) bool {
		return byID[id] != nil || deleted[id]
	})
	explicit := ids.reserveExplicit(payload.Added)
	addedIDs := make([]int64, 0, len(payload.Added))
	for index, incoming := range payload.Added {
		id := explicit[index]
		if id <= 0 || byID[id] != nil {
			// No id, or a collision with a live/deleted row: allocate the next
			// free one above every id seen so far.
			id = ids.next()
		}
		stored := ruleRowFromWire(index, incoming, nil)
		stored["id"] = id
		byID[id] = stored
		addedIDs = append(addedIDs, id)
	}

	updatedCount := 0
	for _, incoming := range payload.Updated {
		raw, ok := incoming["id"]
		if !ok {
			return nil, fmt.Errorf("updated rule has no id")
		}
		id := int64Of(raw)
		preserve := byID[id]
		if id <= 0 || preserve == nil {
			return nil, fmt.Errorf("updated rule id %d is not in the table", id)
		}
		stored := ruleRowFromWire(patchOrder(preserve), incoming, preserve)
		stored["id"] = id
		byID[id] = stored
		updatedCount++
	}

	order := make([]int64, 0, len(byID))
	seen := map[int64]bool{}
	nextAdded := 0
	for _, raw := range payload.Order {
		id := patchID(raw)
		if id == 0 {
			// A client cannot know the id Go assigns to a row it is adding, so
			// it sends 0 as a placeholder. Resolve each placeholder, left to
			// right, to the ids allocated for `added` in the same order.
			if nextAdded >= len(addedIDs) {
				return nil, fmt.Errorf("order has more placeholders than added rows")
			}
			id = addedIDs[nextAdded]
			nextAdded++
		}
		if id <= 0 || byID[id] == nil || seen[id] {
			return nil, fmt.Errorf("order contains an unknown or duplicate id %d", id)
		}
		seen[id] = true
		order = append(order, id)
	}
	if len(payload.Order) > 0 {
		if len(order) != len(byID) {
			return nil, fmt.Errorf("order has %d ids but the table has %d rows", len(order), len(byID))
		}
	} else {
		for _, rule := range rows {
			if id := rowInt64(rule, "id"); byID[id] != nil && !seen[id] {
				seen[id] = true
				order = append(order, id)
			}
		}
		for _, id := range addedIDs {
			if !seen[id] {
				seen[id] = true
				order = append(order, id)
			}
		}
	}

	result := make([]row, 0, len(order))
	for position, id := range order {
		stored := byID[id]
		stored["rule_order"] = position
		result = append(result, stored)
	}
	if err := writeDocument(globalRulesDoc, result, revision+1); err != nil {
		return nil, err
	}
	return map[string]any{
		"version": revision + 1,
		"etag":    rulesETag(result),
		"added":   len(payload.Added),
		"updated": updatedCount,
		"deleted": len(deleted),
		// The ids assigned to `added`, in the same order, so the client can
		// attach them to its draft and use them as the base for the next patch.
		"ids": addedIDs,
	}, nil
}

// patchID decodes one id in a patch's deleted/order arrays. Action payloads are
// decoded JSON, so a number is float64; a string spelling is accepted too for
// hand-written clients.
func patchID(raw json.RawMessage) int64 {
	var value any
	if json.Unmarshal(raw, &value) != nil {
		return 0
	}
	switch typed := value.(type) {
	case float64:
		return floatToInt64(typed)
	case string:
		parsed, err := strconv.ParseInt(typed, 10, 64)
		if err == nil {
			return parsed
		}
	}
	return 0
}

func patchOrder(r row) int { return rowInt(r, "rule_order") }

// --- rule normalisation -------------------------------------------------------

// ruleStringColumns are the rule columns the editor round-trips as plain strings.
var ruleStringColumns = []string{
	"ip_version", "network", "protocol", "reject_method", "override_address",
	"override_port", "tls_fragment_fallback_delay", "tls_spoof", "tls_spoof_method", "strategy",
}

// ruleListColumns are the rule columns the editor round-trips as arrays.
var ruleListColumns = []string{
	"inbound_json", "domain_json", "domain_suffix_json", "domain_keyword_json",
	"domain_regex_json", "source_ip_cidr_json", "ip_cidr_json", "source_port_json",
	"source_port_range_json", "port_json", "port_range_json", "process_name_json",
	"process_path_json", "process_path_regex_json", "package_name_json",
	"package_name_regex_json", "network_type_json", "wifi_ssid_json", "wifi_bssid_json",
	"rule_set_json", "sniffers_json",
}

// ruleBoolColumns are the rule columns the editor round-trips as booleans.
var ruleBoolColumns = []string{
	"source_ip_is_private", "ip_is_private", "tls_fragment", "tls_record_fragment",
	"invert", "no_drop", "sniff_override_dest", "network_is_expensive",
}

// wireRules renders stored rows as the editor's rule objects. Both the column-shaped names
// (the old route mapper's STRING/LIST/BOOL field groups) and the shorthand the routing screen
// reads are present, so neither caller has to guess which spelling it got.
func wireRules(rows []row) []any {
	out := make([]any, 0, len(rows))
	for _, r := range rows {
		wire := map[string]any{
			"name":        rowString(r, "name"),
			"type":        ruleTypeToken(rowInt(r, "type")),
			"disabled":    rowBool(r, "disabled"),
			"action":      rowString(r, "action"),
			"outbound_id": rowIntOr(r, "outbound_id", OutboundDirect),
		}
		for _, column := range ruleStringColumns {
			wire[column] = rowString(r, column)
		}
		for _, column := range ruleListColumns {
			wire[column] = jsonList(rowString(r, column))
		}
		for _, column := range ruleBoolColumns {
			wire[column] = rowBool(r, column)
		}
		// The shorthand names the routing screen reads.
		if column, ok := shorthandColumn("domain"); ok {
			wire["domain"] = wire[column]
		}
		if column, ok := shorthandColumn("domain_suffix"); ok {
			wire["domain_suffix"] = wire[column]
		}
		if column, ok := shorthandColumn("ip_cidr"); ok {
			wire["ip_cidr"] = wire[column]
		}
		if column, ok := shorthandColumn("process_name"); ok {
			wire["process_name"] = wire[column]
		}
		if column, ok := shorthandColumn("network_type"); ok {
			wire["network_type"] = wire[column]
		}
		out = append(out, wire)
	}
	return out
}

// ruleTypes is the single source of truth for the RuleType id/token pairs
// (RuleType.kt). Order is irrelevant: both directions look entries up by key.
var ruleTypes = [...]struct {
	id    int
	token string
}{
	{ruleTypeSimpleAddrProxy, "simple_address_proxy"},
	{ruleTypeSimpleAddrBypass, "simple_address_bypass"},
	{ruleTypeSimpleAddrBlock, "simple_address_block"},
	{ruleTypeSimpleAddrWarp, "simple_address_warp_bypass"},
	{ruleTypeSimpleProcessNameProxy, "simple_process_name_proxy"},
	{ruleTypeSimpleProcessNameBypass, "simple_process_name_bypass"},
	{ruleTypeSimpleProcessNameBlock, "simple_process_name_block"},
	{ruleTypeSimpleProcessPathProxy, "simple_process_path_proxy"},
	{ruleTypeSimpleProcessPathBypass, "simple_process_path_bypass"},
	{ruleTypeSimpleProcessPathBlock, "simple_process_path_block"},
	{ruleTypeSimpleProcessNameWarpBypass, "simple_process_name_warp_bypass"},
	{ruleTypeSimpleProcessPathWarpBypass, "simple_process_path_warp_bypass"},
	{ruleTypeCustom, "custom"},
}

// ruleTypeToken is RuleType's token for an id (RuleType.values().firstOrNull { it.id == … }).
// An unknown id keeps the original fallback: custom.
func ruleTypeToken(id int) string {
	for _, entry := range ruleTypes {
		if entry.id == id {
			return entry.token
		}
	}
	return "custom"
}

// ruleTypeID resolves an editor token to its stored id. Unknown tokens stay
// custom and are reported as unknown so the caller can apply its own handling.
func ruleTypeID(token string) (int, bool) {
	for _, entry := range ruleTypes {
		if entry.token == token {
			return entry.id, true
		}
	}
	return ruleTypeCustom, false
}

// shorthandColumn maps the routing screen's short field names onto the stored columns.
func shorthandColumn(key string) (string, bool) {
	switch key {
	case "domain":
		return "domain_json", true
	case "domain_suffix":
		return "domain_suffix_json", true
	case "ip_cidr":
		return "ip_cidr_json", true
	case "process_name":
		return "process_name_json", true
	case "network_type":
		return "network_type_json", true
	}
	return "", false
}

// ruleListColumnOf maps ANY short list name that has a known column onto that column.
//
// The five names above are the ones the routing screen reads back as shorthand, but a writer
// can spell any of the twenty-one list conditions the short way. Only the columns are read
// again (Kotlin's RouteJsonStore, the config generator), so a short name stored verbatim is a
// condition that silently does not exist — it would build as a match-all rule.
func ruleListColumnOf(key string) (string, bool) {
	if column, ok := shorthandColumn(key); ok {
		return column, true
	}
	column := key + "_json"
	for _, known := range ruleListColumns {
		if known == column {
			return column, true
		}
	}
	return "", false
}

// storedJSONText recognises a list value that is already in the document's own
// spelling. A rule's `*_json` columns hold JSON text, and the backup restore hands
// those stored rows straight back (the container is filled from
// RouteDocuments.readTable), so re-marshalling the text would encode it twice:
// jsonList would then read a string where it expects an array and answer an empty
// list, dropping every condition the rule had — a rule whose only condition was a
// rule set would build as a match-all.
//
// Only a complete JSON array counts; anything else stays on the ordinary marshal
// path, so the editor's own arrays and a hand-written single value are unaffected.
func storedJSONText(value any) (string, bool) {
	text, ok := value.(string)
	if !ok {
		return "", false
	}
	trimmed := strings.TrimSpace(text)
	if !strings.HasPrefix(trimmed, "[") || !strings.HasSuffix(trimmed, "]") {
		return "", false
	}
	var items []any
	if json.Unmarshal([]byte(trimmed), &items) != nil {
		return "", false
	}
	encoded, err := json.Marshal(items)
	if err != nil {
		return "", false
	}
	return string(encoded), true
}

// ruleRowFromWire turns one editor rule into a stored row.
//
// [preserve] carries the row this rule already had (nil for a new one): every column the
// editor does not send is copied from it rather than reset, so a rule with port ranges,
// keyword lists or TLS options does not come back with those conditions wiped. A
// `*_json` value may be the editor's array or the JSON text the document already
// stores; storedJSONText keeps the second from being encoded twice.
//
// There is no profile partition any more; the caller assigns `id` and `rule_order`.
func ruleRowFromWire(order int, rule map[string]any, preserve row) row {
	out := row{}
	for key, value := range preserve {
		if key == "__current" {
			continue
		}
		out[key] = value
	}
	for key, value := range rule {
		switch key {
		case "name", "action":
			out[key] = fmt.Sprint(value)
		case "type":
			if token, ok := value.(string); ok {
				ruleType, known := ruleTypeID(token)
				if !known && token != "" {
					// An unknown token is a custom rule, matching the old route mapper.
					ruleType = ruleTypeCustom
				}
				out["type"] = ruleType
			} else {
				out["type"] = intOf(value)
			}
		case "disabled", "invert", "no_drop", "sniff_override_dest", "network_is_expensive",
			"tls_fragment", "tls_record_fragment", "source_ip_is_private", "ip_is_private":
			out[key] = boolOf(value)
		case "outbound_id":
			out[key] = int64Of(value)
		default:
			if strings.HasSuffix(key, "_json") {
				if encoded, ok := storedJSONText(value); ok {
					out[key] = encoded
					continue
				}
				if encoded, err := json.Marshal(value); err == nil {
					out[key] = string(encoded)
				}
				continue
			}
			if column, ok := ruleListColumnOf(key); ok {
				if encoded, ok := storedJSONText(value); ok {
					out[column] = encoded
					continue
				}
				if encoded, err := json.Marshal(value); err == nil {
					out[column] = string(encoded)
				}
				continue
			}
			out[key] = value
		}
	}
	out["rule_order"] = order
	return out
}
