// Native sing-box route object -> generated config (t10).
//
// The production build emits the route object from documents/route_object.json
// verbatim (after mode filtering and stale-reference filtering). This file also
// derives the two things the rest of the generator still needs from route data:
// the profile ids the build must materialise as route outbounds, and the
// direct/proxy/private selector lists the DNS section copies. That derivation
// reads the native rules; it is not a wire format or a compatibility path.
package mobile

import (
	"encoding/json"
	"fmt"
	"strconv"
	"strings"
)

// routeOutboundTag is the built tag of one route outbound. The native route
// document references the stable `route-<profile id>` shape so a saved rule
// survives a rebuild; the retired table keeps the sequential suffix.
func (builder *configBuilder) routeOutboundTag(id int64, suffix int) string {
	if builder.nativeRoute != nil {
		return configHopTag(tagRouteChainPrefix, int(id))
	}
	return configHopTag(tagRouteChainPrefix, suffix)
}

// nativeRouteOutboundID resolves a native rule's `outbound` tag to the profile
// id the build has to materialise. `proxy` and `direct` are the fixed tags;
// `route-<id>` names a profile. Anything else (a stale id, an unknown tag)
// cannot be a route outbound.
func nativeRouteOutboundID(tag string, profiles []simpleConfigProfile) (int64, string) {
	switch tag {
	case tagProxy:
		return outboundIDProxy, ""
	case tagDirect:
		return outboundIDDirect, ""
	case tagWarpBypass:
		// The WARP bypass outbound is a build-time tag like proxy/direct, not a
		// stored profile; a rule may name it directly.
		return outboundIDWarpBypass, ""
	case "":
		return 0, "has no outbound"
	}
	prefix := tagRouteChainPrefix + "-"
	if !strings.HasPrefix(tag, prefix) {
		return 0, fmt.Sprintf("names the unknown outbound %q", tag)
	}
	id, err := strconv.ParseInt(strings.TrimPrefix(tag, prefix), 10, 64)
	if err != nil || id <= 0 {
		return 0, fmt.Sprintf("names the unknown outbound %q", tag)
	}
	profile := configFindProfile(profiles, id)
	if profile == nil {
		return 0, "targets a profile that no longer exists"
	}
	return id, ""
}

// nativeRuleObjects returns the route's top-level rule objects.
func nativeRuleObjects(native map[string]any) []map[string]any {
	raw, ok := native["rules"].([]any)
	if !ok {
		return nil
	}
	out := make([]map[string]any, 0, len(raw))
	for _, item := range raw {
		if rule, ok := item.(map[string]any); ok {
			out = append(out, rule)
		}
	}
	return out
}

func nativeRuleName(rule map[string]any, index int) string {
	if name := strings.TrimSpace(stringValue(rule["name"])); name != "" {
		return name
	}
	return "#" + strconv.Itoa(index+1)
}

func nativeRuleAction(rule map[string]any) string {
	action := stringValue(rule["action"])
	if action == "" {
		return "route"
	}
	return action
}

// nativeRouteProfile is the fixture/golden-free shim the rest of the generator
// still consumes: every buildable route outbound id, plus the subset of
// conditions the DNS selector derivation understands. It also reports the rules
// the build drops so the caller can name them.
func nativeRouteProfile(
	native map[string]any,
	profiles []simpleConfigProfile,
	mode outboundMode,
) (configRouteProfile, []string) {
	profile := configRouteProfile{name: "Default", defaultOutboundID: outboundIDProxy}
	rules := make([]simpleConfigRouteRule, 0, len(nativeRuleObjects(native)))
	seenIDs := make(map[int64]bool)
	var dropped []string
	addID := func(id int64) {
		if seenIDs[id] {
			return
		}
		seenIDs[id] = true
		rules = append(rules, simpleConfigRouteRule{
			Name:       "route",
			Type:       configRuleTypeCustom,
			Action:     "route",
			OutboundID: id,
		})
	}
	for index, raw := range nativeRuleObjects(native) {
		name := nativeRuleName(raw, index)
		action := nativeRuleAction(raw)
		// Global/Direct mode replaces the route decision, so its rules must not
		// feed the DNS derivation either: the emitted route drops them.
		if mode != outboundModeRule &&
			(action == "route" || action == "bypass" || action == "route-options") {
			continue
		}
		var outboundID int64
		if action == "route" || action == "bypass" {
			tag := strings.TrimSpace(stringValue(raw["outbound"]))
			id, reason := nativeRouteOutboundID(tag, profiles)
			if reason != "" {
				dropped = append(dropped, fmt.Sprintf("%q (outbound %q): %s", name, tag, reason))
				continue
			}
			outboundID = id
			if id > 0 {
				addID(id)
			}
		} else if action == "reject" {
			outboundID = outboundIDBlock
		}
		// Nested logical rules only contribute their outbound ids; their
		// conditions are not expressible as one simple rule and are not needed
		// for the DNS derivation. Reject rules matter to it (their ip_is_private
		// / ip_cidr conditions move CIDRs out of the direct bypass), so they are
		// appended alongside the route decisions.
		if action == "route" || action == "bypass" || action == "reject" {
			routeRule := simpleConfigRouteRule{
				Name:               name,
				Type:               configRuleTypeCustom,
				Action:             action,
				OutboundID:         outboundID,
				Domain:             nativeStringList(raw["domain"]),
				DomainSuffix:       nativeStringList(raw["domain_suffix"]),
				DomainKeyword:      nativeStringList(raw["domain_keyword"]),
				DomainRegex:        nativeStringList(raw["domain_regex"]),
				IPCIDR:             nativeStringList(raw["ip_cidr"]),
				SourceIPCIDR:       nativeStringList(raw["source_ip_cidr"]),
				IPIsPrivate:        boolOf(raw["ip_is_private"]),
				RuleSet:            nativeStringList(raw["rule_set"]),
				Invert:             boolOf(raw["invert"]),
				Network:            nativeFirstString(raw["network"]),
				PackageName:        nativeStringList(raw["package_name"]),
				PackageNameRegex:   nativeStringList(raw["package_name_regex"]),
				NetworkType:        nativeStringList(raw["network_type"]),
				NetworkIsExpensive: boolOf(raw["network_is_expensive"]),
				WifiSSID:           nativeStringList(raw["wifi_ssid"]),
				WifiBSSID:          nativeStringList(raw["wifi_bssid"]),
			}
			rules = append(rules, routeRule)
		}
		if action == "logical" {
			nativeCollectNestedIDs(raw, profiles, addID, &dropped, name)
		}
	}
	if final := strings.TrimSpace(stringValue(native["final"])); final != "" {
		if id, reason := nativeRouteOutboundID(final, profiles); reason != "" {
			if id <= 0 {
				dropped = append(dropped, fmt.Sprintf("final %q: %s", final, reason))
			}
		} else if id > 0 {
			addID(id)
		}
	}
	profile.rules = rules
	return profile, dropped
}

func nativeCollectNestedIDs(rule map[string]any, profiles []simpleConfigProfile, addID func(int64), dropped *[]string, parent string) {
	raw, ok := rule["rules"].([]any)
	if !ok {
		return
	}
	for _, item := range raw {
		nested, ok := item.(map[string]any)
		if !ok {
			continue
		}
		action := nativeRuleAction(nested)
		if action == "logical" {
			nativeCollectNestedIDs(nested, profiles, addID, dropped, parent)
			continue
		}
		if action != "route" && action != "bypass" {
			continue
		}
		tag := strings.TrimSpace(stringValue(nested["outbound"]))
		id, reason := nativeRouteOutboundID(tag, profiles)
		if reason != "" {
			*dropped = append(*dropped, fmt.Sprintf("%q (outbound %q): %s", parent, tag, reason))
			continue
		}
		if id > 0 {
			addID(id)
		}
	}
}

// nativeStringList reads a sing-box listable scalar or list as strings. Ports
// arrive as numbers in the native document; the DNS selector derivation wants
// their decimal text.
func nativeStringList(value any) []string {
	switch typed := value.(type) {
	case nil:
		return nil
	case string:
		if strings.TrimSpace(typed) == "" {
			return nil
		}
		return []string{typed}
	case float64:
		return []string{strconv.FormatInt(int64(typed), 10)}
	case int:
		return []string{strconv.Itoa(typed)}
	case int64:
		return []string{strconv.FormatInt(typed, 10)}
	case []any:
		out := make([]string, 0, len(typed))
		for _, item := range typed {
			switch entry := item.(type) {
			case string:
				out = append(out, entry)
			case float64:
				out = append(out, strconv.FormatInt(int64(entry), 10))
			case int:
				out = append(out, strconv.Itoa(entry))
			case int64:
				out = append(out, strconv.FormatInt(entry, 10))
			}
		}
		return out
	}
	return nil
}

func nativeFirstString(value any) string {
	values := nativeStringList(value)
	if len(values) == 0 {
		return ""
	}
	return values[0]
}

// collectNativeRuleSets seeds the prerequisite tag set from the native document
// so the adblock provider check and the build-time reference check see the same
// providers the saved object defines.
func (builder *configBuilder) collectNativeRuleSets() error {
	providers, err := routeObjectProviderTags(builder.nativeRoute)
	if err != nil {
		return err
	}
	for tag := range providers {
		builder.pre.ruleSetTags[tag] = true
	}
	return routeObjectCheckRuleSets(builder.nativeRoute["rules"], providers)
}

// buildNativeRouteSection emits the route object. The native rules are copied
// verbatim except for three build-time decisions: Global/Direct mode replaces
// the route decision (the policy actions stay), a rule whose outbound no longer
// exists is dropped, and the adblock setting appends its provider and reject
// rule. The rule-set providers are the document's own list.
func (builder *configBuilder) buildNativeRouteSection() (map[string]any, error) {
	mode := builder.inputs.OutboundMode
	rules := make([]any, 0)
	for _, rule := range nativeRuleObjects(builder.nativeRoute) {
		prepared, keep := builder.prepareNativeRule(rule, mode)
		if keep {
			rules = append(rules, prepared)
		}
	}
	if builder.settings.AdblockEnable && !nativeRulesDeclareAdblockReject(rules) {
		// The setting stays a first-match reject ahead of every user rule; the
		// provider is appended by nativeRuleSetProviders when the document does
		// not define it. A document that already declares the reject is left
		// untouched so a build of its own output stays byte-identical.
		rules = append([]any{map[string]any{"action": "reject", "rule_set": []any{configAdblockTag}}}, rules...)
	}
	providers, err := builder.nativeRuleSetProviders()
	if err != nil {
		return nil, err
	}
	final := strings.TrimSpace(stringValue(builder.nativeRoute["final"]))
	switch mode {
	case outboundModeGlobal:
		final = tagProxy
	case outboundModeDirect:
		final = tagDirect
	}
	if final == "" {
		final = tagProxy
	}
	if _, reason := nativeRouteOutboundID(final, builder.inputs.Profiles); reason != "" && final != tagProxy && final != tagDirect {
		final = tagProxy
	}
	resolver := any(builder.directDomainResolver())
	if value, present := builder.nativeRoute["default_domain_resolver"]; present && value != nil {
		// A document resolver replaces the computed one, but only its server: the
		// outbound-domain strategy comes from the setting, not from the document.
		// The default route names dns-direct with no strategy, so taking it
		// verbatim left the "Outbound domain strategy" setting with no effect on
		// the route's resolver at all. A document that spells a strategy out
		// still wins — the setting only fills the gap.
		resolver = value
		object, isObject := value.(map[string]any)
		computed := builder.directDomainResolver()
		if isObject && computed != nil {
			_, documentHasStrategy := object["strategy"]
			strategy, computedHasStrategy := computed["strategy"]
			if !documentHasStrategy && computedHasStrategy {
				if merged, isMap := configDeepCopyJSON(object).(map[string]any); isMap {
					merged["strategy"] = strategy
					resolver = merged
				}
			}
		}
	}
	// A user DNS object owns its servers: neither the computed dns-direct nor a
	// document naming it exists then, and the kernel refuses a dangling resolver.
	if builder.settings.UseDNSObject {
		resolver = nil
	}
	routeObject := map[string]any{
		"rules":    rules,
		"rule_set": providers,
		"final":    final,
	}
	if resolver != nil {
		routeObject["default_domain_resolver"] = resolver
	}
	if strategy := strings.TrimSpace(stringValue(builder.nativeRoute["default_domain_match_strategy"])); strategy != "" {
		routeObject["default_domain_match_strategy"] = strategy
	}
	if builder.settings.TrafficStatsAlwaysOn() {
		routeObject["find_process"] = true
	}
	if builder.vpnMode {
		routeObject["auto_detect_interface"] = true
	}
	return routeObject, nil
}

// nativeRulesDeclareAdblockReject reports whether one of the already-filtered
// rules is the first-match adblock reject. The build re-adds that rule from the
// setting; duplicating it would change the config a document produces.
func nativeRulesDeclareAdblockReject(rules []any) bool {
	for _, item := range rules {
		rule, ok := item.(map[string]any)
		if !ok || nativeRuleAction(rule) != "reject" {
			continue
		}
		for _, tag := range nativeStringList(rule["rule_set"]) {
			if tag == configAdblockTag {
				return true
			}
		}
	}
	return false
}

// prepareNativeRule applies mode filtering and the outbound-reference check to
// one rule. Nested logical rules are filtered recursively.
func (builder *configBuilder) prepareNativeRule(rule map[string]any, mode outboundMode) (map[string]any, bool) {
	prepared, _ := configDeepCopyJSON(rule).(map[string]any)
	if prepared == nil {
		return nil, false
	}
	// `name` is the editor's own label for a rule — the route page renders it in
	// the list and deliberately keeps it when saving — but it is not a field of
	// the kernel's rule structs (option/rule.go), whose strict decoder refuses
	// the whole route object with `route.rules[0].name: json: unknown field
	// "name"`. Any rule the user named therefore made every build fail. The
	// label stays in the stored document; it just never reaches the kernel.
	delete(prepared, "name")
	action := nativeRuleAction(prepared)
	if (mode == outboundModeGlobal || mode == outboundModeDirect) &&
		(action == "route" || action == "bypass" || action == "route-options") {
		return nil, false
	}
	builder.applyTLSSpoofDefault(prepared, action)
	// The editor stores the override as a row flag, but the kernel spells it as
	// its own action and that action takes no fields (option/rule_action.go
	// registers it bare). Forwarding the flag made the kernel refuse the whole
	// route object with "unknown field sniff_override_dest".
	if action == "sniff" && boolOf(prepared["sniff_override_dest"]) {
		delete(prepared, "sniff_override_dest")
		delete(prepared, "sniffer")
		delete(prepared, "timeout")
		prepared["action"] = "sniff-override-destination"
	}
	if action == "logical" {
		nested, ok := prepared["rules"].([]any)
		if !ok {
			return nil, false
		}
		kept := make([]any, 0, len(nested))
		for _, item := range nested {
			nestedRule, ok := item.(map[string]any)
			if !ok {
				continue
			}
			if filtered, keep := builder.prepareNativeRule(nestedRule, mode); keep {
				kept = append(kept, filtered)
			}
		}
		if len(kept) == 0 {
			return nil, false
		}
		prepared["rules"] = kept
		return prepared, true
	}
	if action == "route" || action == "bypass" {
		tag := strings.TrimSpace(stringValue(prepared["outbound"]))
		if _, reason := nativeRouteOutboundID(tag, builder.inputs.Profiles); reason != "" {
			return nil, false
		}
	}
	return prepared, true
}

// nativeRuleSetProviders copies the document's provider list and applies the
// build-time download policy: deferred starts need a detour for remote sets, and
// every remote URL goes through the configured mirror.
func (builder *configBuilder) nativeRuleSetProviders() ([]any, error) {
	copyValue, _ := configDeepCopyJSON(builder.nativeRoute["rule_set"]).([]any)
	providers := make([]any, 0, len(copyValue)+1)
	for _, item := range copyValue {
		provider, ok := item.(map[string]any)
		if !ok {
			continue
		}
		// The mirror setting used to apply only to the adblock set and the
		// prerequisite sets, so the default route's own providers were fetched
		// straight from raw.githubusercontent.com whatever the user chose — on a
		// network that blocks it the kernel starts with empty rule-sets and the
		// private / CN / AI split silently does nothing. Every remote provider
		// goes through configMirrorLink now; it leaves a URL it cannot rewrite
		// (not raw.githubusercontent.com) exactly as written.
		if typeName, _ := provider["type"].(string); typeName == "remote" {
			if url, isString := provider["url"].(string); isString && url != "" {
				mirrored, err := configMirrorLink(url, builder.settings.RuleSetMirror)
				if err != nil {
					return nil, err
				}
				provider["url"] = mirrored
			}
		}
		if typeName, _ := provider["type"].(string); typeName == "remote" && builder.deferRuleSets {
			_, hasClient := provider["http_client"]
			_, hasDetour := provider["download_detour"]
			if !hasClient && !hasDetour {
				provider["http_client"] = map[string]any{"detour": tagProxy}
			}
		}
		providers = append(providers, provider)
	}
	if builder.settings.AdblockEnable && !builder.pre.ruleSetTags[configAdblockTag] {
		mirrored, err := configMirrorLink(configAdblockURL, builder.settings.RuleSetMirror)
		if err != nil {
			return nil, err
		}
		providers = append(providers, builder.remoteRuleSet(configAdblockTag, mirrored))
	}
	return providers, nil
}

// configDeepCopyJSON copies a decoded JSON value. The route object is copied
// before the build mutates it (provider detours, nested rule filtering), so the
// caller's snapshot is never changed by a build.
func configDeepCopyJSON(value any) any {
	if value == nil {
		return nil
	}
	encoded, err := json.Marshal(value)
	if err != nil {
		return nil
	}
	var copyValue any
	if err := json.Unmarshal(encoded, &copyValue); err != nil {
		return nil
	}
	return copyValue
}

// applyTLSSpoofDefault lets the global setting act as the default for a routing
// rule that names no spoof of its own. The kernel carries tls_spoof /
// tls_spoof_method on the rule action (option/rule_action.go), so the global
// value is injected there rather than into a field the kernel does not have.
// A rule that already names one keeps it: an explicit per-rule choice wins.
func (builder *configBuilder) applyTLSSpoofDefault(rule map[string]any, action string) {
	if action != "route" && action != "bypass" && action != "route-options" {
		return
	}
	settings := builder.settings
	// `tls_spoof` is the fake SNI the kernel presents
	// (common/tlsspoof.NewConn(conn, method, fakeSNI)), not an on/off flag, so
	// there is nothing to inject until a hostname is configured.
	spoof := strings.TrimSpace(settings.TLSSpoof)
	if !settings.TLSSpoofDefaultOn || spoof == "" {
		return
	}
	if _, present := rule["tls_spoof"]; present {
		return
	}
	rule["tls_spoof"] = spoof
	if method := strings.TrimSpace(settings.TLSSpoofMethod); method != "" {
		if _, present := rule["tls_spoof_method"]; !present {
			rule["tls_spoof_method"] = method
		}
	}
}
