// ADR 0008 S4: the Dart-owned selection document, read only by Go.
//
// Dart writes `<basePath>/documents/profile_selection.json` immediately before
// a start build and on every UI selection:
//
//     {"version":1,"selectedProfileId":N,"currentGroupId":N,"updatedAt":epochMs}
//
// This package never writes it. A start build reads it as its only selection
// source; `loadSimpleConfigInputs` treats an absent or malformed document as a
// hard error (the host must persist it first), never as a fallback to settings.
// The fixture loader and the buildTest entry keep the settings path so their
// frozen expectations stay valid; that is a test-only source, not a migration
// gate.

package mobile

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
)

const profileSelectionDocumentName = "profile_selection.json"

// profileSelection is the typed, validated form of the selection document.
// UpdatedAt is part of the wire contract and is validated as present (> 0);
// the current builder does not compare timestamps (the migration gate compares
// ids instead), but it is exposed so a future reader can.
type profileSelection struct {
	SelectedProfileID int64
	CurrentGroupID    int64
	UpdatedAt         int64
}

// readProfileSelection loads Dart's selection document from one documents
// directory. It reports the document's state and never decides policy; the
// caller chooses what an absent or invalid document means:
//
//   - (nil, nil): the file is absent;
//   - (nil, error): the file exists but is unreadable or parses to an invalid
//     shape (the error is the cause the caller can report);
//   - (selection, nil): a valid document.
//
// A start build makes the first two outcomes fatal
// (`simpleConfigSelectionFromInputs`): ADR 0008 S4 says `config.build` reads the
// document as its only selection source and must never fall back to settings,
// because a fallback could silently start a profile other than the one the UI
// showed. There is no production fallback to settings — the fixture and
// buildTest entries that keep the settings selection are test-only sources, not
// a migration path. The auto-selector status read treats absence/invalid as
// "no selection" because it only decorates a status.
func readProfileSelection(dir string) (*profileSelection, error) {
	path := filepath.Join(dir, profileSelectionDocumentName)
	data, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		// An unreadable file (permissions, a directory in its place) is a
		// transient local problem, not a reason to fail config.build.
		return nil, err
	}
	return parseProfileSelection(data)
}

// parseProfileSelection validates the exact wire shape Dart writes. A wrong
// version, a non-positive selected id, a missing/invalid updatedAt or malformed
// JSON all return an error; a start build reports that as a hard failure and
// never falls back to settings. Unknown extra keys are tolerated (a newer Dart
// adding informational fields must not break an older Go); the four known keys
// and their types are the contract. Whether the selected id still names a
// profile in profiles.json is the caller's business, not a wire-shape error.
func parseProfileSelection(data []byte) (*profileSelection, error) {
	var wire struct {
		Version           int   `json:"version"`
		SelectedProfileID int64 `json:"selectedProfileId"`
		CurrentGroupID    int64 `json:"currentGroupId"`
		UpdatedAt         int64 `json:"updatedAt"`
	}
	if err := json.Unmarshal(data, &wire); err != nil {
		return nil, err
	}
	if wire.Version != 1 {
		return nil, errors.New("profile_selection.json has unsupported version")
	}
	if wire.SelectedProfileID <= 0 {
		return nil, errors.New("profile_selection.json has no selected profile")
	}
	if wire.CurrentGroupID < 0 {
		return nil, errors.New("profile_selection.json has an invalid current group")
	}
	if wire.UpdatedAt <= 0 {
		return nil, errors.New("profile_selection.json has no valid updatedAt")
	}
	return &profileSelection{
		SelectedProfileID: wire.SelectedProfileID,
		CurrentGroupID:    wire.CurrentGroupID,
		UpdatedAt:         wire.UpdatedAt,
	}, nil
}
