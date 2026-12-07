// Native sing-box route document (t10).
//
// The routing surface is one sing-box `route` object, owned by the kernel:
//
//   documents/route_object.json = {version, name, route, revision}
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

// routeLegacyKeys are the legacy geo conditions. They exist in the core only
// for migration and are not emitted by anything here; refusing them keeps a
// hand-written document from relying on a surface that will disappear.
var routeLegacyKeys = map[string]bool{
	"geoip":                       true,
	"geosite":                     true,
	"source_geoip":                true,
	"rule_set_ipcidr_match_source": true,
}

type routeObjectDocument struct {
	Version  int            `json:"version"`
	Name     string         `json:"name"`
	Route    map[string]any `json:"route"`
	Revision uint64         `json:"revision"`
}

// routeObjectPath is `<documents>/route_object.json`.
func routeObjectPath(dir string) string {
	return filepath.Join(dir, routeObjectDocumentName+".json")
}

// readRouteObjectAt loads the native route document. A missing file answers
// nil at revision 0; the caller decides whether defaults apply.
func readRouteObjectAt(dir string) (map[string]any, uint64, error) {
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
	if doc.Version > 1 {
		return nil, 0, fmt.Errorf("%s.json has version %d, newer than this build", routeObjectDocumentName, doc.Version)
	}
	if doc.Route == nil {
		doc.Route = map[string]any{}
	}
	return doc.Route, doc.Revision, nil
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
	payload, err := MarshalCanonicalJSON(map[string]any{
		"version":  1,
		"name":     routeObjectDocumentName,
		"route":    route,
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
		"geosite-category-ai-!cn",
	} {
		providers = append(providers, map[string]any{
			"type":   "remote",
			"tag":    tag,
			"format": "binary",
			"url":    defaultRuleSetURL(catalog, tag),
		})
	}
	rules := []any{
		map[string]any{"action": "sniff"},
		map[string]any{"protocol": "dns", "action": "hijack-dns"},
		map[string]any{"inbound": tagDNSIn, "action": "reject"},
		map[string]any{"action": "reject", "network": "udp", "port": []any{443}},
		map[string]any{"action": "route", "outbound": "direct", "ip_is_private": true},
		map[string]any{"action": "route", "outbound": "direct", "rule_set": []any{"geosite-private"}},
		map[string]any{"action": "resolve"},
		map[string]any{"action": "route", "outbound": "direct", "rule_set": []any{"geosite-cn", "geosite-geolocation-cn", "geoip-cn"}},
		map[string]any{"action": "route", "outbound": "proxy", "rule_set": []any{"geosite-category-ai-!cn"}},
	}
	return map[string]any{
		"rules":                   rules,
		"rule_set":                providers,
		"final":                   "proxy",
		"default_domain_resolver": map[string]any{"server": "dns-direct"},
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
func readRouteObjectForBuild(catalog simpleRuleSetCatalog) (map[string]any, error) {
	route, _, err := readRouteObject()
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
)

func init() {
	register(getRouteObjectMethod, handleGetRouteObject)
	register(saveRouteObjectMethod, handleSaveRouteObject)
	register(restoreRouteObjectMethod, handleRestoreRouteObject)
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
// revision+1. The route object is validated and normalised exactly like a save;
// no legacy document is read or migrated.
func handleRestoreRouteObject(data json.RawMessage) (any, error) {
	var payload struct {
		Route map[string]any `json:"route"`
	}
	if err := json.Unmarshal(data, &payload); err != nil {
		return nil, err
	}
	if payload.Route == nil {
		return nil, errors.New("restoreRouteObject: the payload has no \"route\" field")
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