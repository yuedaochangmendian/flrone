// The profile merge action: N stored sing-box documents in, one merged
// document out (the Flrone slice of Bettbox's `mergeProfiles`).
//
// In Bettbox every profile carries a whole config, so a merge combines the
// configs' sections. In Flrone the same data lives in `profiles.json` profile
// rows: a `custom`/`fullconfig` row wraps a whole sing-box document in its
// `config` member, and any other row's `outbound_json` is one sing-box
// outbound. Both are "the profile's stored sing-box document" here:
//
//   - custom + subtype "fullconfig" -> the parsed `config` member (a whole
//     document, which is where `route`/`dns`/`inbounds` can exist);
//   - custom + subtype "outbound"  -> `{outbounds:[<the config member>]}`;
//   - anything else                -> `{outbounds:[<the outbound_json>]}`.
//
// The merged document is a whole config: `outbounds` combine (unique tags, a
// collision suffixes `-2`/`-3` and the later copy's references are rewritten),
// `route.rules` and `route.rule_set` dedupe (rules by canonical bytes, rule
// sets by tag) in input order, and every other top-level section — `dns`,
// `inbounds`, `log`, … — is kept from the first profile that declares it. A
// later profile's differing value for a kept section is not dropped silently:
// it earns a warning naming both profiles. Sections only a later profile
// declares are unioned in (that is the trivially safe half of "keep the first
// profile's dns/inbounds").
//
// Ownership (ADR 0005/0006): Dart owns profiles.json and is the only writer;
// this action reads it through the same helpers every other profile consumer
// uses and never writes a row. Naming the merged profile is Dart's job too —
// the wire accepts a `name` for symmetry with the caller's request and
// deliberately ignores it.
//
// Wire shape (the Dart ActionMethod member IS the wire name):
//
//	profileMerge {"ids":[3,7],"name":"Merged"}
//	  -> {"supported":true,"json":"<merged document>","warnings":[…],
//	      "outbounds":N,"rules":M}
//	  -> {"supported":false,"reason":"…"}        (fewer than two ids, an
//	                                              unknown id, a non-object
//	                                              document, a malformed
//	                                              section)
//
// A refusal is a *successful* action answering supported:false, the codec's
// normal refusal shape, so the caller can tell "these profiles cannot be
// merged" from "the kernel did not answer" (a non-zero action code). The
// `json` field is MarshalCanonicalJSON output — deterministic key order, so a
// test can byte-pin the merge and two merges of the same input are identical.
package mobile

import (
	"encoding/json"
	"errors"
	"fmt"
	"sort"
	"strings"
)

const profileMergeMethod Method = "profileMerge"

func init() {
	register(profileMergeMethod, handleProfileMerge)
}

// profileMergeRequest is the merge payload. Name is accepted and unused: the
// merged document has no name field, and the created profile's name is Dart's
// (it writes profiles.json).
type profileMergeRequest struct {
	IDs  []int64 `json:"ids"`
	Name string  `json:"name,omitempty"`
}

// profileMergeResult is the merge reply. Supported:false refusals carry a
// reason and nothing else; a successful merge always carries json, outbounds
// and rules, and warnings when something was renamed or dropped.
type profileMergeResult struct {
	Supported bool     `json:"supported"`
	JSON      string   `json:"json,omitempty"`
	Reason    string   `json:"reason,omitempty"`
	Warnings  []string `json:"warnings,omitempty"`
	Outbounds int      `json:"outbounds,omitempty"`
	Rules     int      `json:"rules,omitempty"`
}

func handleProfileMerge(raw json.RawMessage) (any, error) {
	if len(raw) == 0 || string(raw) == "null" {
		return nil, errors.New("profile.merge: missing payload")
	}
	var request profileMergeRequest
	if err := json.Unmarshal(raw, &request); err != nil {
		return nil, fmt.Errorf("profile.merge: parse payload: %w", err)
	}
	document, err := readProfilesDocument()
	if err != nil {
		return nil, fmt.Errorf("profile.merge: %w", err)
	}
	return profileMergeRows(document, request.IDs), nil
}

// profileMergeRows resolves ids against the profiles document and merges. It
// is the action's whole decision surface, split from the I/O so the tests can
// drive it with documents they build.
func profileMergeRows(document *profilesDocument, ids []int64) any {
	// A repeated id would merge a profile with itself; the first occurrence
	// wins, so the reply never depends on how the caller built the list.
	seen := map[int64]bool{}
	unique := make([]int64, 0, len(ids))
	for _, id := range ids {
		if seen[id] {
			continue
		}
		seen[id] = true
		unique = append(unique, id)
	}
	if len(unique) < 2 {
		return profileMergeResult{
			Supported: false,
			Reason:    "a merge needs at least two different profile ids",
		}
	}
	documents := make([]map[string]any, 0, len(unique))
	for _, id := range unique {
		merged, refusal := profileMergeRowDocument(document.Profiles, id)
		if refusal != "" {
			return profileMergeResult{Supported: false, Reason: refusal}
		}
		documents = append(documents, merged)
	}
	result, err := profileMergeDocuments(unique, documents)
	if err != nil {
		// Unreachable in practice: every value came out of a decoded JSON
		// document, so the canonical encoder cannot reject them. A refusal
		// keeps the reply shaped even for a codec defect.
		return profileMergeResult{
			Supported: false,
			Reason:    "the merged document cannot be encoded: " + err.Error(),
		}
	}
	return result
}

// profileMergeRowDocument resolves one row's stored sing-box document. The
// refusal string is empty on success; a *string-shaped second return keeps the
// "found but refused" and "not found" cases in one signature.
func profileMergeRowDocument(rows []row, id int64) (map[string]any, string) {
	var profileRow row
	found := false
	for _, candidate := range rows {
		if rowInt64(candidate, "id") == id {
			profileRow = candidate
			found = true
			break
		}
	}
	if !found {
		return nil, fmt.Sprintf("unknown profile id %d", id)
	}
	stored := rowString(profileRow, "outbound_json")
	if strings.TrimSpace(stored) == "" {
		return nil, fmt.Sprintf("profile %d has an empty stored document", id)
	}
	if strings.TrimSpace(rowString(profileRow, "type")) != "custom" {
		object, refusal := profileMergeParseObject(stored, id, "stored document")
		if refusal != "" {
			return nil, refusal
		}
		return map[string]any{"outbounds": []any{object}}, ""
	}
	wrapper, refusal := profileMergeParseObject(stored, id, "stored document")
	if refusal != "" {
		return nil, refusal
	}
	switch subtype := strings.TrimSpace(configJSONString(wrapper, "subtype")); subtype {
	case configCustomFullConfig:
		return profileMergeParseObject(configJSONString(wrapper, "config"), id, "full config")
	case configCustomOutbound:
		object, refusal := profileMergeParseObject(configJSONString(wrapper, "config"), id, "custom outbound")
		if refusal != "" {
			return nil, refusal
		}
		return map[string]any{"outbounds": []any{object}}, ""
	default:
		return nil, fmt.Sprintf(
			"profile %d: custom subtype %q is neither %q nor %q",
			id, subtype, configCustomOutbound, configCustomFullConfig,
		)
	}
}

// profileMergeParseObject reads one JSON object strictly, then leniently (the
// same org.json tolerance the stored reader uses). Unlike configCustomObject —
// whose empty object on failure is the caller's "not a config" — a merge must
// refuse instead of merging nothing, so the failure is a reason.
func profileMergeParseObject(text string, id int64, what string) (map[string]any, string) {
	if object, ok := configDecodeJSONObject(text); ok {
		return object, ""
	}
	if object, ok := configLenientJSONObject(text); ok {
		return object, ""
	}
	return nil, fmt.Sprintf("profile %d: %s is not a JSON object", id, what)
}

// profileMergeDocuments merges the resolved documents in input order. It is
// deterministic twice over: the section pass walks each document's keys
// sorted (a Go map's iteration order must not steer a warning), and the reply
// is MarshalCanonicalJSON output.
func profileMergeDocuments(ids []int64, documents []map[string]any) (profileMergeResult, error) {
	var warnings []string
	warn := func(format string, args ...any) {
		warnings = append(warnings, fmt.Sprintf(format, args...))
	}
	refusal := func(format string, args ...any) (profileMergeResult, error) {
		return profileMergeResult{Supported: false, Reason: fmt.Sprintf(format, args...)}, nil
	}

	// Pass 1 — per document: unique tags with `-2`/`-3` suffixes, then the
	// document's own references rewritten to the tags it renamed. A rename is
	// recorded per document on purpose: two profiles that both use the tag
	// "proxy" keep the first and suffix the second, and each one's internal
	// references mean its own copy — rewriting the merged tree with one map
	// would repoint the first profile's selector at the second's outbound.
	mergedOutbounds := []any{}
	taken := map[string]bool{}
	for index, document := range documents {
		id := ids[index]
		renames := map[string]string{}
		raw, present := document["outbounds"]
		if present {
			list, ok := raw.([]any)
			if !ok {
				return refusal("profile %d: %q is not an array", id, "outbounds")
			}
			for position, item := range list {
				object, ok := item.(map[string]any)
				if !ok {
					return refusal("profile %d: outbound entry %d is not an object", id, position)
				}
				tag := configJSONString(object, "tag")
				if strings.TrimSpace(tag) == "" {
					tag = fmt.Sprintf("node-%d", id)
					if position > 0 {
						tag = fmt.Sprintf("%s-%d", tag, position)
					}
					object["tag"] = tag
					warn("profile %d: outbound %d has no tag; it was named %q", id, position, tag)
				}
				if taken[tag] {
					original := tag
					for suffix := 2; taken[tag]; suffix++ {
						tag = fmt.Sprintf("%s-%d", original, suffix)
					}
					object["tag"] = tag
					renames[original] = tag
					warn("outbound tag %q from profile %d collides with an earlier profile; it was renamed to %q",
						original, id, tag)
				}
				taken[tag] = true
				profileMergeRewriteValue(object, renames, false)
				mergedOutbounds = append(mergedOutbounds, object)
			}
		}
		// The rest of the document can reference its own outbounds too: a
		// route rule's target, the route's `final`, a DNS server's `detour`.
		// Rewriting here, before the sections merge, is what keeps each
		// document's references pointing at its own copies.
		if route, ok := document["route"].(map[string]any); ok {
			profileMergeRewriteValue(route, renames, true)
		}
		if dns, ok := document["dns"].(map[string]any); ok {
			profileMergeRewriteValue(dns, renames, false)
		}
	}

	// Pass 2 — the sections. Outbounds are assembled above; `route` merges its
	// two arrays; every other top-level key is first-declared-wins with a
	// conflict warning, and a section only a later profile declares is unioned
	// in unchanged.
	merged := map[string]any{}
	owners := map[string]int64{}
	var route *profileMergeRoute
	for index, document := range documents {
		id := ids[index]
		keys := make([]string, 0, len(document))
		for key := range document {
			if key == "outbounds" || key == "route" {
				continue
			}
			keys = append(keys, key)
		}
		sort.Strings(keys)
		for _, key := range keys {
			value := document[key]
			owner, kept := owners[key]
			if !kept {
				merged[key] = value
				owners[key] = id
				continue
			}
			if profileMergeSameJSON(merged[key], value) {
				continue
			}
			warn("profile %d: top-level %q differs from profile %d's; profile %d's was kept",
				id, key, owner, owner)
		}
		rawRoute, present := document["route"]
		if !present {
			continue
		}
		routeObject, ok := rawRoute.(map[string]any)
		if !ok {
			return refusal("profile %d: %q is not an object", id, "route")
		}
		if route == nil {
			route = &profileMergeRoute{}
		}
		if refusalText := route.merge(routeObject, id, warn); refusalText != "" {
			return profileMergeResult{Supported: false, Reason: refusalText}, nil
		}
	}

	if _, present := merged["inbounds"]; !present {
		warn("no profile declares inbounds; the merged profile will not accept connections until an inbound is added")
	}
	if route != nil {
		merged["route"] = route.object
	}
	merged["outbounds"] = mergedOutbounds

	encoded, err := MarshalCanonicalJSON(merged)
	if err != nil {
		return profileMergeResult{}, fmt.Errorf("profile.merge: encode the merged document: %w", err)
	}
	ruleCount := 0
	if route != nil {
		ruleCount = len(route.rules())
	}
	return profileMergeResult{
		Supported: true,
		JSON:      string(encoded),
		Warnings:  warnings,
		Outbounds: len(mergedOutbounds),
		Rules:     ruleCount,
	}, nil
}

// profileMergeRoute accumulates the merged `route` object. The first profile
// that declares one donates the singleton keys (`final`,
// `auto_detect_interface`, …); every profile's `rules` and `rule_set` append
// in input order, deduplicated — rules by canonical bytes (they carry no tag),
// rule sets by tag. A later profile's differing singleton earns a warning
// instead of a silent drop, exactly like the top-level sections.
type profileMergeRoute struct {
	object       map[string]any
	owner        int64
	seenRules    map[string]string
	seenRuleSets map[string]string
}

func (r *profileMergeRoute) rules() []any {
	rules, _ := r.object["rules"].([]any)
	return rules
}

func (r *profileMergeRoute) merge(source map[string]any, id int64, warn func(string, ...any)) string {
	first := r.object == nil
	if first {
		r.object = map[string]any{}
		// The first route's scalar keys (final, auto_detect_interface, …) are
		// part of the merged route; only the two lists are rebuilt below.
		for key, value := range source {
			if key != "rules" && key != "rule_set" {
				r.object[key] = value
			}
		}
		r.owner = id
		r.seenRules = map[string]string{}
		r.seenRuleSets = map[string]string{}
	} else {
		keys := make([]string, 0, len(source))
		for key := range source {
			if key == "rules" || key == "rule_set" {
				continue
			}
			keys = append(keys, key)
		}
		sort.Strings(keys)
		for _, key := range keys {
			if existing, kept := r.object[key]; kept {
				if profileMergeSameJSON(existing, source[key]) {
					continue
				}
				warn("profile %d: route %q differs from profile %d's; profile %d's was kept",
					id, key, r.owner, r.owner)
				continue
			}
			r.object[key] = source[key]
		}
	}
	if refusal := r.mergeList(source, "rules", id, r.seenRules, false, warn); refusal != "" {
		return refusal
	}
	return r.mergeList(source, "rule_set", id, r.seenRuleSets, true, warn)
}

// mergeList appends one of the two deduplicated arrays. A `rule_set` entry is
// identified by its `tag`; a rule by its canonical bytes.
func (r *profileMergeRoute) mergeList(
	source map[string]any,
	key string,
	id int64,
	seen map[string]string,
	byTag bool,
	warn func(string, ...any),
) string {
	raw, present := source[key]
	if !present {
		return ""
	}
	list, ok := raw.([]any)
	if !ok {
		return fmt.Sprintf("profile %d: route %q is not an array", id, key)
	}
	// Re-slice into an own array so the appends cannot alias the caller's
	// document.
	merged := append([]any{}, r.rulesOf(key)...)
	for position, item := range list {
		object, ok := item.(map[string]any)
		if !ok {
			return fmt.Sprintf("profile %d: route %q entry %d is not an object", id, key, position)
		}
		identity := ""
		if byTag {
			if tag := strings.TrimSpace(configJSONString(object, "tag")); tag != "" {
				identity = "tag:" + tag
			}
		}
		if identity == "" {
			identity = "bytes:" + profileMergeCanonical(object)
		}
		canonical := profileMergeCanonical(object)
		if previous, duplicate := seen[identity]; duplicate {
			// A rule_set shares its tag but not its body: keep the first and
			// say so instead of silently choosing one. Rules are keyed by
			// their canonical bytes, so a duplicate there is identical.
			if byTag && previous != canonical {
				warn("profile %d: route %q entry %q differs from the earlier one; the earlier entry was kept",
					id, key, strings.TrimSpace(configJSONString(object, "tag")))
			}
			continue
		}
		seen[identity] = canonical
		merged = append(merged, object)
	}
	r.object[key] = merged
	return ""
}

func (r *profileMergeRoute) rulesOf(key string) []any {
	list, _ := r.object[key].([]any)
	return list
}

// profileMergeRewriteValue rewrites one object tree's references to renamed
// outbound tags. The key set is the one a sing-box document uses:
// `detour` (dialer/rule-set http client) and `outbound` (a route rule's
// target) are outbound tags wherever they appear, `outbounds` arrays inside
// outbound objects are selector/urltest/chain member lists, `default` on a
// group outbound names a member, and `final` is only rewritten on the route
// object itself — dns `final` names a DNS server, not an outbound, so a
// generic rewrite would corrupt it.
func profileMergeRewriteValue(value any, renames map[string]string, isRouteObject bool) {
	object, ok := value.(map[string]any)
	if !ok {
		if list, ok := value.([]any); ok {
			for _, child := range list {
				profileMergeRewriteValue(child, renames, false)
			}
		}
		return
	}
	renameString := func(key string) {
		if current, present := object[key]; present {
			if text, ok := current.(string); ok {
				if final, found := renames[text]; found {
					object[key] = final
				}
			}
		}
	}
	renameString("detour")
	renameString("outbound")
	if members, present := object["outbounds"]; present {
		if list, ok := members.([]any); ok {
			for index, member := range list {
				if text, ok := member.(string); ok {
					if final, found := renames[text]; found {
						list[index] = final
					}
				}
			}
		}
	}
	if _, isGroup := object["outbounds"]; isGroup {
		renameString("default")
	}
	if isRouteObject {
		renameString("final")
	}
	for _, child := range object {
		profileMergeRewriteValue(child, renames, false)
	}
}

// profileMergeSameJSON compares two decoded values by their canonical bytes,
// so an equal section that arrived through a different key order or spacing
// does not read as a conflict.
func profileMergeSameJSON(left, right any) bool {
	return profileMergeCanonical(left) == profileMergeCanonical(right)
}

func profileMergeCanonical(value any) string {
	encoded, err := MarshalCanonicalJSON(value)
	if err != nil {
		// Decoded JSON values always encode; a failure must not read as
		// "equal", so the sides compare unequal by construction.
		return fmt.Sprintf("unencodable:%v", err)
	}
	return string(encoded)
}
