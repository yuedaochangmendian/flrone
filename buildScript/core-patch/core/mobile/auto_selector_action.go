// Pin / recheck a running auto-selector. The UI's live status now comes from
// the kernel, so the actions that change it must reach the same Instance; the
// old Kotlin AutoSelectorRuntime only posted a notice.
package mobile

import (
	"encoding/json"
	"strings"
)

const autoSelectorActionMethod Method = "autoSelectorAction"

func init() {
	register(autoSelectorActionMethod, handleAutoSelectorAction)
}

type autoSelectorActionRequest struct {
	// Action is "select" or "recheck".
	Action string `json:"action"`
	// MemberID is the profile id to pin; < 0 returns to automatic.
	MemberID int64 `json:"memberId"`
	// ProfileID / SelectorID / Name identify the selector profile explicitly.
	// When absent, the Dart-owned selection document is used.
	ProfileID  int64  `json:"profileId,omitempty"`
	SelectorID int64  `json:"selectorId,omitempty"`
	Name       string `json:"name,omitempty"`
	// Tag is the kernel group tag. It is kept for explicit callers and for
	// compatibility; it is never used to find a profile row.
	Tag string `json:"tag,omitempty"`
}

func (request autoSelectorActionRequest) identity() autoSelectorIdentity {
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

func handleAutoSelectorAction(raw json.RawMessage) (any, error) {
	var request autoSelectorActionRequest
	if len(strings.TrimSpace(string(raw))) > 0 {
		if err := json.Unmarshal(raw, &request); err != nil {
			return nil, err
		}
	}
	instance, err := currentInstance()
	if err != nil {
		return nil, errInstanceNotRunning
	}

	iterator := instance.QueryAutoSelectors()
	runtimeTags := make(map[string]bool, iterator.Len())
	for iterator.HasNext() {
		runtimeTags[iterator.Next().Tag] = true
	}

	snapshot, snapshotErr := loadSelectorDocumentSnapshot()
	if snapshotErr != nil {
		snapshot = nil
	}
	identity := request.identity()
	profileRow, resolved := resolveSelectorRow(snapshot, identity)
	var plan *configSelectorPlan
	if resolved {
		plan, _, _ = selectorPlanForRow(snapshot, profileRow)
	}
	tag, tagErr := autoSelectorActionRuntimeTag(identity, resolved, runtimeTags, loadAutoSelectorSettingsValues())
	if tagErr != nil {
		return nil, tagErr
	}

	switch request.Action {
	case "recheck":
		if err := instance.AutoSelectorAction(tag, "recheck", ""); err != nil {
			return nil, err
		}
		return map[string]any{"ok": true}, nil
	case "select":
		member := ""
		if request.MemberID >= 0 {
			selectorProfileID := int64(0)
			if resolved {
				selectorProfileID = rowInt64(profileRow, "id")
			}
			poolTag := selectorPoolTagForMemberIn(selectorRuntimeMembers(plan, selectorProfileID), request.MemberID)
			if poolTag == "" {
				return nil, profileUnsupported("the pinned member is not in the running selector plan")
			}
			member = poolTag
		}
		if err := instance.AutoSelectorAction(tag, "select", member); err != nil {
			return nil, err
		}
		return map[string]any{"ok": true}, nil
	default:
		return nil, profileUnsupported("autoSelectorAction: action must be select or recheck")
	}
}

// autoSelectorActionRuntimeTag selects the kernel action's group tag. An
// explicit tag is always honored. Otherwise the generated group tag is derived
// from settings and used only when the running core actually has it; an
// explicit selector identity that cannot be found is an error instead of a
// silent action on the wrong selector.
func autoSelectorActionRuntimeTag(
	identity autoSelectorIdentity,
	resolved bool,
	runtimeTags map[string]bool,
	settingsValues map[string]string,
) (string, error) {
	if identity.Tag != "" {
		return identity.Tag, nil
	}
	if !resolved {
		return "", nil
	}
	derived := autoSelectorRuntimeTag(settingsValues)
	if derived != "" && (len(runtimeTags) == 0 || runtimeTags[derived]) {
		return derived, nil
	}
	if identity.explicit() {
		return "", profileUnsupported("no running auto-selector matches the requested selector")
	}
	return "", nil
}

// selectorPoolTagForMember maps a profile id through the plan's own order;
// kept for tests that describe a plan directly.
func selectorPoolTagForMember(plan *configSelectorPlan, id int64) string {
	if plan == nil {
		return ""
	}
	return selectorPoolTagForMemberIn(selectorPlanMembers(plan), id)
}

// selectorPoolTagForMemberIn is the inverse of selectorMemberIDIn: the kernel's
// canonical `pool-<i>-0` tag for a profile id in one member order.
func selectorPoolTagForMemberIn(members []configSelectorBuiltMember, id int64) string {
	if id < 0 {
		return ""
	}
	for _, member := range members {
		if member.id == id {
			return configSelectorMemberTag(member.index)
		}
	}
	return ""
}
