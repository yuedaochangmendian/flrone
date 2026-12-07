// The generated auto-selector's build-time member mapping.
//
// A running kernel carries the members its config was built with, tagged
// `pool-<plan index>-0` where the index is the member's position in the plan
// the build used. The status and pin actions cannot recover that mapping from
// the current documents: profiles.json keeps moving while the kernel runs (a
// latency test reorders the plan, a member can be deleted or edited), and a
// plan recomputed for a status read would then map a running tag to a different
// profile. The build is the only point where the truth is known, so the
// production configBuild action records it here.
//
// The record is deliberately process-wide: one action bus, one running kernel,
// and the status/pin actions run in the same process as the build. It is keyed
// by the selector's profile id, so a status read for another selector (or a
// fast-path start in a fresh process, where no build ran) falls back to the
// recomputed plan rather than borrowing a mapping that is not its own.
package mobile

import "sync"

// configSelectorBuiltMember is one accepted member of the generated group: the
// plan index its kernel tag carries and the profile id behind it.
type configSelectorBuiltMember struct {
	index int
	id    int64
}

var configSelectorBuildRecord = struct {
	sync.RWMutex
	profileID int64
	members   []configSelectorBuiltMember
}{}

// recordConfigSelectorBuild replaces the record with the member mapping one
// successful build emitted. An empty list clears it: a build without a selector
// must not leave a previous build's mapping behind for the same profile id.
func recordConfigSelectorBuild(profileID int64, members []configSelectorBuiltMember) {
	configSelectorBuildRecord.Lock()
	defer configSelectorBuildRecord.Unlock()
	if profileID <= 0 || len(members) == 0 {
		configSelectorBuildRecord.profileID = 0
		configSelectorBuildRecord.members = nil
		return
	}
	configSelectorBuildRecord.profileID = profileID
	configSelectorBuildRecord.members = append([]configSelectorBuiltMember(nil), members...)
}

// configSelectorBuiltMembers answers the recorded member mapping for one
// selector, or false when this process has not built that selector.
func configSelectorBuiltMembers(profileID int64) ([]configSelectorBuiltMember, bool) {
	if profileID <= 0 {
		return nil, false
	}
	configSelectorBuildRecord.RLock()
	defer configSelectorBuildRecord.RUnlock()
	if configSelectorBuildRecord.profileID != profileID || len(configSelectorBuildRecord.members) == 0 {
		return nil, false
	}
	return append([]configSelectorBuiltMember(nil), configSelectorBuildRecord.members...), true
}

// resetConfigSelectorBuildRecord is the test seam: one case's build must not
// decide another case's mapping.
func resetConfigSelectorBuildRecord() {
	configSelectorBuildRecord.Lock()
	configSelectorBuildRecord.profileID = 0
	configSelectorBuildRecord.members = nil
	configSelectorBuildRecord.Unlock()
}
