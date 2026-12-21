// The durable-write discipline of the kernel's document store (GO-09 / D-01).
//
// `writeDocument` must sync the temp file's bytes BEFORE the rename and sync
// the parent directory AFTER it: ext4 can lose an unsynced rename across a
// power cut even when the file contents were synced. The three steps are
// package seams, so a test records the exact call order without depending on
// the host filesystem's directory-fsync support.
package mobile

import (
	"os"
	"path/filepath"
	"reflect"
	"testing"
)

const routeStoreTestDoc = "test_document"

func TestWriteDocumentFsyncOrder(t *testing.T) {
	withRouteStore(t)
	dir := filepath.Join(sBasePath, "documents")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatalf("mkdir: %v", err)
	}

	originalFile, originalRename, originalDir := syncDocumentFile, renameDocument, syncDocumentDir
	t.Cleanup(func() {
		syncDocumentFile, renameDocument, syncDocumentDir = originalFile, originalRename, originalDir
	})

	var order []string
	syncDocumentFile = func(file *os.File) error {
		order = append(order, "sync-file")
		return file.Sync()
	}
	renameDocument = func(from, to string) error {
		order = append(order, "rename")
		return os.Rename(from, to)
	}
	syncDocumentDir = func(directory string) error {
		order = append(order, "sync-dir")
		return nil
	}

	if err := writeDocument(routeStoreTestDoc, []row{}, 1); err != nil {
		t.Fatalf("write: %v", err)
	}

	if !reflect.DeepEqual(order, []string{"sync-file", "rename", "sync-dir"}) {
		t.Fatalf("durability order = %v, want sync-file, rename, sync-dir", order)
	}

	rows, revision, err := readDocumentAt(dir, routeStoreTestDoc)
	if err != nil {
		t.Fatalf("read back: %v", err)
	}
	if revision != 1 || len(rows) != 0 {
		t.Fatalf("round trip = %d rows at revision %d", len(rows), revision)
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatalf("readdir: %v", err)
	}
	for _, entry := range entries {
		if filepath.Ext(entry.Name()) == ".tmp" {
			t.Fatalf("a completed write must not leave temp files: %s", entry.Name())
		}
	}
}

func TestCleanupDocumentTempsRemovesOnlyTheKernelPattern(t *testing.T) {
	withRouteStore(t)
	dir := filepath.Join(sBasePath, "documents")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatalf("mkdir: %v", err)
	}
	// The kernel's own stale temp: route_object is the only document it writes
	// (writeDocument has no production caller).
	stale := filepath.Join(dir, routeObjectDocumentName+".json.12345-0.tmp")
	if err := os.WriteFile(stale, []byte("half-written"), 0o644); err != nil {
		t.Fatalf("seed stale temp: %v", err)
	}
	keep := filepath.Join(dir, routeObjectDocumentName+".json")
	if err := os.WriteFile(keep, []byte(`{"version":2,"profiles":[],"revision":3}`), 0o644); err != nil {
		t.Fatalf("seed document: %v", err)
	}
	foreign := filepath.Join(dir, "unrelated.tmp")
	if err := os.WriteFile(foreign, []byte("not ours"), 0o644); err != nil {
		t.Fatalf("seed foreign temp: %v", err)
	}
	// The other writers' in-flight scratch files in the same directory. They
	// used to be deleted too: the old filter accepted anything ending in `.tmp`
	// and containing `.json.`, which matches all of these, and Setup runs
	// concurrently with the host's own cold-start writes.
	others := []string{
		"settings.json.1763630000000000000-0.tmp",   // Kotlin DocumentAtomicWrite
		"markers.json.1763630000000000000-0.tmp",    // Kotlin DocumentAtomicWrite
		"host_facts.json.1763630000000000000-0.tmp", // Kotlin HostFactsStore
		"profiles.json.1763630000000000000.tmp",     // Dart ConfigurationStore
		"profile_selection.json.1763630000000000000.tmp",
	}
	for _, name := range others {
		if err := os.WriteFile(filepath.Join(dir, name), []byte("in flight"), 0o644); err != nil {
			t.Fatalf("seed %s: %v", name, err)
		}
	}

	cleanupDocumentTemps(dir)

	if _, err := os.Stat(stale); !os.IsNotExist(err) {
		t.Fatalf("the stale kernel temp must be removed: %v", err)
	}
	if _, err := os.Stat(keep); err != nil {
		t.Fatalf("the document must survive the cleanup: %v", err)
	}
	if _, err := os.Stat(foreign); err != nil {
		t.Fatalf("another writer's scratch file is not ours to delete: %v", err)
	}
	for _, name := range others {
		if _, err := os.Stat(filepath.Join(dir, name)); err != nil {
			t.Fatalf("another writer's in-flight temp %s must survive: %v", name, err)
		}
	}
}
