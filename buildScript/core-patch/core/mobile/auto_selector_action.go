// Pin / recheck a running auto-selector. The UI's live status now comes from
// the kernel, so the actions that change it must reach the same Instance; the
// old Kotlin AutoSelectorRuntime only posted a notice.
package mobile

import (
	"encoding/json"
	"strconv"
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
	// Tag optionally narrows to one selector (the kernel group tag).
	Tag string `json:"tag,omitempty"`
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
	tag := strings.TrimSpace(request.Tag)
	switch request.Action {
	case "recheck":
		if err := instance.AutoSelectorAction(tag, "recheck", ""); err != nil {
			return nil, err
		}
		return map[string]any{"ok": true}, nil
	case "select":
		member := ""
		if request.MemberID >= 0 {
			plan := selectorPlanFor(tag)
			poolTag := selectorPoolTagForMember(plan, request.MemberID)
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

// selectorPoolTagForMember is the inverse of selectorMemberID: the kernel
// `pool-<i>` tag for a planned profile id.
func selectorPoolTagForMember(plan *configSelectorPlan, id int64) string {
	if plan == nil || id < 0 {
		return ""
	}
	for index, memberID := range plan.build {
		if memberID == id {
			return configSelectorPoolChainPrefix + "-" + strconv.Itoa(index)
		}
	}
	return ""
}
