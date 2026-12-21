// Versioned JSON documents owned by the kernel (ADR 0002, phase 3c).
//
// Phase 3b moved the Kotlin reads onto a JSON document set and left the writer in Kotlin.
// That is one writer too many once the Go dispatcher also needs to answer route actions, so
// this file makes Go the ONLY writer: the kernel reads and writes
// `<basePath>/documents/<name>.json`, and Kotlin keeps a read-only view of the
// same file (RouteJsonStore).
//
// There is no legacy route format: the retired per-profile documents are never read or
// written here. A missing `route_object.json` reads as the bundled default route
// object (`route_object.go`), while an existing document with an empty rows array stays
// empty — deleting every default rule does not resurrect them on the next start.
//
// `basePath` is the app's private files directory: the host sets it in SetupOptions
// (`CoreRuntime.setup` -> `app.filesDir`), and Setup mkdir's it before anything else runs,
// so this package can rely on it existing without asking the platform.
//
// The row shape is deliberately identical to the Kotlin writer's: a flat object per row
// keyed by Room's own column names. That is what makes the Kotlin side able to keep reading
// after the writer changes hands, and what makes the one-time Room export reusable as the
// initial file.
package mobile

import (
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
)

const documentsDirName = "documents"

// routeStoreMu serialises every read-modify-write. The dispatcher runs each action on its
// own goroutine, and two concurrent saves racing on one document is exactly the lost-update
// this lock exists to prevent. It only guards this process: the writers outside it (the
// Dart whole-set replace) share the cross-process route document lock instead
// (lockRouteDocument / document_lock.go, D-10 §5.2), and every write path here holds both.
var routeStoreMu sync.Mutex

// The three durable-write steps are seams so a unit test can assert the exact
// fsync order (GO-09) without depending on the host filesystem's fsync support.
// Production uses the real file sync, rename and best-effort directory sync.
var (
	syncDocumentFile = func(file *os.File) error { return file.Sync() }
	renameDocument   = os.Rename
	syncDocumentDir  = func(dir string) error {
		handle, err := os.Open(dir)
		if err != nil {
			return err
		}
		defer handle.Close()
		return handle.Sync()
	}
)

// cleanupDocumentTemps drops temp files a previous process left between
// CreateTemp and Rename. Only the kernel's own `route_object.json.*.tmp` is
// touched.
//
// It used to accept anything ending in `.tmp` and containing `.json.`, which
// also matches the OTHER writers' scratch files in the same directory: Kotlin's
// `settings.json.<nano>-0.tmp` / `markers.json.<nano>-0.tmp` (DocumentAtomicWrite)
// and Dart's `profiles.json.<micros>.tmp` / `profile_selection.json.<micros>.tmp`.
// Setup runs concurrently with the host's own cold-start writes, so deleting one
// of those between its write and its rename made the real write fail.
func cleanupDocumentTemps(dir string) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return
	}
	prefix := routeObjectDocumentName + ".json."
	for _, entry := range entries {
		name := entry.Name()
		if entry.IsDir() || !strings.HasSuffix(name, ".tmp") ||
			!strings.HasPrefix(name, prefix) {
			continue
		}
		_ = os.Remove(filepath.Join(dir, name))
	}
}

// documentsDir is `<basePath>/documents`. An empty basePath means the host has not called
// Setup yet, which is a programming error rather than a transient state.
func documentsDir() (string, error) {
	// Read the path trio as one snapshot so a concurrent Setup cannot swap in a
	// new base path midway through resolving a document.
	base, _, _ := setupPaths()
	if base == "" {
		return "", errors.New("kernel base path is not set; the host must call setup first")
	}
	return filepath.Join(base, documentsDirName), nil
}

// row is one document row: Room's column names to JSON values.
type row map[string]any

// document is one file: a versioned envelope around rows.
//
// Version 2 adds Revision, a monotonic counter for optimistic concurrency on the
// action bus: a client edits a snapshot at version N and sends its patch with
// baseVersion=N; Go (the only writer) refuses it once the stored revision has
// moved on. Version 1 files are still read with Revision 0, so an upgrade never
// has to rewrite the document just to attach a counter.
type document struct {
	Version  int    `json:"version"`
	Name     string `json:"name"`
	Rows     []row  `json:"rows"`
	Revision uint64 `json:"revision"`
}

// readDocument loads one document and its revision. A missing file answers an
// empty document at revision 0 rather than an error: that is the state before
// the host's one-time export runs, and the caller decides whether an empty set
// is acceptable.
func readDocument(name string) ([]row, uint64, error) {
	dir, err := documentsDir()
	if err != nil {
		return nil, 0, err
	}
	return readDocumentAt(dir, name)
}

// readDocumentAt loads one document from an explicit directory. The production
// reader resolves the kernel's documents directory first; the config-build
// golden loader reads a fixture case directory directly.
func readDocumentAt(dir, name string) ([]row, uint64, error) {
	data, err := os.ReadFile(filepath.Join(dir, name+".json"))
	if errors.Is(err, os.ErrNotExist) {
		return nil, 0, nil
	}
	if err != nil {
		return nil, 0, err
	}
	var doc document
	if err := json.Unmarshal(data, &doc); err != nil {
		return nil, 0, fmt.Errorf("read %s.json: %w", name, err)
	}
	if doc.Version > 2 {
		return nil, 0, fmt.Errorf("%s.json has version %d, newer than this build", name, doc.Version)
	}
	return doc.Rows, doc.Revision, nil
}

// documentExistsAt distinguishes a missing document from an existing one that
// happens to carry an empty (or null) rows array. The global rule reader uses
// it to serve the bundled defaults only before the document exists.
func documentExistsAt(dir, name string) (bool, error) {
	_, err := os.Stat(filepath.Join(dir, name+".json"))
	if err == nil {
		return true, nil
	}
	if errors.Is(err, os.ErrNotExist) {
		return false, nil
	}
	return false, err
}

// writeDocument replaces one document atomically: temp file, flush, rename, parent-dir fsync.
// A crash mid-write leaves the previous file intact, which is the only way a half-written set
// cannot be read back as truth. The durability order is `sync(file) -> rename -> sync(dir)`
// (GO-09): the bytes are on disk before the name is published, and the directory entry is
// synced so the rename itself survives a power cut. [revision] is the caller-assigned value
// for the new file; Go's route handlers always pass current+1, and a backup restore (the one
// privileged outside writer) bumps it the same way. The schema Version is 2 from the first
// write that carries a revision. Leftover `name.json.*.tmp` files from a crash between
// CreateTemp and Rename are cleaned up at Setup (cleanupDocumentTemps).
func writeDocument(name string, rows []row, revision uint64) error {
	dir, err := documentsDir()
	if err != nil {
		return err
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	if rows == nil {
		rows = []row{}
	}
	// Compact, not indented: a rule row carries 46 keys, so `MarshalIndent` was ~37% more
	// bytes (280 KB pretty vs 204 KB for 200 rules) for whitespace that only helps a human
	// reading the file by hand. These documents are machine-managed; `readDocument` parses
	// either form.
	payload, err := json.Marshal(document{Version: 2, Name: name, Rows: rows, Revision: revision})
	if err != nil {
		return err
	}
	path := filepath.Join(dir, name+".json")
	temp, err := os.CreateTemp(dir, name+".json.*.tmp")
	if err != nil {
		return err
	}
	tempName := temp.Name()
	if _, err := temp.Write(payload); err != nil {
		temp.Close()
		os.Remove(tempName)
		return err
	}
	// GO-09: fsync the bytes before publishing the name, then fsync the parent
	// directory after the rename — `fsync(file)+rename` alone can still lose
	// the rename across a power cut on ext4. The directory sync is best
	// effort: some platforms reject it, and the payload is already durable.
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

// --- column helpers ----------------------------------------------------------
//
// json.Unmarshal gives every number a float64, so a row round-tripped through this file would
// turn an int64 id into something that prints as 7 but compares differently. These read the
// typed value the entity conversions expect.
//
// The string arm covers a hand-edited document that stores a number as text; without it an id
// compared against a quoted cell never matches, and the row silently disappears from a picker.

func rowString(r row, key string) string {
	if value, ok := r[key].(string); ok {
		return value
	}
	return ""
}

func rowInt(r row, key string) int {
	value := rowInt64(r, key)
	// The int the callers want is a rule type or an order; clamp instead of
	// letting a wide column truncate on a 32-bit build.
	if value > math.MaxInt32 {
		return math.MaxInt32
	}
	if value < math.MinInt32 {
		return math.MinInt32
	}
	return int(value)
}

func rowInt64(r row, key string) int64 {
	switch value := r[key].(type) {
	case float64:
		return int64(value)
	case int64:
		return value
	case int:
		return int64(value)
	// SQLite's get_table answers text cells whatever the declared column type.
	case string:
		if parsed, err := strconv.ParseInt(value, 10, 64); err == nil {
			return parsed
		}
	}
	return 0
}

func rowBool(r row, key string) bool {
	switch value := r[key].(type) {
	case bool:
		return value
	// The Kotlin writer stores 0/1; the export copies Room's values verbatim.
	case float64:
		return value != 0
	case int:
		return value != 0
	}
	return false
}

func rowIntOr(r row, key string, fallback int64) int64 {
	if _, ok := r[key]; !ok {
		return fallback
	}
	return rowInt64(r, key)
}

// --- JSON value helpers ------------------------------------------------------
//
// Action payloads arrive as decoded JSON, where every number is a float64 and an absent key
// is nil. These read the typed value the handlers expect without repeating the switches.

func jsonList(raw string) []any {
	if raw == "" {
		return []any{}
	}
	var out []any
	if json.Unmarshal([]byte(raw), &out) != nil {
		return []any{}
	}
	return out
}

// intOf reads a JSON number as int64.
//
// int64 rather than int on purpose: every caller puts the result into the
// map[string]any a handler answers, and Dart reads a JSON number as num, so a
// wider type costs nothing. Narrowing to int would mean a bound check whose
// upper half is unreachable on 64-bit builds (where int and int64 are the same
// width) and whose lower half only exists on the 32-bit ABIs — a conversion
// carrying a hazard for no gain.
func intOf(value any) int64 {
	switch typed := value.(type) {
	case float64:
		return floatToInt64(typed)
	case int:
		return int64(typed)
	// The kernel's own writes store int64: a document it re-encoded holds no
	// float64, so a reader of its own output needs this branch.
	case int64:
		return typed
	}
	return 0
}

// floatToInt64 converts a JSON number, clamping instead of wrapping.
//
// Go leaves an out-of-range float-to-int conversion undefined, and JSON has no
// integer type: a hand-edited document could hold 1e30. NaN and the infinities
// read as zero, past-range values saturate.
func floatToInt64(value float64) int64 {
	if value != value || math.IsInf(value, 0) {
		return 0
	}
	if value >= math.MaxInt64 {
		return math.MaxInt64
	}
	if value <= math.MinInt64 {
		return math.MinInt64
	}
	return int64(value)
}

func int64Of(value any) int64 {
	switch typed := value.(type) {
	case float64:
		return int64(typed)
	case int64:
		return typed
	case int:
		return int64(typed)
	}
	return -1
}

func boolOf(value any) bool {
	switch typed := value.(type) {
	case bool:
		return typed
	case float64:
		return typed != 0
	case int:
		return typed != 0
	}
	return false
}
