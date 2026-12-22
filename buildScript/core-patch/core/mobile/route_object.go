// Native sing-box route document (t10).
//
// The routing surface is one sing-box `route` object, owned by the kernel:
//
//	documents/route_object.json = {version, name, route, revision}
//
// `route` is the native sing-box route object — rule_set providers (inline /
// local / remote), native rules with every route action and condition, `final`,
// `default_domain_resolver` and `default_domain_match_strategy`. There is no
// Throne rule-row format and no alias mapping here: the old
// retired `global_route_rules.json` table is not read, written or migrated by this
// document (future-only).
//
// The kernel's own option types validate the document: a rule action or
// condition the pinned core does not implement is refused at save time instead
// of being emitted into a config that cannot start. Legacy geo conditions
// (`geoip` / `geosite` / `source_geoip`) are refused explicitly — geo and ASN
// data is used through rule_set providers, not rule fields.
package mobile

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/sagernet/sing-box/option"
	sjson "github.com/sagernet/sing/common/json"
)

const routeObjectDocumentName = "route_object"

// routeObjectMaxBytes bounds one saved document. The rule table allowed ~200 KB
// for 200 rows; a native route with inline providers stays well under this.
const routeObjectMaxBytes = 512 * 1024

// routeObjectKeys are the top-level keys the app accepts. Everything else is
// refused: the document is a future-only surface, not a place to smuggle a
// retired option.
var routeObjectKeys = map[string]bool{
	"rules":                         true,
	"rule_set":                      true,
	"final":                         true,
	"default_domain_resolver":       true,
	"default_domain_match_strategy": true,
}

// routeLegacyKeys are the keys a hand-written document must not rely on: the
// legacy geo conditions the core keeps only for migration, and fields the pinned
// kernel does not have at all. Refusing them here keeps a document from producing
// a config the kernel will not decode.
var routeLegacyKeys = map[string]bool{
	"geoip":                        true,
	"geosite":                      true,
	"source_geoip":                 true,
	"rule_set_ipcidr_match_source": true,
	// The kernel spells this as the `sniff-override-destination` action; there is
	// no override_destination field on a rule action.
	"override_destination": true,
}

// routeProfile is one named routing table. Upstream keeps several and selects
// with `current_route_id`; the library is the single source of truth, so the
// active table is never duplicated into a second document.
type routeProfile struct {
	ID    int64          `json:"id"`
	Name  string         `json:"name"`
	Route map[string]any `json:"route"`
}

// routeObjectDocument is the on-disk envelope. Version 2 holds the `profiles`
// library; version 1 (and version 0, which the old reader accepted the same
// way) held one bare `route`, which readRouteLibraryAt maps in memory to the
// single default profile and migrateRouteObjectLibraryAt rewrites as version 2.
type routeObjectDocument struct {
	Version  int            `json:"version"`
	Name     string         `json:"name"`
	Route    map[string]any `json:"route"`
	Profiles []routeProfile `json:"profiles"`
	Revision uint64         `json:"revision"`
}

const (
	routeObjectVersion            = 2
	routeObjectDefaultProfileID   = 1
	routeObjectDefaultProfileName = "Default"
)

// routeCurrentID reads `current_route_id`. A missing settings document answers 0,
// which selects the first profile.
func routeCurrentID() int64 {
	rows, _, err := readDocument(settingsDocumentName)
	if err != nil {
		return 0
	}
	return configSettingLongValue(settingsRowsByKey(rows), "current_route_id")
}

// selectRouteProfile picks the profile the setting names, else the first one.
// An empty library answers a nil route so the caller applies defaults.
func selectRouteProfile(profiles []routeProfile, current int64) map[string]any {
	if len(profiles) == 0 {
		return nil
	}
	for _, profile := range profiles {
		if profile.ID == current {
			return profile.Route
		}
	}
	return profiles[0].Route
}

// readRouteLibraryAt loads every profile. A missing file answers an empty library
// at revision 0. A version-1 document (one bare `route`) is read as a one-profile
// library so an upgrading device keeps its route; startup rewrites it through
// migrateRouteObjectLibraryAt. A version newer than this build is refused, not
// downgraded.
func readRouteLibraryAt(dir string) ([]routeProfile, uint64, error) {
	data, err := os.ReadFile(routeObjectPath(dir))
	if errors.Is(err, os.ErrNotExist) {
		return nil, 0, nil
	}
	if err != nil {
		return nil, 0, err
	}
	var doc routeObjectDocument
	if err := json.Unmarshal(data, &doc); err != nil {
		return nil, 0, fmt.Errorf("read %s.json: %w", routeObjectDocumentName, err)
	}
	if doc.Version > routeObjectVersion {
		return nil, 0, fmt.Errorf("%s.json has version %d, this build reads %d", routeObjectDocumentName, doc.Version, routeObjectVersion)
	}
	if doc.Version < routeObjectVersion {
		route := doc.Route
		if route == nil {
			route = map[string]any{}
		}
		return []routeProfile{{
			ID:    routeObjectDefaultProfileID,
			Name:  routeObjectDefaultProfileName,
			Route: route,
		}}, doc.Revision, nil
	}
	return doc.Profiles, doc.Revision, nil
}

// migrateRouteObjectLibraryAt rewrites a version-1 `route_object.json` (one
// bare `route`) as the version-2 library, preserving its revision: a migration
// is not an edit. It holds the same route document lock as the other route
// writers, so a concurrent writer sees one whole rewrite, and a second run
// finds version 2 and changes nothing. An absent, current, newer or unparseable
// file is left alone — the read path owns reporting those.
func migrateRouteObjectLibraryAt(dir string) error {
	path := routeObjectPath(dir)
	if _, err := os.Stat(path); err != nil {
		return nil
	}
	release := lockRouteObjectDocumentAt(dir)
	defer release()
	routeStoreMu.Lock()
	defer routeStoreMu.Unlock()
	data, err := os.ReadFile(path)
	if err != nil {
		return nil
	}
	var doc routeObjectDocument
	if err := json.Unmarshal(data, &doc); err != nil {
		return nil
	}
	if doc.Version >= routeObjectVersion {
		return nil
	}
	route := doc.Route
	if route == nil {
		route = map[string]any{}
	}
	return writeRouteLibraryAt(dir, []routeProfile{{
		ID:    routeObjectDefaultProfileID,
		Name:  routeObjectDefaultProfileName,
		Route: route,
	}}, doc.Revision)
}

// routeObjectPath is `<documents>/route_object.json`.
func routeObjectPath(dir string) string {
	return filepath.Join(dir, routeObjectDocumentName+".json")
}

// readRouteObjectAt loads the native route document. A missing file answers
// nil at revision 0; the caller decides whether defaults apply.
func readRouteObjectAt(dir string) (map[string]any, uint64, error) {
	return readRouteObjectSelectedAt(dir, routeCurrentID())
}

// readRouteObjectSelectedAt selects with an id the caller already holds. A build
// has just loaded the settings document, so re-reading it here to learn
// current_route_id would read the same file twice per build.
func readRouteObjectSelectedAt(dir string, current int64) (map[string]any, uint64, error) {
	profiles, revision, err := readRouteLibraryAt(dir)
	if err != nil {
		return nil, 0, err
	}
	route := selectRouteProfile(profiles, current)
	if route == nil {
		return nil, revision, nil
	}
	return route, revision, nil
}

func readRouteObject() (map[string]any, uint64, error) {
	dir, err := documentsDir()
	if err != nil {
		return nil, 0, err
	}
	return readRouteObjectAt(dir)
}

// writeRouteObject replaces the document atomically with the same durability
// order as writeDocument: fsync the bytes, rename, best-effort fsync the
// directory.
func writeRouteObject(route map[string]any, revision uint64) error {
	dir, err := documentsDir()
	if err != nil {
		return err
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	// Replace only the selected profile: the other tables in the library are
	// untouched, so switching back finds them exactly as they were saved.
	profiles, _, err := readRouteLibraryAt(dir)
	if err != nil {
		return err
	}
	current := routeCurrentID()
	if len(profiles) == 0 {
		profiles = []routeProfile{{ID: current, Name: routeObjectDefaultProfileName, Route: route}}
	} else {
		index := 0
		for i, profile := range profiles {
			if profile.ID == current {
				index = i
				break
			}
		}
		profiles[index].Route = route
	}
	return writeRouteLibraryAt(dir, profiles, revision)
}

// writeRouteLibrary replaces the whole library from the live documents directory.
func writeRouteLibrary(profiles []routeProfile, revision uint64) error {
	dir, err := documentsDir()
	if err != nil {
		return err
	}
	return writeRouteLibraryAt(dir, profiles, revision)
}

// writeRouteLibraryAt is the one atomic writer: fsync the bytes, rename, then a
// best-effort directory fsync, the same durability order as writeDocument.
func writeRouteLibraryAt(dir string, profiles []routeProfile, revision uint64) error {
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	encodedProfiles := make([]any, 0, len(profiles))
	for _, profile := range profiles {
		encodedProfiles = append(encodedProfiles, map[string]any{
			"id":    profile.ID,
			"name":  profile.Name,
			"route": profile.Route,
		})
	}
	payload, err := MarshalCanonicalJSON(map[string]any{
		"version":  routeObjectVersion,
		"name":     routeObjectDocumentName,
		"profiles": encodedProfiles,
		"revision": revision,
	})
	if err != nil {
		return err
	}
	path := routeObjectPath(dir)
	temp, err := os.CreateTemp(dir, routeObjectDocumentName+".json.*.tmp")
	if err != nil {
		return err
	}
	tempName := temp.Name()
	if _, err := temp.Write(payload); err != nil {
		temp.Close()
		os.Remove(tempName)
		return err
	}
	if err := syncDocumentFile(temp); err != nil {
		temp.Close()
		os.Remove(tempName)
		return err
	}
	if err := temp.Close(); err != nil {
		os.Remove(tempName)
		return err
	}
	if err := renameDocument(tempName, path); err != nil {
		os.Remove(tempName)
		return err
	}
	_ = syncDocumentDir(dir)
	return nil
}

func lockRouteObjectDocument() func() {
	dir, err := documentsDir()
	if err != nil {
		return func() {}
	}
	return lockRouteObjectDocumentAt(dir)
}

func lockRouteObjectDocumentAt(dir string) func() {
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return func() {}
	}
	release, locked := acquireDocumentLock(routeObjectPath(dir) + ".lock")
	if !locked {
		return func() {}
	}
	return release
}

// routeObjectETag is the digest of the canonical route object: the same value
// every client sees for the same document.
func routeObjectETag(route map[string]any) string {
	encoded, err := MarshalCanonicalJSON(route)
	if err != nil {
		return ""
	}
	sum := sha256.Sum256(encoded)
	return hex.EncodeToString(sum[:])
}

func routeObjectPayload(route map[string]any, revision uint64) map[string]any {
	return map[string]any{
		"route":   route,
		"version": revision,
		"etag":    routeObjectETag(route),
	}
}

// staleRouteObjectError is the typed refusal of a save built on an older
// revision. The payload shape matches the rule table's stale refusal, so a
// client can reuse its reload-and-reapply path.
type staleRouteObjectError struct {
	baseVersion uint64
	current     uint64
	etag        string
}

func (e *staleRouteObjectError) Error() string {
	return "stale route object view: baseVersion=" + formatUint(e.baseVersion) +
		", current=" + formatUint(e.current) + ", etag=" + e.etag +
		"; reload getRouteObject and reapply your edit"
}

func (e *staleRouteObjectError) payload() map[string]any {
	return map[string]any{
		"error":   e.Error(),
		"kind":    "stale",
		"version": e.current,
		"etag":    e.etag,
	}
}

func formatUint(value uint64) string {
	return fmt.Sprintf("%d", value)
}

// remoteRuleSetProvider is the one remote provider shape. The default table and
// a preset-seeded table both use it, so the mirror choice is applied in one place.
func remoteRuleSetProvider(catalog simpleRuleSetCatalog, tag string) map[string]any {
	return map[string]any{
		"type":   "remote",
		"tag":    tag,
		"format": "binary",
		"url":    defaultRuleSetURL(catalog, tag),
	}
}

// defaultRouteResolver is the resolver both seeded route tables start from;
// the build fills in the setting's outbound-domain strategy when it names none.
func defaultRouteResolver() map[string]any {
	return map[string]any{"server": tagDNSRemote}
}

// defaultRouteObject is the native route the app starts from: the bundled
// private / CN split, the QUIC reject and the DNS policy rules the routing
// screen used to seed through the Throne table, expressed as native rules and
// providers. Provider URLs come from the installed srslist.h catalog; a name
// the catalog does not carry falls back to the pinned bett-rules URL layout.
func defaultRouteObject(catalog simpleRuleSetCatalog) map[string]any {
	providers := make([]any, 0, 8)
	for _, tag := range []string{
		"geosite-private",
		"geosite-cn",
		"geosite-geolocation-cn",
		"geoip-cn",
	} {
		providers = append(providers, remoteRuleSetProvider(catalog, tag))
	}
	rules := []any{
		map[string]any{"action": "sniff"},
		map[string]any{"protocol": "dns", "action": "hijack-dns"},
		map[string]any{"inbound": tagDNSIn, "action": "reject"},
		map[string]any{"action": "reject", "network": "udp", "port": []any{443}, "protocol": "quic"},
		map[string]any{"action": "route", "outbound": "direct", "ip_is_private": true},
		map[string]any{"action": "route", "outbound": "direct", "rule_set": []any{"geosite-private"}},
		// No `resolve` rule. The pinned kernel makes a failed lookup FATAL
		// (route.go:1158-1160 returns the error; the pre-match path turns it into
		// PreMatchReject at :573-578, the match path into a fatalErr at :901-905),
		// and it has no tolerant resolve: `match_only` only redirects a SUCCESS to
		// CacheIPs, its error check comes first. Naming a `server` would not help
		// (a failure is still fatal) and would be worse under `use_dns_object`,
		// where none of the builder's DNS tags exist and the kernel refuses the
		// whole route object at startup. So a DNS failure on a domain destination
		// dropped the connection instead of falling through to `final`. Without
		// the rule `geoip-cn` still matches IP destinations (rule_item_cidr.go:
		// 88-90); a domain only geoip-cn would have caught now falls to
		// `final: proxy`, which is a mis-route rather than a disconnection.
		map[string]any{"action": "route", "outbound": "direct", "rule_set": []any{"geosite-cn", "geosite-geolocation-cn", "geoip-cn"}},
		// No AI-domain rule: routing them to `proxy` is exactly what `final`
		// already does, so the rule changed nothing and its rule-set was a
		// download every install paid for. The `geosite-category-ai-!cn` set is
		// still what the bundled Split_CN_Direct preset uses.
	}
	return map[string]any{
		"rules":                   rules,
		"rule_set":                providers,
		"final":                   "proxy",
		"default_domain_resolver": defaultRouteResolver(),
	}
}

const defaultRuleSetCommit = "6c94c585ffd997c9748508fad991c39377c6e333"

// defaultRuleSetURL resolves one bundled catalog name, falling back to the
// pinned bett-rules layout the catalog was generated from.
func defaultRuleSetURL(catalog simpleRuleSetCatalog, tag string) string {
	if url, ok := catalog.URLOf(tag); ok && strings.TrimSpace(url) != "" {
		return url
	}
	kind := "geosite"
	name := tag
	if strings.HasPrefix(tag, "geoip-") {
		kind = "geoip"
		name = strings.TrimPrefix(tag, "geoip-")
	} else {
		name = strings.TrimPrefix(tag, "geosite-")
	}
	return "https://raw.githubusercontent.com/appshubcc/bett-rules/" + defaultRuleSetCommit +
		"/geo/" + kind + "/" + name + ".srs"
}

// readRouteObjectForBuild loads the document a config build must use. A missing
// document is the default native route; the old global_route_rules table is
// deliberately not consulted.
func readRouteObjectForBuild(catalog simpleRuleSetCatalog, current int64) (map[string]any, error) {
	dir, err := documentsDir()
	if err != nil {
		return nil, err
	}
	route, _, err := readRouteObjectSelectedAt(dir, current)
	if err != nil {
		return nil, err
	}
	if route == nil {
		route = defaultRouteObject(catalog)
	}
	if err := normalizeRouteObject(route); err != nil {
		return nil, err
	}
	return route, nil
}

// normalizeRouteObject validates one native route object and returns it
// unchanged. The pinned core is the validator: the object is decoded through
// option.RouteOptions, so an unknown action, condition or provider shape is
// refused here rather than at core start.
func normalizeRouteObject(route map[string]any) error {
	if route == nil {
		return errors.New("route object is not an object")
	}
	for key := range route {
		if !routeObjectKeys[key] {
			return fmt.Errorf("route object has an unsupported key %q", key)
		}
	}
	if err := rejectLegacyRouteKeys(route, "route"); err != nil {
		return err
	}
	// Structural provider checks run before the core decode so the form gets the
	// field-level reason (a remote provider without a URL) instead of the
	// decoder's derived complaint about a missing format.
	providers, err := routeObjectProviderTags(route)
	if err != nil {
		return err
	}
	if err := routeObjectCheckRuleSets(route["rules"], providers); err != nil {
		return err
	}
	encoded, err := MarshalCanonicalJSON(route)
	if err != nil {
		return fmt.Errorf("route object: %w", err)
	}
	if len(encoded) > routeObjectMaxBytes {
		return fmt.Errorf("route object is larger than %d bytes", routeObjectMaxBytes)
	}
	var options option.RouteOptions
	if err := sjson.UnmarshalContext(context.Background(), encoded, &options); err != nil {
		return fmt.Errorf("route object: %w", err)
	}
	return nil
}

func rejectLegacyRouteKeys(value any, path string) error {
	switch typed := value.(type) {
	case map[string]any:
		for key, child := range typed {
			if routeLegacyKeys[key] {
				return fmt.Errorf("route object at %s uses the retired %q condition; use a rule_set provider instead", path, key)
			}
			if err := rejectLegacyRouteKeys(child, path+"."+key); err != nil {
				return err
			}
		}
	case []any:
		for index, child := range typed {
			if err := rejectLegacyRouteKeys(child, fmt.Sprintf("%s[%d]", path, index)); err != nil {
				return err
			}
		}
	}
	return nil
}

// routeObjectProviderTags validates the provider list and answers its tags.
func routeObjectProviderTags(route map[string]any) (map[string]bool, error) {
	tags := make(map[string]bool)
	raw, present := route["rule_set"]
	if !present || raw == nil {
		return tags, nil
	}
	list, ok := raw.([]any)
	if !ok {
		return nil, errors.New("route.rule_set is not an array")
	}
	for index, item := range list {
		entry, ok := item.(map[string]any)
		if !ok {
			return nil, fmt.Errorf("route.rule_set[%d] is not an object", index)
		}
		tag, err := routeProviderSingleTag(entry, index)
		if err != nil {
			return nil, err
		}
		if tags[tag] {
			return nil, fmt.Errorf("route.rule_set has a duplicate tag %q", tag)
		}
		typeName, _ := entry["type"].(string)
		switch typeName {
		case "", "inline":
			rules, ok := entry["rules"].([]any)
			if !ok || len(rules) == 0 {
				return nil, fmt.Errorf("route.rule_set %q is inline without rules", tag)
			}
		case "local":
			if strings.TrimSpace(stringValue(entry["path"])) == "" {
				return nil, fmt.Errorf("route.rule_set %q is local without a path", tag)
			}
		case "remote":
			url := strings.TrimSpace(stringValue(entry["url"]))
			if url == "" {
				return nil, fmt.Errorf("route.rule_set %q is remote without a url", tag)
			}
			if _, err := configRequirePublicHTTP(url); err != nil {
				return nil, fmt.Errorf("route.rule_set %q: %v", tag, err)
			}
		default:
			return nil, fmt.Errorf("route.rule_set %q has an unknown type %q", tag, typeName)
		}
		tags[tag] = true
	}
	return tags, nil
}

func routeProviderSingleTag(entry map[string]any, index int) (string, error) {
	raw, present := entry["tag"]
	if !present {
		return "", fmt.Errorf("route.rule_set[%d] has no tag", index)
	}
	switch typed := raw.(type) {
	case string:
		if strings.TrimSpace(typed) == "" {
			return "", fmt.Errorf("route.rule_set[%d] has an empty tag", index)
		}
		return typed, nil
	case []any:
		if len(typed) != 1 {
			return "", fmt.Errorf("route.rule_set[%d] must carry one tag", index)
		}
		if tag, ok := typed[0].(string); ok && strings.TrimSpace(tag) != "" {
			return tag, nil
		}
	}
	return "", fmt.Errorf("route.rule_set[%d] has an invalid tag", index)
}

// routeObjectCheckRuleSets refuses a rule that names a provider the document
// does not define: the core would fail to start on it.
func routeObjectCheckRuleSets(value any, providers map[string]bool) error {
	switch typed := value.(type) {
	case map[string]any:
		if typeName, _ := typed["type"].(string); typeName == "logical" {
			if err := routeObjectCheckRuleSets(typed["rules"], providers); err != nil {
				return err
			}
		}
		if raw, present := typed["rule_set"]; present {
			for _, tag := range routeStringList(raw) {
				if !providers[tag] {
					return fmt.Errorf("route rule references the undefined rule_set provider %q", tag)
				}
			}
		}
	case []any:
		for _, child := range typed {
			if err := routeObjectCheckRuleSets(child, providers); err != nil {
				return err
			}
		}
	}
	return nil
}

func stringValue(value any) string {
	if text, ok := value.(string); ok {
		return text
	}
	return ""
}

func routeStringList(value any) []string {
	switch typed := value.(type) {
	case string:
		return []string{typed}
	case []any:
		out := make([]string, 0, len(typed))
		for _, item := range typed {
			if text, ok := item.(string); ok {
				out = append(out, text)
			}
		}
		return out
	}
	return nil
}

// ---- actions ---------------------------------------------------------------

const (
	getRouteObjectMethod     Method = "getRouteObject"
	saveRouteObjectMethod    Method = "saveRouteObject"
	restoreRouteObjectMethod Method = "restoreRouteObject"
	getRouteProfilesMethod   Method = "getRouteProfiles"
	saveRouteProfileMethod   Method = "saveRouteProfile"
	deleteRouteProfileMethod Method = "deleteRouteProfile"
)

func init() {
	register(getRouteObjectMethod, handleGetRouteObject)
	register(saveRouteObjectMethod, handleSaveRouteObject)
	register(restoreRouteObjectMethod, handleRestoreRouteObject)
	register(getRouteProfilesMethod, handleGetRouteProfiles)
	register(saveRouteProfileMethod, handleSaveRouteProfile)
	register(deleteRouteProfileMethod, handleDeleteRouteProfile)
}

// handleGetRouteObject answers the native route document (the defaults before
// the first save).
func handleGetRouteObject(_ json.RawMessage) (any, error) {
	routeStoreMu.Lock()
	defer routeStoreMu.Unlock()
	route, revision, err := readRouteObject()
	if err != nil {
		return nil, err
	}
	if route == nil {
		catalog, catalogErr := readSimpleRuleSetCatalog()
		if catalogErr != nil {
			return nil, catalogErr
		}
		route = defaultRouteObject(catalog)
	}
	if err := normalizeRouteObject(route); err != nil {
		return nil, err
	}
	return routeObjectPayload(route, revision), nil
}

// handleRestoreRouteObject is the backup restore's whole-set replace: unlike a
// normal save it has no base revision to guard (the backup is the truth the
// user asked to restore), so it reads the current revision itself and writes
// revision+1. The route object is validated and normalised exactly like a save.
//
// Two payload shapes are accepted. `{"profiles":[...]}` replaces the whole
// library (the Dart backup path, since a backup carries every routing table);
// `{"route":{...}}` is the legacy single-route form and replaces the active
// profile only. Either way every profile is validated first, so a bad table
// never leaves a half-applied library behind.
func handleRestoreRouteObject(data json.RawMessage) (any, error) {
	var payload struct {
		Route    map[string]any `json:"route"`
		Profiles []routeProfile `json:"profiles"`
	}
	if err := json.Unmarshal(data, &payload); err != nil {
		return nil, err
	}
	if len(payload.Profiles) > 0 {
		return restoreRouteLibrary(payload.Profiles)
	}
	if payload.Route == nil {
		return nil, errors.New("restoreRouteObject: the payload has no \"route\" or \"profiles\" field")
	}
	if err := normalizeRouteObject(payload.Route); err != nil {
		return nil, err
	}
	defer lockRouteObjectDocument()()
	routeStoreMu.Lock()
	defer routeStoreMu.Unlock()
	_, revision, err := readRouteObject()
	if err != nil {
		return nil, err
	}
	if err := writeRouteObject(payload.Route, revision+1); err != nil {
		return nil, err
	}
	return routeObjectPayload(payload.Route, revision+1), nil
}

// restoreRouteLibrary replaces the whole library with [profiles], preserving
// their ids, names and order. Every profile's route is validated before
// anything is written; a duplicate id is refused because the library's ids are
// what current_route_id selects from.
func restoreRouteLibrary(profiles []routeProfile) (any, error) {
	seen := make(map[int64]bool, len(profiles))
	for index := range profiles {
		profile := &profiles[index]
		if profile.Route == nil {
			return nil, fmt.Errorf("restoreRouteObject: profile %d has no route", index)
		}
		if err := normalizeRouteObject(profile.Route); err != nil {
			return nil, err
		}
		if seen[profile.ID] {
			return nil, fmt.Errorf("restoreRouteObject: duplicate profile id %d", profile.ID)
		}
		seen[profile.ID] = true
	}
	defer lockRouteObjectDocument()()
	routeStoreMu.Lock()
	defer routeStoreMu.Unlock()
	dir, err := documentsDir()
	if err != nil {
		return nil, err
	}
	_, revision, err := readRouteLibraryAt(dir)
	if err != nil {
		return nil, err
	}
	if err := writeRouteLibraryAt(dir, profiles, revision+1); err != nil {
		return nil, err
	}
	return routeObjectPayload(selectRouteProfile(profiles, routeCurrentID()), revision+1), nil
}

// handleSaveRouteObject replaces the document under a revision guard.
func handleSaveRouteObject(data json.RawMessage) (any, error) {
	var payload struct {
		Route       map[string]any `json:"route"`
		BaseVersion *uint64        `json:"baseVersion"`
	}
	if err := json.Unmarshal(data, &payload); err != nil {
		return nil, err
	}
	if payload.Route == nil {
		return nil, errors.New("saveRouteObject: the payload has no \"route\" field")
	}
	if payload.BaseVersion == nil {
		return nil, errors.New("saveRouteObject: the payload has no \"baseVersion\" field")
	}
	if err := routeObjectDeriveCatalogProviders(payload.Route); err != nil {
		return nil, err
	}
	if err := normalizeRouteObject(payload.Route); err != nil {
		return nil, err
	}
	defer lockRouteObjectDocument()()
	routeStoreMu.Lock()
	defer routeStoreMu.Unlock()
	current, revision, err := readRouteObject()
	if err != nil {
		return nil, err
	}
	if *payload.BaseVersion != revision {
		etag := ""
		if current != nil {
			etag = routeObjectETag(current)
		}
		return nil, &staleRouteObjectError{baseVersion: *payload.BaseVersion, current: revision, etag: etag}
	}
	if err := writeRouteObject(payload.Route, revision+1); err != nil {
		return nil, err
	}
	return routeObjectPayload(payload.Route, revision+1), nil
}

// ---- routing tables --------------------------------------------------------

// handleGetRouteProfiles lists the library's tables and the active id. The route
// bodies stay out of the reply: the editor loads one through getRouteObject.
func handleGetRouteProfiles(_ json.RawMessage) (any, error) {
	routeStoreMu.Lock()
	defer routeStoreMu.Unlock()
	profiles, revision, err := readRouteObjectAt2()
	if err != nil {
		return nil, err
	}
	current := routeCurrentID()
	rows := make([]any, 0, len(profiles))
	for _, profile := range profiles {
		// Throne's profile card shows a summary under the name; the counts are what
		// this document actually carries, so the list is informative without opening
		// each table.
		rules, _ := profile.Route["rules"].([]any)
		sets, _ := profile.Route["rule_set"].([]any)
		rows = append(rows, map[string]any{
			"id":       profile.ID,
			"name":     profile.Name,
			"rules":    len(rules),
			"ruleSets": len(sets),
		})
	}
	return map[string]any{"profiles": rows, "current": current, "version": revision}, nil
}

// readRouteObjectAt2 loads the library from the live documents directory.
func readRouteObjectAt2() ([]routeProfile, uint64, error) {
	dir, err := documentsDir()
	if err != nil {
		return nil, 0, err
	}
	return readRouteLibraryAt(dir)
}

// handleSaveRouteProfile creates a table (id absent or 0) or renames one. A new
// table starts from the bundled default so it is immediately startable.
func handleSaveRouteProfile(data json.RawMessage) (any, error) {
	var payload struct {
		ID   int64  `json:"id"`
		Name string `json:"name"`
		// A bundled preset's rules. Providers are derived from the tags they
		// reference through the same catalog the default table uses, so the
		// rule-set mirror setting still applies and no URL is hard-coded.
		Rules []any `json:"rules"`
	}
	if err := json.Unmarshal(data, &payload); err != nil {
		return nil, err
	}
	name := strings.TrimSpace(payload.Name)
	if name == "" {
		return nil, errors.New("saveRouteProfile: the table needs a name")
	}
	routeStoreMu.Lock()
	defer routeStoreMu.Unlock()
	profiles, revision, err := readRouteObjectAt2()
	if err != nil {
		return nil, err
	}
	if payload.ID != 0 {
		found := false
		for i := range profiles {
			if profiles[i].ID == payload.ID {
				profiles[i].Name = name
				found = true
				break
			}
		}
		if !found {
			return nil, fmt.Errorf("saveRouteProfile: table %d does not exist", payload.ID)
		}
	} else {
		catalog, err := readSimpleRuleSetCatalog()
		if err != nil {
			return nil, err
		}
		var next int64 = 1
		for _, profile := range profiles {
			if profile.ID >= next {
				next = profile.ID + 1
			}
		}
		route := defaultRouteObject(catalog)
		if len(payload.Rules) > 0 {
			seeded, err := routeObjectFromPresetRules(catalog, payload.Rules)
			if err != nil {
				return nil, err
			}
			route = seeded
		}
		profiles = append(profiles, routeProfile{ID: next, Name: name, Route: route})
		payload.ID = next
	}
	if err := writeRouteLibrary(profiles, revision+1); err != nil {
		return nil, err
	}
	return map[string]any{"id": payload.ID, "version": revision + 1}, nil
}

// routeObjectReferencedTags walks a rule tree and returns every rule_set tag it
// names, once each, in first-seen order. A tag may be a bare string or a list.
func routeObjectReferencedTags(value any) []string {
	seen := map[string]bool{}
	tags := make([]string, 0, 8)
	var collect func(value any)
	collect = func(value any) {
		switch typed := value.(type) {
		case map[string]any:
			for key, item := range typed {
				if key == "rule_set" {
					switch list := item.(type) {
					case []any:
						for _, entry := range list {
							if tag, ok := entry.(string); ok && !seen[tag] {
								seen[tag] = true
								tags = append(tags, tag)
							}
						}
					case string:
						if !seen[list] {
							seen[list] = true
							tags = append(tags, list)
						}
					}
					continue
				}
				collect(item)
			}
		case []any:
			for _, item := range typed {
				collect(item)
			}
		}
	}
	collect(value)
	return tags
}

// routeObjectDeriveCatalogProviders gives a rule the provider it references when
// the bundled catalog knows that name. The editor's picker offers the whole
// bett-rules catalog, so a picked tag has no provider yet; deriving it here keeps
// one place responsible for the URL and the mirror choice. A name the catalog does
// not know is left alone, so validation still refuses a typo.
func routeObjectDeriveCatalogProviders(route map[string]any) error {
	missing, err := routeObjectUndeclaredTags(route)
	if err != nil || len(missing) == 0 {
		return err
	}
	catalog, err := readSimpleRuleSetCatalog()
	if err != nil {
		return err
	}
	routeObjectAddCatalogProviders(route, missing, catalog)
	return nil
}

// routeObjectUndeclaredTags lists the rule_set tags the rules name that the
// document has no provider for, in first-seen order.
func routeObjectUndeclaredTags(route map[string]any) ([]string, error) {
	declared, err := routeObjectProviderTags(route)
	if err != nil {
		return nil, err
	}
	missing := make([]string, 0, 4)
	for _, tag := range routeObjectReferencedTags(route["rules"]) {
		if !declared[tag] {
			missing = append(missing, tag)
		}
	}
	return missing, nil
}

// routeObjectAddCatalogProviders appends a remote provider for each name the
// catalog knows. A name it does not know is left undeclared, so validation still
// refuses a typo. Declared providers are never rewritten.
func routeObjectAddCatalogProviders(route map[string]any, tags []string, catalog simpleRuleSetCatalog) {
	sets, _ := route["rule_set"].([]any)
	for _, tag := range tags {
		if url, ok := catalog.URLOf(tag); !ok || strings.TrimSpace(url) == "" {
			continue
		}
		sets = append(sets, remoteRuleSetProvider(catalog, tag))
	}
	route["rule_set"] = sets
}

// routeObjectFromPresetRules builds a startable table from a preset's rules: the
// rules verbatim, a remote provider for every rule-set tag they reference, and
// the same final and default domain resolver the default table uses. A preset
// carries no URLs, so the mirror choice is honoured exactly as it is for the
// bundled default.
func routeObjectFromPresetRules(catalog simpleRuleSetCatalog, rules []any) (map[string]any, error) {
	tags := routeObjectReferencedTags(rules)
	providers := make([]any, 0, len(tags))
	for _, tag := range tags {
		providers = append(providers, remoteRuleSetProvider(catalog, tag))
	}
	route := map[string]any{
		"rules":                   rules,
		"rule_set":                providers,
		"final":                   "proxy",
		"default_domain_resolver": defaultRouteResolver(),
	}
	if err := normalizeRouteObject(route); err != nil {
		return nil, fmt.Errorf("the preset is not a valid routing table: %w", err)
	}
	return route, nil
}

// handleDeleteRouteProfile drops one table. The last table cannot be deleted: a
// build always needs a routing table.
func handleDeleteRouteProfile(data json.RawMessage) (any, error) {
	var payload struct {
		ID int64 `json:"id"`
	}
	if err := json.Unmarshal(data, &payload); err != nil {
		return nil, err
	}
	routeStoreMu.Lock()
	defer routeStoreMu.Unlock()
	profiles, revision, err := readRouteObjectAt2()
	if err != nil {
		return nil, err
	}
	if len(profiles) <= 1 {
		return nil, errors.New("deleteRouteProfile: the last routing table cannot be deleted")
	}
	kept := make([]routeProfile, 0, len(profiles))
	for _, profile := range profiles {
		if profile.ID != payload.ID {
			kept = append(kept, profile)
		}
	}
	if len(kept) == len(profiles) {
		return nil, fmt.Errorf("deleteRouteProfile: table %d does not exist", payload.ID)
	}
	if err := writeRouteLibrary(kept, revision+1); err != nil {
		return nil, err
	}
	return map[string]any{"version": revision + 1}, nil
}
