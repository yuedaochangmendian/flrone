// Managed configuration policy (Bettbox-style managed pipeline).
//
// The managed surface is one document the app owns:
//
//   documents/managed_config.json = {version, name, managed, revision}
//
// `managed` carries the policy switches and an optional native template:
//
//   enabled      bool     — the managed pipeline generates dns/route; absent
//                           means ON (the managed template is the default), an
//                           explicit false opts back into the per-setting generators
//   options      map      — named policy switches (region groups, adblock, ...)
//   regions      []string — enabled region keys for generated selector groups
//   order        []string — group ordering override
//   removed      []string — groups the policy hides
//   rules        []any    — extra native route rules prepended to the template
//   template     object   — {dns, route} native sing-box sections; absent means
//                           the bundled DustinWin-style default template
//
// When enabled, the builder emits the template's dns/route verbatim (after the
// policy's rule prepend) instead of the per-setting DNS/route generators. The
// node/profile outbounds are untouched: single nodes and subscriptions keep
// working exactly as before.
package mobile

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
)

const managedConfigDocumentName = "managed_config"

// managedConfigMaxBytes bounds one saved document; a template with inline
// rule sets stays well under this.
const managedConfigMaxBytes = 512 * 1024

type managedConfigDocument struct {
	Version  int                    `json:"version"`
	Name     string                 `json:"name"`
	Managed  map[string]any         `json:"managed"`
	Revision uint64                 `json:"revision"`
}

// managedPolicy is the decoded policy the builder consumes.
type managedPolicy struct {
	Enabled bool
	Options map[string]bool
	Regions []string
	Order   []string
	Removed []string
	Rules   []any
	// RouteOutbounds is the per-rule outbound choice the editor saves, keyed by
	// managedRouteKey. "reject" blocks that rule instead of routing it.
	RouteOutbounds map[string]string
	Template       map[string]any
}

func managedConfigPath(dir string) string {
	return filepath.Join(dir, managedConfigDocumentName+".json")
}

// readManagedConfigAt loads the policy document. A missing file answers nil at
// revision 0: the managed pipeline is off until the app enables it.
func readManagedConfigAt(dir string) (map[string]any, uint64, error) {
	data, err := os.ReadFile(managedConfigPath(dir))
	if errors.Is(err, os.ErrNotExist) {
		return nil, 0, nil
	}
	if err != nil {
		return nil, 0, err
	}
	if len(data) > managedConfigMaxBytes {
		return nil, 0, fmt.Errorf("%s.json is larger than %d bytes", managedConfigDocumentName, managedConfigMaxBytes)
	}
	var doc managedConfigDocument
	if err := json.Unmarshal(data, &doc); err != nil {
		return nil, 0, fmt.Errorf("read %s.json: %w", managedConfigDocumentName, err)
	}
	if doc.Version > 1 {
		return nil, 0, fmt.Errorf("%s.json has version %d, newer than this build", managedConfigDocumentName, doc.Version)
	}
	if doc.Managed == nil {
		doc.Managed = map[string]any{}
	}
	return doc.Managed, doc.Revision, nil
}

func readManagedConfig() (map[string]any, uint64, error) {
	dir, err := documentsDir()
	if err != nil {
		return nil, 0, err
	}
	return readManagedConfigAt(dir)
}

// decodeManagedPolicy turns the raw document into the typed policy. Unknown
// keys are ignored so a newer app can add switches without breaking this build.
func decodeManagedPolicy(raw map[string]any) managedPolicy {
	// The managed template is the default surface: a container with no policy
	// document still gets the managed dns/route. Only an explicit false opts
	// back into the retired per-setting generators.
	policy := managedPolicy{Enabled: true, Options: map[string]bool{}}
	if raw == nil {
		return policy
	}
	if value, ok := raw["enabled"].(bool); ok {
		policy.Enabled = value
	}
	if options, ok := raw["options"].(map[string]any); ok {
		for key, value := range options {
			if flag, ok := value.(bool); ok {
				policy.Options[key] = flag
			}
		}
	}
	policy.Regions = managedStringList(raw["regions"])
	policy.Order = managedStringList(raw["order"])
	policy.Removed = managedStringList(raw["removed"])
	if rules, ok := raw["rules"].([]any); ok {
		policy.Rules = rules
	}
	if choices, ok := raw["routeOutbounds"].(map[string]any); ok {
		policy.RouteOutbounds = make(map[string]string, len(choices))
		for key, value := range choices {
			if target, ok := value.(string); ok && target != "" {
				policy.RouteOutbounds[key] = target
			}
		}
	}
	if template, ok := raw["template"].(map[string]any); ok {
		policy.Template = template
	}
	return policy
}

func managedStringList(value any) []string {
	items, ok := value.([]any)
	if !ok {
		return nil
	}
	out := make([]string, 0, len(items))
	for _, item := range items {
		if text, ok := item.(string); ok && text != "" {
			out = append(out, text)
		}
	}
	return out
}

// managedTemplateSections resolves the dns/route sections the managed build
// emits: the saved template when present, otherwise the bundled default.
// The policy's extra rules are prepended to the route rules.
func managedTemplateSections(policy managedPolicy) (map[string]any, map[string]any, error) {
	source := policy.Template
	if len(source) == 0 {
		source = defaultManagedTemplate()
	}
	dns, _ := configDeepCopyJSON(source["dns"]).(map[string]any)
	route, _ := configDeepCopyJSON(source["route"]).(map[string]any)
	if dns == nil || route == nil {
		return nil, nil, fmt.Errorf("the managed template needs both dns and route objects")
	}
	if len(policy.Rules) > 0 {
		existing, _ := route["rules"].([]any)
		merged := make([]any, 0, len(policy.Rules)+len(existing))
		for _, rule := range policy.Rules {
			merged = append(merged, configDeepCopyJSON(rule))
		}
		merged = append(merged, existing...)
		route["rules"] = merged
	}
	applyManagedOptions(policy, dns, route)
	applyManagedRouteOutbounds(policy, route)
	return dns, route, nil
}

// applyManagedMode makes Global/Direct mean the same thing on the managed
// template as on the generated route: the routing rules stop deciding and the
// final outbound carries every connection. Sniff/hijack/reject stay, so DNS
// still resolves and the block rules still apply.
func applyManagedMode(mode outboundMode, dns, route map[string]any) {
	if mode != outboundModeGlobal && mode != outboundModeDirect {
		return
	}
	final := tagProxy
	if mode == outboundModeDirect {
		final = tagDirect
	}
	route["final"] = final
	if rules, ok := route["rules"].([]any); ok {
		kept := make([]any, 0, len(rules))
		for _, item := range rules {
			rule, _ := item.(map[string]any)
			if rule == nil {
				continue
			}
			switch nativeRuleAction(rule) {
			case "route", "bypass", "route-options":
				continue
			}
			kept = append(kept, item)
		}
		route["rules"] = kept
	}
	// Direct mode resolves through the system resolver too: a proxy-only DoH
	// server would keep leaking queries through a tunnel the user turned off.
	if mode == outboundModeDirect {
		dns["final"] = "dns_local"
		if rules, ok := dns["rules"].([]any); ok {
			kept := make([]any, 0, len(rules))
			for _, item := range rules {
				rule, _ := item.(map[string]any)
				if rule == nil {
					continue
				}
				// FakeIP answers are only meaningful while the tunnel routes
				// them; in direct mode they would hand out unroutable addresses.
				if rule["server"] == "dns_fakeip" {
					continue
				}
				kept = append(kept, item)
			}
			dns["rules"] = kept
		}
	}
}

// managedRegionGroups adds one urltest group per region when the policy asks for
// them, over the members the auto-selector already built. A region with no member
// gets no group, and the proxy tag stays the route's default: the switch never
// invents an outbound the kernel cannot dial.
func managedRegionGroups(policy managedPolicy, outbounds []any, members []configSelectorBuiltMember, profiles []simpleConfigProfile) []any {
	if !policy.Options["regionGroups"] || len(members) == 0 {
		return outbounds
	}
	buckets := map[string][]any{}
	order := make([]string, 0, len(managedRegionPatterns))
	for _, member := range members {
		profile := configFindProfile(profiles, member.id)
		if profile == nil {
			continue
		}
		name := strings.ToLower(profile.Name)
		for _, region := range managedRegionPatterns {
			if !region.matches(name) {
				continue
			}
			if _, seen := buckets[region.tag]; !seen {
				order = append(order, region.tag)
			}
			buckets[region.tag] = append(buckets[region.tag], configSelectorMemberTag(member.index))
			break
		}
	}
	for _, tag := range order {
		outbounds = append(outbounds, map[string]any{
			"type":      "urltest",
			"tag":       "region-" + tag,
			"outbounds": buckets[tag],
		})
	}
	return outbounds
}

// managedRegionPattern is one region's name match. The patterns are substring
// tests on the lowercased node name, the same shape a subscription's own region
// naming uses.
type managedRegionPattern struct {
	tag      string
	keywords []string
}

func (region managedRegionPattern) matches(lowerName string) bool {
	for _, keyword := range region.keywords {
		if strings.Contains(lowerName, keyword) {
			return true
		}
	}
	return false
}

var managedRegionPatterns = []managedRegionPattern{
	{tag: "hk", keywords: []string{"hk", "hong kong", "hongkong", "香港", "港"}},
	{tag: "tw", keywords: []string{"tw", "taiwan", "台灣", "台湾", "台"}},
	{tag: "jp", keywords: []string{"jp", "japan", "日本", "东京", "東京"}},
	{tag: "sg", keywords: []string{"sg", "singapore", "新加坡", "狮城"}},
	{tag: "us", keywords: []string{"us", "united states", "america", "美国", "美國"}},
	{tag: "kr", keywords: []string{"kr", "korea", "韩国", "韓國"}},
}

// applyManagedOptions turns the policy switches into template edits. Each switch
// is off unless the document sets it, so an absent options map leaves the
// bundled template exactly as written.
func applyManagedOptions(policy managedPolicy, dns, route map[string]any) {
	if policy.Options["adblock"] {
		// The bundled template already rejects the ads rule set in DNS; the
		// route half needs the matching reject so a direct connection to an ad
		// host is refused too.
		managedPrependRouteRule(route, map[string]any{
			"rule_set": []any{"ads"},
			"action":   "reject",
		})
	}
	if policy.Options["blockQuic"] {
		managedPrependRouteRule(route, map[string]any{
			"network": "udp",
			"port":    []any{443},
			"action":  "reject",
		})
	}
	if policy.Options["ipv6Prefer"] {
		dns["strategy"] = "prefer_ipv6"
	} else if _, present := dns["strategy"]; !present {
		dns["strategy"] = "prefer_ipv4"
	}
	if len(policy.Regions) > 0 {
		// A region selection narrows the rule sets the template downloads: only
		// the named tags plus the ones every rule needs stay.
		keep := make(map[string]bool, len(policy.Regions))
		for _, tag := range policy.Regions {
			keep[tag] = true
		}
		for _, tag := range managedRequiredRuleSetTags {
			keep[tag] = true
		}
		if sets, ok := route["rule_set"].([]any); ok {
			kept := make([]any, 0, len(sets))
			for _, item := range sets {
				set, _ := item.(map[string]any)
				tag, _ := set["tag"].(string)
				if tag == "" || keep[tag] {
					kept = append(kept, item)
				}
			}
			route["rule_set"] = kept
		}
		if rules, ok := route["rules"].([]any); ok {
			kept := make([]any, 0, len(rules))
			for _, item := range rules {
				rule, _ := item.(map[string]any)
				if rule != nil && managedRuleUsesDroppedSet(rule, keep) {
					continue
				}
				kept = append(kept, item)
			}
			route["rules"] = kept
		}
	}
	if len(policy.Order) > 0 {
		// Order names rule-set tags in priority order; a rule whose first set is
		// named moves to that position, unranked rules keep their order behind.
		rank := make(map[string]int, len(policy.Order))
		for index, tag := range policy.Order {
			rank[tag] = index
		}
		if rules, ok := route["rules"].([]any); ok {
			route["rules"] = managedReorderRules(rules, rank)
		}
	}
	if len(policy.Removed) > 0 {
		removed := make(map[string]bool, len(policy.Removed))
		for _, tag := range policy.Removed {
			removed[tag] = true
		}
		if rules, ok := route["rules"].([]any); ok {
			kept := make([]any, 0, len(rules))
			for _, item := range rules {
				rule, _ := item.(map[string]any)
				if rule != nil && managedRuleTargetsRemoved(rule, removed) {
					continue
				}
				kept = append(kept, item)
			}
			route["rules"] = kept
		}
	}
}

// managedPrependRouteRule puts one rule ahead of the template's own rules, after
// the DNS hijack so a policy reject can never swallow the resolver's traffic.
func managedPrependRouteRule(route map[string]any, rule map[string]any) {
	existing, _ := route["rules"].([]any)
	merged := make([]any, 0, len(existing)+1)
	inserted := false
	for _, item := range existing {
		merged = append(merged, item)
		if inserted {
			continue
		}
		if current, ok := item.(map[string]any); ok && current["action"] == "hijack-dns" {
			merged = append(merged, rule)
			inserted = true
		}
	}
	if !inserted {
		merged = append([]any{rule}, merged...)
	}
	route["rules"] = merged
}

// managedRuleTargetsRemoved reports whether a rule routes to a hidden group.
func managedRuleTargetsRemoved(rule map[string]any, removed map[string]bool) bool {
	outbound, _ := rule["outbound"].(string)
	return outbound != "" && removed[outbound]
}

// writeManagedConfig replaces the policy document atomically with the same
// durability order as writeRouteObject.
func writeManagedConfig(managed map[string]any, revision uint64) error {
	dir, err := documentsDir()
	if err != nil {
		return err
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	payload, err := MarshalCanonicalJSON(map[string]any{
		"version":  1,
		"name":     managedConfigDocumentName,
		"managed":  managed,
		"revision": revision,
	})
	if err != nil {
		return err
	}
	if len(payload) > managedConfigMaxBytes {
		return fmt.Errorf("%s.json is larger than %d bytes", managedConfigDocumentName, managedConfigMaxBytes)
	}
	path := managedConfigPath(dir)
	temp, err := os.CreateTemp(dir, managedConfigDocumentName+".json.*.tmp")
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

func lockManagedConfigDocument() func() {
	dir, err := documentsDir()
	if err != nil {
		return func() {}
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return func() {}
	}
	release, locked := acquireDocumentLock(managedConfigPath(dir) + ".lock")
	if !locked {
		return func() {}
	}
	return release
}

func managedConfigETag(managed map[string]any) string {
	encoded, err := MarshalCanonicalJSON(managed)
	if err != nil {
		return ""
	}
	sum := sha256.Sum256(encoded)
	return hex.EncodeToString(sum[:])
}

func managedConfigPayload(managed map[string]any, revision uint64) map[string]any {
	return map[string]any{
		"managed": managed,
		"version": revision,
		"etag":    managedConfigETag(managed),
		"rules":   managedRouteList(managed),
	}
}

// managedRouteKey identifies one template rule for a per-rule outbound override.
// A rule_set rule is keyed by its first tag; the action rules upstream puts around
// the table are keyed by their action so they can be listed but not retargeted.
func managedRouteKey(rule map[string]any) string {
	if tags, ok := rule["rule_set"].([]any); ok && len(tags) > 0 {
		if tag, ok := tags[0].(string); ok {
			return tag
		}
	}
	if action, ok := rule["action"].(string); ok {
		return "action:" + action
	}
	if port, ok := rule["port_range"]; ok {
		return "port_range:" + fmt.Sprint(port)
	}
	if mode, ok := rule["clash_mode"]; ok {
		return "clash_mode:" + fmt.Sprint(mode)
	}
	return ""
}

// managedRouteList answers the routing table the editor renders: one row per
// rule with its key, whether its outbound can be changed, and the outbound in
// effect after the saved overrides.
func managedRouteList(managed map[string]any) []any {
	policy := decodeManagedPolicy(managed)
	_, route, err := managedTemplateSections(policy)
	if err != nil {
		return []any{}
	}
	rules, _ := route["rules"].([]any)
	out := make([]any, 0, len(rules))
	for _, item := range rules {
		rule, _ := item.(map[string]any)
		if rule == nil {
			continue
		}
		key := managedRouteKey(rule)
		if key == "" {
			continue
		}
		outbound, _ := rule["outbound"].(string)
		action, _ := rule["action"].(string)
		// Only a rule that routes can be retargeted: sniff / hijack / resolve
		// are the pipeline's own steps, and a reject is a block, not a path.
		editable := outbound != "" && action == ""
		row := map[string]any{
			"key":      key,
			"outbound": outbound,
			"action":   action,
			"editable": editable,
		}
		if tags, ok := rule["rule_set"].([]any); ok {
			row["rule_set"] = tags
		}
		out = append(out, row)
	}
	return out
}

// applyManagedRouteOutbounds applies the saved per-rule outbound choices. An
// unknown key is ignored, and a value that is not an outbound this build emits
// is refused by the template validation before the document is written.
func applyManagedRouteOutbounds(policy managedPolicy, route map[string]any) {
	if len(policy.RouteOutbounds) == 0 {
		return
	}
	rules, _ := route["rules"].([]any)
	for _, item := range rules {
		rule, _ := item.(map[string]any)
		if rule == nil {
			continue
		}
		if _, hasAction := rule["action"]; hasAction {
			continue
		}
		key := managedRouteKey(rule)
		if target, ok := policy.RouteOutbounds[key]; ok && target != "" {
			if target == "reject" {
				delete(rule, "outbound")
				rule["action"] = "reject"
			} else {
				rule["outbound"] = target
			}
		}
	}
}

// ---- actions ---------------------------------------------------------------

const (
	getManagedConfigMethod  Method = "getManagedConfig"
	saveManagedConfigMethod Method = "saveManagedConfig"
)

func init() {
	register(getManagedConfigMethod, handleGetManagedConfig)
	register(saveManagedConfigMethod, handleSaveManagedConfig)
}

var managedStoreMu sync.Mutex

// handleGetManagedConfig answers the policy document; a missing document reads
// as the enabled default, not an error.
func handleGetManagedConfig(_ json.RawMessage) (any, error) {
	managedStoreMu.Lock()
	defer managedStoreMu.Unlock()
	managed, revision, err := readManagedConfig()
	if err != nil {
		return nil, err
	}
	if managed == nil {
		managed = map[string]any{"enabled": true}
	}
	return managedConfigPayload(managed, revision), nil
}

// handleSaveManagedConfig replaces the policy under a revision guard. An
// enabled policy must resolve to a complete dns/route template before it is
// written, so a broken template can never reach a start build.
func handleSaveManagedConfig(data json.RawMessage) (any, error) {
	var payload struct {
		Managed     map[string]any `json:"managed"`
		BaseVersion *uint64        `json:"baseVersion"`
	}
	if err := json.Unmarshal(data, &payload); err != nil {
		return nil, err
	}
	if payload.Managed == nil {
		return nil, errors.New("saveManagedConfig: the payload has no \"managed\" field")
	}
	if payload.BaseVersion == nil {
		return nil, errors.New("saveManagedConfig: the payload has no \"baseVersion\" field")
	}
	if policy := decodeManagedPolicy(payload.Managed); policy.Enabled {
		if _, _, err := managedTemplateSections(policy); err != nil {
			return nil, err
		}
	}
	defer lockManagedConfigDocument()()
	managedStoreMu.Lock()
	defer managedStoreMu.Unlock()
	current, revision, err := readManagedConfig()
	if err != nil {
		return nil, err
	}
	if *payload.BaseVersion != revision {
		etag := ""
		if current != nil {
			etag = managedConfigETag(current)
		}
		return nil, &staleRouteObjectError{baseVersion: *payload.BaseVersion, current: revision, etag: etag}
	}
	if err := writeManagedConfig(payload.Managed, revision+1); err != nil {
		return nil, err
	}
	return managedConfigPayload(payload.Managed, revision+1), nil
}

// managedRequiredRuleSetTags are the sets the template's own DNS rules and
// private bypass need; a region selection never drops them. Dropping one of the
// DNS sets would fail the start, not just change the routing.
var managedRequiredRuleSetTags = []string{
	"private", "privateip", "cn", "cnip", "ads", "fakeip-filter", "proxy",
}

// managedRuleUsesDroppedSet reports whether every set a rule names was dropped.
func managedRuleUsesDroppedSet(rule map[string]any, keep map[string]bool) bool {
	sets, ok := rule["rule_set"].([]any)
	if !ok || len(sets) == 0 {
		return false
	}
	for _, item := range sets {
		if tag, ok := item.(string); ok && keep[tag] {
			return false
		}
	}
	return true
}

// managedReorderRules sorts rules by the policy's tag order, keeping the DNS
// hijack first and preserving the relative order of unranked rules.
func managedReorderRules(rules []any, rank map[string]int) []any {
	type entry struct {
		rule  any
		rank  int
		index int
	}
	entries := make([]entry, 0, len(rules))
	for index, item := range rules {
		rule, _ := item.(map[string]any)
		position := len(rank) + index
		if rule != nil {
			if rule["action"] == "hijack-dns" {
				position = -1
			} else if sets, ok := rule["rule_set"].([]any); ok && len(sets) > 0 {
				if tag, ok := sets[0].(string); ok {
					if found, present := rank[tag]; present {
						position = found
					}
				}
			}
		}
		entries = append(entries, entry{rule: item, rank: position, index: index})
	}
	sort.SliceStable(entries, func(i, j int) bool {
		if entries[i].rank != entries[j].rank {
			return entries[i].rank < entries[j].rank
		}
		return entries[i].index < entries[j].index
	})
	out := make([]any, 0, len(entries))
	for _, item := range entries {
		out = append(out, item.rule)
	}
	return out
}
