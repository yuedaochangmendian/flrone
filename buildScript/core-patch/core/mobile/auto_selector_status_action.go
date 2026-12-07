// The running auto-selectors' status, read from the core the service engine
// owns. The old Kotlin AutoSelectorRuntime is only a shadow in FFI mode (it
// never attaches to the Dart-owned box), so the selector page stayed "idle"
// while the kernel was actually ranking. This action queries the same
// Instance.QueryAutoSelectors the typed gobind surface exposes and answers the
// status JSON the page already understands.
//
// Selector identity never comes from the outbound tag: generated configs use
// `proxy`/`warp-bypass` for the group, and custom full configs may use any tag.
// An explicit profile id/name wins, otherwise the Dart-owned selection document
// resolves the running selector; only an unambiguous single autoselector row is
// used when neither source is available.
package mobile

import (
	"encoding/json"
	"strconv"
	"strings"
	"time"
)

const autoSelectorStatusMethod Method = "autoSelectorStatus"

func init() {
	register(autoSelectorStatusMethod, handleAutoSelectorStatus)
}

type autoSelectorIdentity struct {
	ProfileID int64
	Name      string
	Tag       string
}

func (identity autoSelectorIdentity) explicit() bool {
	return identity.ProfileID > 0 || strings.TrimSpace(identity.Name) != ""
}

type autoSelectorStatusRequest struct {
	ProfileID  int64  `json:"profileId,omitempty"`
	SelectorID int64  `json:"selectorId,omitempty"`
	Name       string `json:"name,omitempty"`
	Tag        string `json:"tag,omitempty"`
}

func (request autoSelectorStatusRequest) identity() autoSelectorIdentity {
	id := request.ProfileID
	if id == 0 {
		id = request.SelectorID
	}
	return autoSelectorIdentity{
		ProfileID: id,
		Name:      strings.TrimSpace(request.Name),
		Tag:       strings.TrimSpace(request.Tag),
	}
}

type selectorDocumentSnapshot struct {
	document          *profilesDocument
	profiles          []simpleConfigProfile
	rowsByID          map[int64]row
	autoRows          []row
	selectedProfileID int64
}

// loadSelectorDocumentSnapshot reads profiles.json and the selection document
// once per status/action call, so plan and pin cannot mix two document writes.
func loadSelectorDocumentSnapshot() (*selectorDocumentSnapshot, error) {
	document, err := readProfilesDocument()
	if err != nil {
		return nil, err
	}
	profiles, err := simpleConfigProfilesFromDocument(document)
	if err != nil {
		return nil, err
	}
	snapshot := &selectorDocumentSnapshot{
		document: document,
		profiles: profiles,
		rowsByID: make(map[int64]row, len(document.Profiles)),
	}
	for _, profileRow := range document.Profiles {
		id := rowInt64(profileRow, "id")
		if id > 0 {
			snapshot.rowsByID[id] = profileRow
		}
		if rowString(profileRow, "type") == "autoselector" {
			snapshot.autoRows = append(snapshot.autoRows, profileRow)
		}
	}
	if dir, dirErr := documentsDir(); dirErr == nil {
		if selection, selectionErr := readProfileSelection(dir); selectionErr == nil && selection != nil {
			snapshot.selectedProfileID = selection.SelectedProfileID
		}
	}
	return snapshot, nil
}

// resolveSelectorRow resolves the profile row that owns a running selector.
// The outbound tag is not a profile name: it is `proxy`/`warp-bypass` for
// generated configs and arbitrary text for custom full configs.
func resolveSelectorRow(snapshot *selectorDocumentSnapshot, identity autoSelectorIdentity) (row, bool) {
	if snapshot == nil {
		return nil, false
	}
	if identity.ProfileID > 0 {
		if profileRow, ok := snapshot.rowsByID[identity.ProfileID]; ok && rowString(profileRow, "type") == "autoselector" {
			return profileRow, true
		}
		return nil, false
	}
	if name := strings.TrimSpace(identity.Name); name != "" {
		for _, profileRow := range snapshot.autoRows {
			if rowString(profileRow, "name") == name {
				return profileRow, true
			}
		}
		return nil, false
	}
	if snapshot.selectedProfileID > 0 {
		if profileRow, ok := snapshot.rowsByID[snapshot.selectedProfileID]; ok && rowString(profileRow, "type") == "autoselector" {
			return profileRow, true
		}
	}
	// Only an unambiguous single selector may be inferred; never pick the first
	// row of a multi-selector document.
	if len(snapshot.autoRows) == 1 {
		return snapshot.autoRows[0], true
	}
	return nil, false
}

func selectorPlanForRow(snapshot *selectorDocumentSnapshot, profileRow row) (*configSelectorPlan, simpleConfigProfile, bool) {
	if snapshot == nil {
		return nil, simpleConfigProfile{}, false
	}
	profile, ok := simpleConfigProfileFromRow(profileRow)
	if !ok {
		return nil, profile, false
	}
	selector, invalid := configParseSelectorProfile(profile)
	if invalid {
		return nil, profile, false
	}
	plan := configPlanSelector(profile.ID, selector, snapshot.profiles, snapshot.document.Groups, time.Now().Unix())
	return plan, profile, true
}

func idleAutoSelectorStatusReply() map[string]any {
	return map[string]any{"status": `{"phase":"idle"}`, "selectors": `[]`}
}

func handleAutoSelectorStatus(raw json.RawMessage) (any, error) {
	var request autoSelectorStatusRequest
	if len(strings.TrimSpace(string(raw))) > 0 {
		if err := json.Unmarshal(raw, &request); err != nil {
			return nil, err
		}
	}
	instance, err := currentInstance()
	if err != nil {
		return idleAutoSelectorStatusReply(), nil
	}
	iterator := instance.QueryAutoSelectors()
	statuses := make([]*AutoSelectorStatus, 0, iterator.Len())
	for iterator.HasNext() {
		statuses = append(statuses, iterator.Next())
	}
	if len(statuses) == 0 {
		return idleAutoSelectorStatusReply(), nil
	}
	snapshot, snapshotErr := loadSelectorDocumentSnapshot()
	if snapshotErr != nil {
		snapshot = nil
	}
	return buildAutoSelectorStatusReply(statuses, snapshot, request.identity(), loadAutoSelectorSettingsValues()), nil
}

func loadAutoSelectorSettingsValues() map[string]string {
	rows, _, err := readDocument(settingsDocumentName)
	if err != nil {
		return nil
	}
	return settingsRowsByKey(rows)
}

// autoSelectorRuntimeTag is the group tag the generated config gives the
// selected auto-selector, matching buildAutoSelectorGroup in
// config_build_selector.go.
func autoSelectorRuntimeTag(settingsValues map[string]string) string {
	if configSettingBoolValue(settingsValues, "enable_warp") {
		return tagWarpBypass
	}
	return tagProxy
}

// buildAutoSelectorStatusReply keeps the legacy top-level `status` field for
// the current page and adds every running selector as `selectors` (a JSON
// string, like `status`, because nested maps are not sent through the platform
// codec). The primary entry follows the explicit identity or the generated
// group tag inferred from settings; it never treats proxy/warp-bypass as a
// profile name.
func buildAutoSelectorStatusReply(
	statuses []*AutoSelectorStatus,
	snapshot *selectorDocumentSnapshot,
	identity autoSelectorIdentity,
	settingsValues map[string]string,
) map[string]any {
	if len(statuses) == 0 {
		return idleAutoSelectorStatusReply()
	}
	profileRow, _ := resolveSelectorRow(snapshot, identity)
	plan, profile, planned := selectorPlanForRow(snapshot, profileRow)
	if !planned {
		profile = simpleConfigProfile{}
		plan = nil
	}

	primaryTag := identity.Tag
	if primaryTag == "" && planned {
		primaryTag = autoSelectorRuntimeTag(settingsValues)
	}
	primaryIndex := 0
	for index, status := range statuses {
		if primaryTag != "" && status.Tag == primaryTag {
			primaryIndex = index
			break
		}
	}
	// Only the group the app itself generated can be described by the profiles
	// document: a generated config holds at most one auto-selector group, tagged
	// `proxy`/`warp-bypass`, while every other running group comes from a custom
	// full config whose member tags the user authored. Mapping the resolved plan
	// onto those would report another selector's profile ids as their members.
	ownerIndex := selectorStatusPlanOwnerIndex(statuses, primaryTag, planned)
	// The member ids of the running group's order, not the plan recomputed now:
	// a latency test can reorder plan.build after the kernel was built, and then
	// pool-<i>-0 would name a different profile than the one the core ranks.
	runningMembers := selectorRuntimeMembers(plan, profile.ID)

	selectorObjects := make([]map[string]any, 0, len(statuses))
	for index, status := range statuses {
		statusProfile := simpleConfigProfile{}
		var statusPlan *configSelectorPlan
		var statusMembers []configSelectorBuiltMember
		if index == ownerIndex {
			statusProfile, statusPlan = profile, plan
			statusMembers = runningMembers
		}
		selectorObjects = append(selectorObjects, autoSelectorStatusJSON(status, statusProfile, statusPlan, statusMembers))
	}
	primary, _ := json.Marshal(selectorObjects[primaryIndex])
	all, _ := json.Marshal(selectorObjects)
	return map[string]any{"status": string(primary), "selectors": string(all)}
}

// selectorStatusPlanOwnerIndex picks the one running status whose plan must be
// the resolved profiles-document plan, or -1 when no status may borrow it.
// Identity is the kernel group tag: a generated config tags its only
// auto-selector group `proxy` (or `warp-bypass` when WARP takes proxy), so a
// status with that tag is the one the document describes. A settings edit can
// change the derived tag while the core still runs the config built from the
// previous settings; with exactly one running selector there is nothing else it
// could be. Everything else reports -1 with its raw tag kept for diagnostics,
// instead of borrowing the primary selector's plan.
func selectorStatusPlanOwnerIndex(statuses []*AutoSelectorStatus, primaryTag string, planned bool) int {
	if !planned || len(statuses) == 0 {
		return -1
	}
	if primaryTag != "" {
		for index, status := range statuses {
			if status.Tag == primaryTag {
				return index
			}
		}
	}
	if len(statuses) == 1 {
		return 0
	}
	return -1
}

// autoSelectorStatusJSON renders one running selector. A nil plan/profile means
// this group is not the generated one the profiles document describes (custom
// full config): selector_id, every member id and pinned_id stay -1 while `tag`
// and `pinned_tag` carry the core's own names for diagnostics.
func autoSelectorStatusJSON(status *AutoSelectorStatus, profile simpleConfigProfile, plan *configSelectorPlan, memberMapping []configSelectorBuiltMember) map[string]any {
	selectorID := int64(-1)
	selectorName := status.Tag
	if profile.ID > 0 {
		selectorID = profile.ID
		selectorName = profile.Name
	}
	members := make([]any, 0, status.Members().Len())
	for iter := status.Members(); iter.HasNext(); {
		member := iter.Next()
		memberID := selectorMemberIDIn(memberMapping, member.Tag)
		members = append(members, map[string]any{
			"id":                memberID,
			"tag":               member.Tag,
			"name":              selectorMemberDisplayName(plan, memberID, member.Tag),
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
	return map[string]any{
		"selector_id":        selectorID,
		"selector_name":      selectorName,
		"tag":                status.Tag,
		"phase":              status.Phase,
		"core_phase":         status.Phase,
		"selected_name":      status.Selected,
		"selected_udp":       status.SelectedUDP,
		"pinned_id":          selectorPinnedIDFromStatus(memberMapping, status.Pinned),
		"pinned_tag":         status.Pinned,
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
}

// selectorPinnedIDFromStatus maps the core's pinned member tag through the
// running member order. An empty or non-canonical pin means automatic; the
// stored document pin is deliberately not consulted.
func selectorPinnedIDFromStatus(members []configSelectorBuiltMember, pinnedTag string) int64 {
	if strings.TrimSpace(pinnedTag) == "" {
		return -1
	}
	return selectorMemberIDIn(members, pinnedTag)
}

// selectorPlanFor remains the small helper used by focused tests. Runtime
// actions use the snapshot helpers above so one call reads each document once.
func selectorPlanFor(selectorName string) *configSelectorPlan {
	snapshot, err := loadSelectorDocumentSnapshot()
	if err != nil {
		return nil
	}
	profileRow, ok := resolveSelectorRow(snapshot, autoSelectorIdentity{Name: strings.TrimSpace(selectorName)})
	if !ok {
		return nil
	}
	plan, _, ok := selectorPlanForRow(snapshot, profileRow)
	if !ok {
		return nil
	}
	return plan
}

// selectorMemberID maps a canonical kernel member tag (`pool-<i>-0`) through
// the plan's own order; kept for tests that describe a plan directly.
func selectorMemberID(plan *configSelectorPlan, tag string) int64 {
	if plan == nil {
		return -1
	}
	return selectorMemberIDIn(selectorPlanMembers(plan), tag)
}

// selectorMemberIDIn maps a canonical kernel member tag through one member
// order (the running build's, or a plan's for tests). -1 when the tag is not
// part of that order.
func selectorMemberIDIn(members []configSelectorBuiltMember, tag string) int64 {
	index, ok := configSelectorTagIndex(tag)
	if !ok {
		return -1
	}
	for _, member := range members {
		if member.index == index {
			return member.id
		}
	}
	return -1
}

// configSelectorTagIndex parses one canonical kernel member tag
// (`pool-<index>-0`) back to its plan index.
func configSelectorTagIndex(tag string) (int, bool) {
	prefix := configSelectorPoolChainPrefix + "-"
	suffix := "-0"
	if !strings.HasPrefix(tag, prefix) || !strings.HasSuffix(tag, suffix) ||
		len(tag) <= len(prefix)+len(suffix) {
		return 0, false
	}
	middle := tag[len(prefix) : len(tag)-len(suffix)]
	index, err := strconv.Atoi(middle)
	if err != nil || index < 0 || configSelectorMemberTag(index) != tag {
		return 0, false
	}
	return index, true
}

// selectorPlanMembers is the plan's own mapping, for the fallback path and for
// tests that describe a plan directly.
func selectorPlanMembers(plan *configSelectorPlan) []configSelectorBuiltMember {
	if plan == nil {
		return nil
	}
	members := make([]configSelectorBuiltMember, 0, len(plan.build))
	for index, id := range plan.build {
		members = append(members, configSelectorBuiltMember{index: index, id: id})
	}
	return members
}

// selectorRuntimeMemberIDs is the member order the running kernel carries: the
// last successful build's record when it describes this selector, otherwise the
// recomputed plan (an older process, or no build record yet).
func selectorRuntimeMembers(plan *configSelectorPlan, profileID int64) []configSelectorBuiltMember {
	if members, ok := configSelectorBuiltMembers(profileID); ok {
		return members
	}
	return selectorPlanMembers(plan)
}

// selectorMemberDisplayName is the profile name behind one running member; the
// kernel tag is only the last resort (a member deleted since the build).
func selectorMemberDisplayName(plan *configSelectorPlan, id int64, fallback string) string {
	if plan != nil && id > 0 {
		if member := plan.byID[id]; member != nil {
			if name := strings.TrimSpace(member.profile.Name); name != "" {
				return name
			}
			if name := strings.TrimSpace(member.displayName()); name != "" {
				return name
			}
		}
	}
	return fallback
}
