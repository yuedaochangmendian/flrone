// The running auto-selector's status, read from the core the service engine
// owns. The old Kotlin AutoSelectorRuntime is only a shadow in FFI mode (it
// never attaches to the Dart-owned box), so the selector page stayed "idle"
// while the kernel was actually ranking. This action queries the same
// Instance.QueryAutoSelectors the typed gobind surface exposes and answers the
// status JSON the page already understands.
package mobile

import (
	"encoding/json"
	"strings"
	"time"
)

const autoSelectorStatusMethod Method = "autoSelectorStatus"

func init() {
	register(autoSelectorStatusMethod, handleAutoSelectorStatus)
}

func handleAutoSelectorStatus(raw json.RawMessage) (any, error) {
	instance, err := currentInstance()
	if err != nil {
		// No running core: the page shows its idle/not-running state.
		return map[string]any{"status": `{"phase":"idle"}`}, nil
	}
	statuses := instance.QueryAutoSelectors()
	if !statuses.HasNext() {
		return map[string]any{"status": `{"phase":"idle"}`}, nil
	}
	status := statuses.Next()
	plan := selectorPlanFor(status.Tag)
	members := []any{}
	iter := status.Members()
	for iter.HasNext() {
		member := iter.Next()
		members = append(members, map[string]any{
			"id":                selectorMemberID(plan, member.Tag),
			"tag":               member.Tag,
			"name":              member.Tag,
			"selected":          member.Selected,
			"selected_udp":      member.SelectedUDP,
			"state":             member.State,
			"rank":              member.Rank,
			"qualified":         member.Qualified,
			"active":            member.Active,
			"average_ms":        member.AverageMs,
			"deviation_ms":      member.DeviationMs,
			"min_ms":            member.MinMs,
			"max_ms":            member.MaxMs,
			"samples":           member.Samples,
			"failures":          member.Failures,
			"probes":            member.Probes,
			"last_ok_ms":        member.LastOkMs,
			"last_probe_ms":     member.LastProbeMs,
			"cooldown_until_ms": member.CooldownUntilMs,
			"last_error":        member.LastError,
		})
	}
	document := map[string]any{
		"phase":              status.Phase,
		"core_phase":         status.Phase,
		"selector_name":      status.Tag,
		"selected_name":      status.Selected,
		"selected_udp":       status.SelectedUDP,
		"pinned_id":          selectorPinnedID(status.Tag),
		"strategy":           status.Strategy,
		"members_total":      status.MembersTotal,
		"members_probed":     status.MembersProbed,
		"members_alive":      status.MembersAlive,
		"members_qualified":  status.MembersQualified,
		"members_cooldown":   status.MembersCooldown,
		"probes_in_flight":   status.ProbesInFlight,
		"rounds_completed":   status.RoundsCompleted,
		"last_round_ms":      status.LastRoundMs,
		"next_round_ms":      status.NextRoundMs,
		"last_switch_ms":     status.LastSwitchMs,
		"last_switch_reason": status.LastSwitchReason,
		"suspended":          status.Suspended,
		"exhausted_since_ms": status.SuspendedSinceMs,
		"balance":            status.Balance,
		"members":            members,
	}
	encoded, err := json.Marshal(document)
	if err != nil {
		return nil, err
	}
	return map[string]any{"status": string(encoded)}, nil
}

// selectorPlanFor rebuilds the selector's member plan from the profiles
// document so the kernel's `pool-<i>` tags can answer a profile id. The plan
// is the same one the config builder uses; no second model.
func selectorPlanFor(selectorTag string) *configSelectorPlan {
	document, err := readProfilesDocument()
	if err != nil {
		return nil
	}
	profiles, err := simpleConfigProfilesFromDocument(document)
	if err != nil {
		return nil
	}
	var selected row
	fallback := row(nil)
	for _, row := range document.Profiles {
		if rowString(row, "type") != "autoselector" {
			continue
		}
		if fallback == nil {
			fallback = row
		}
		if strings.TrimSpace(selectorTag) != "" && rowString(row, "name") == selectorTag {
			selected = row
			break
		}
	}
	if selected == nil {
		selected = fallback
	}
	if selected == nil {
		return nil
	}
	profile, ok := simpleConfigProfileFromRow(selected)
	if !ok {
		return nil
	}
	selector, ok := configParseSelectorProfile(profile)
	if !ok {
		return nil
	}
	return configPlanSelector(profile.ID, selector, profiles, document.Groups, time.Now().Unix())
}

// selectorMemberID maps a kernel member tag (`pool-<i>`) to the planned
// profile id at that index; -1 when the tag or plan is not available.
func selectorMemberID(plan *configSelectorPlan, tag string) int64 {
	if plan == nil {
		return -1
	}
	prefix := configSelectorPoolChainPrefix + "-"
	if !strings.HasPrefix(tag, prefix) {
		return -1
	}
	suffix := strings.TrimPrefix(tag, prefix)
	if suffix == "" {
		return -1
	}
	index := 0
	for _, char := range suffix {
		if char < '0' || char > '9' {
			return -1
		}
		index = index*10 + int(char-'0')
		if index >= len(plan.build) {
			return -1
		}
	}
	if index >= len(plan.build) {
		return -1
	}
	return plan.build[index]
}

// selectorPinnedID reads the stored pin from the profiles document Dart owns.
// The core status identifies the selector by tag; the page's pin action needs
// the member's profile id.
func selectorPinnedID(tag string) int64 {
	document, err := readProfilesDocument()
	if err != nil {
		return -1
	}
	fallback := int64(-1)
	for _, row := range document.Profiles {
		if rowString(row, "type") != "autoselector" {
			continue
		}
		var object map[string]any
		if json.Unmarshal([]byte(rowString(row, "outbound_json")), &object) != nil {
			continue
		}
		pinned := int64(configJSONInt(object["pinned_id"]))
		if strings.TrimSpace(tag) != "" && rowString(row, "name") == tag {
			return pinned
		}
		if fallback < 0 {
			fallback = pinned
		}
	}
	return fallback
}
