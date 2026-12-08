// The cross-process document lock (document_lock.go, D-10 §5.2): the Go half
// of the `$path.lock` protocol Dart's `ConfigurationStoreFs.withExclusiveLock`
// and Kotlin's `bridge/SelectionDocumentLock` implement.
//
// These tests pin the parts that fail silently: a lost update between two
// writers the lock should exclude, a held lock the waiter must actually wait
// for, a stale lock that must be reclaimed, a live lock that must survive a
// reaper (the ATOM-2 take race), both degrade paths, and the route handlers
// actually running their read-modify-write under the lock.
package mobile

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strconv"
	"sync"
	"testing"
	"time"
)

// lockTarget returns a fresh target path in a temporary directory, shaped
// exactly like the production lock (documents/route_object.json.lock).
func lockTarget(t *testing.T) string {
	t.Helper()
	return filepath.Join(t.TempDir(), routeObjectDocumentName+".json")
}

func lockPathOf(target string) string { return target + ".lock" }

// bumpUnderLock is the canonical RMW the lock exists to protect: read the
// counter document, write counter+1. Without the lock, concurrent callers
// lose updates; with it, the final count must equal the number of callers.
func bumpUnderLock(target string) error {
	release, locked := acquireDocumentLock(lockPathOf(target))
	if !locked {
		return errors.New("test action requires the lock")
	}
	defer release()
	raw, err := os.ReadFile(target)
	current := 0
	if err == nil {
		current, _ = strconv.Atoi(string(raw))
	} else if !errors.Is(err, os.ErrNotExist) {
		return err
	}
	return os.WriteFile(target, []byte(strconv.Itoa(current+1)), 0o644)
}

func restoreLockSeams(t *testing.T) {
	t.Helper()
	previousNow, previousSleep, previousTake := documentLockNow, documentLockSleep, documentLockTake
	t.Cleanup(func() {
		documentLockNow, documentLockSleep, documentLockTake = previousNow, previousSleep, previousTake
	})
}

func TestDocumentLockSerialisesWriters(t *testing.T) {
	target := lockTarget(t)
	const writers = 16
	var start sync.WaitGroup
	start.Add(writers)
	var done sync.WaitGroup
	errs := make([]error, writers)
	for i := 0; i < writers; i++ {
		done.Add(1)
		go func(index int) {
			defer done.Done()
			start.Done()
			start.Wait() // every writer enters the lock attempt together
			errs[index] = bumpUnderLock(target)
		}(i)
	}
	done.Wait()
	for index, err := range errs {
		if err != nil {
			t.Fatalf("writer %d: %v", index, err)
		}
	}
	raw, err := os.ReadFile(target)
	if err != nil {
		t.Fatalf("read counter: %v", err)
	}
	if got, _ := strconv.Atoi(string(raw)); got != writers {
		t.Fatalf("lost updates: counter = %d, want %d", got, writers)
	}
	// Release removes the lock: the document is left unlocked for the next
	// writer.
	if _, err := os.Stat(lockPathOf(target)); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("lock must be released after the action, stat = %v", err)
	}
}

func TestDocumentLockWaitsForAHolder(t *testing.T) {
	target := lockTarget(t)
	release, locked := acquireDocumentLock(lockPathOf(target))
	if !locked {
		t.Fatal("a free lock must be acquirable")
	}
	acquired := make(chan bool, 1)
	go func() {
		r, ok := acquireDocumentLock(lockPathOf(target))
		acquired <- ok
		if ok {
			r()
		}
	}()
	select {
	case ok := <-acquired:
		t.Fatalf("a second writer acquired a held lock: %v", ok)
	case <-time.After(50 * time.Millisecond):
		// Still waiting, as it must: the holder owns the name.
	}
	release()
	select {
	case ok := <-acquired:
		if !ok {
			t.Fatal("the waiter must acquire the lock once it is released")
		}
	case <-time.After(time.Second):
		t.Fatal("the waiter never acquired the released lock")
	}
}

func TestDocumentLockReclaimsAStaleLock(t *testing.T) {
	target := lockTarget(t)
	stale := lockPathOf(target)
	if err := os.WriteFile(stale, nil, 0o644); err != nil {
		t.Fatal(err)
	}
	dead := documentLockNow().Add(-2 * documentLockStaleAge)
	if err := os.Chtimes(stale, dead, dead); err != nil {
		t.Fatal(err)
	}
	if err := bumpUnderLock(target); err != nil {
		t.Fatalf("a stale lock must be reclaimed, not waited on: %v", err)
	}
}

// TestDocumentLockReaperDropsAStaleLock pins the re-verify half of the take:
// after the rename the taken file is the file that was examined, so the reaper
// must drop it. On Windows os.SameFile re-opens the recorded path to load the
// file identity, and the take has already removed that path, so a FileInfo
// captured by os.Stat before the rename answers false and the reaper "restores"
// the lock it just took — a fresh, dead lock every later writer must wait the
// full retry limit for and then run unlocked, forever.
func TestDocumentLockReaperDropsAStaleLock(t *testing.T) {
	lockPath := lockPathOf(lockTarget(t))
	if err := os.WriteFile(lockPath, nil, 0o644); err != nil {
		t.Fatal(err)
	}
	dead := documentLockNow().Add(-2 * documentLockStaleAge)
	if err := os.Chtimes(lockPath, dead, dead); err != nil {
		t.Fatal(err)
	}
	reapDocumentLockIfStale(lockPath)
	if _, err := os.Stat(lockPath); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("the reaper must drop a stale lock instead of restoring it: stat = %v", err)
	}
	matches, _ := filepath.Glob(lockPath + ".stale-*")
	if len(matches) != 0 {
		t.Fatalf("the reaper must remove its taken copy, found %v", matches)
	}
}

// The holder that overran the stale age has lost the lock to a reaper: its own
// release must not delete the lock the next writer created, or two writers run the
// read-modify-write together (the lost route-rule update this lock exists to stop).
func TestDocumentLockReleaseKeepsAnotherWritersLock(t *testing.T) {
	target := lockTarget(t)
	releaseA, locked := acquireDocumentLock(lockPathOf(target))
	if !locked {
		t.Fatal("the first holder must acquire a free lock")
	}
	// The reaper reclaims A's lock as stale, then B creates its own under the name.
	if err := os.Remove(lockPathOf(target)); err != nil {
		t.Fatalf("simulate the reaper: %v", err)
	}
	releaseB, locked := acquireDocumentLock(lockPathOf(target))
	if !locked {
		t.Fatal("the second holder must acquire the reclaimed lock")
	}
	releaseA()
	if _, err := os.Stat(lockPathOf(target)); err != nil {
		t.Fatalf("release of a reclaimed lock must leave the new owner's lock: %v", err)
	}
	releaseB()
	if _, err := os.Stat(lockPathOf(target)); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("release of the live owner must remove the lock, stat = %v", err)
	}
}

func TestDocumentLockReaperSparesALiveOwner(t *testing.T) {
	// The ATOM-2 take race: between the reaper's stale decision and its take,
	// a live owner re-creates the lock. The reaper must not remove that
	// owner's lock; it drops its own taken copy instead.
	restoreLockSeams(t)
	stale := lockPathOf(lockTarget(t))
	if err := os.WriteFile(stale, nil, 0o644); err != nil {
		t.Fatal(err)
	}
	dead := documentLockNow().Add(-2 * documentLockStaleAge)
	if err := os.Chtimes(stale, dead, dead); err != nil {
		t.Fatal(err)
	}
	liveOwnerRecreated := false
	documentLockTake = func(from, to string) bool {
		if os.Rename(from, to) != nil {
			return false
		}
		// The live owner wins the exclusive create in exactly this window.
		if file, err := os.OpenFile(from, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o644); err == nil {
			file.Close()
			liveOwnerRecreated = true
		}
		return true
	}
	reapDocumentLockIfStale(stale)
	if !liveOwnerRecreated {
		t.Fatal("test setup failed to model the live owner")
	}
	info, err := os.Stat(stale)
	if err != nil {
		t.Fatalf("the live owner's lock must survive the reaper: %v", err)
	}
	if documentLockNow().Sub(info.ModTime()) > documentLockStaleAge {
		t.Fatalf("the surviving lock must be the owner's fresh one: mtime %v", info.ModTime())
	}
	matches, _ := filepath.Glob(stale + ".stale-*")
	if len(matches) != 0 {
		t.Fatalf("the reaper must remove its taken copy, found %v", matches)
	}
}

func TestDocumentLockReaperPutsTheNameBackWhenNobodyElseTookIt(t *testing.T) {
	// The other half of the re-verify: the taken file is fresh (a holder
	// re-created the lock between the take and the stat — modelled here by
	// touching it after the rename), so the reaper must put the lock name back
	// through an exclusive create instead of leaving the document unlocked.
	restoreLockSeams(t)
	stale := lockPathOf(lockTarget(t))
	if err := os.WriteFile(stale, nil, 0o644); err != nil {
		t.Fatal(err)
	}
	dead := documentLockNow().Add(-2 * documentLockStaleAge)
	if err := os.Chtimes(stale, dead, dead); err != nil {
		t.Fatal(err)
	}
	previousTake := documentLockTake
	documentLockTake = func(from, to string) bool {
		if !previousTake(from, to) {
			return false
		}
		// The holder re-created its lock in the take window: the taken file's
		// mtime is fresh again.
		fresh := documentLockNow()
		return os.Chtimes(to, fresh, fresh) == nil
	}
	reapDocumentLockIfStale(stale)
	if _, err := os.Stat(stale); err != nil {
		t.Fatalf("the reaper must put the lock name back for the live holder: %v", err)
	}
	matches, _ := filepath.Glob(stale + ".stale-*")
	if len(matches) != 0 {
		t.Fatalf("the reaper must remove its taken copy, found %v", matches)
	}
}

func TestDocumentLockDegradesWhenTheLockCannotExist(t *testing.T) {
	restoreLockSeams(t)
	dir := t.TempDir()
	// A directory where the lock file must be created: every exclusive create
	// fails with something that is not EEXIST, so the acquire must degrade
	// instead of spinning to the deadline.
	if err := os.Mkdir(lockPathOf(filepath.Join(dir, "doc.json")), 0o755); err != nil {
		t.Fatal(err)
	}
	ran := false
	err := func() error {
		release, locked := acquireDocumentLock(lockPathOf(filepath.Join(dir, "doc.json")))
		defer release()
		if !locked {
			ran = true
			return nil
		}
		return errors.New("the lock must not be acquirable over a directory")
	}()
	if err != nil {
		t.Fatalf("a degrade must not fail the caller: %v", err)
	}
	if !ran {
		t.Fatal("the acquire must degrade when the lock cannot be created")
	}
}

func TestDocumentLockDegradesAfterTheDeadline(t *testing.T) {
	restoreLockSeams(t)
	target := lockTarget(t)
	release, locked := acquireDocumentLock(lockPathOf(target))
	if !locked {
		t.Fatal("a free lock must be acquirable")
	}
	defer release()
	// A live (fresh) lock the waiter can never reclaim: past the deadline the
	// waiter must give up and degrade rather than hang on a foreign holder.
	// Start close to the deadline so the bounded retry loop reaches it in a
	// few real 10 ms steps instead of spinning for the full five seconds.
	clock := documentLockNow().Add(documentLockRetryLimit - 50*time.Millisecond)
	documentLockNow = func() time.Time {
		// Advance the fake clock by a retry step on every read, so the
		// bounded retry loop reaches its deadline without real waiting.
		clock = clock.Add(documentLockRetryStep)
		return clock
	}
	ran := false
	func() error {
		r, ok := acquireDocumentLock(lockPathOf(target))
		defer r()
		if !ok {
			ran = true
		}
		return nil
	}()
	if !ran {
		t.Fatal("the acquire must degrade after the deadline with a live foreign holder")
	}
	// The holder's lock survives the degraded waiter untouched.
	if _, err := os.Stat(lockPathOf(target)); err != nil {
		t.Fatalf("the holder's lock must survive the degraded waiter: %v", err)
	}
}

// TestDocumentLockRetriesASharingError pins the Windows window this protocol
// hit in practice: creating a name another writer is mid-delete answers
// ERROR_ACCESS_DENIED rather than ERROR_FILE_EXISTS, and the stat can already
// miss the name. That is contention, so the acquire must keep retrying and take
// the lock once the delete lands instead of degrading to an unlocked write.
func TestDocumentLockRetriesASharingError(t *testing.T) {
	restoreLockSeams(t)
	target := lockTarget(t)
	path := lockPathOf(target)
	release, locked := acquireDocumentLock(path)
	if !locked {
		t.Fatal("a free lock must be acquirable")
	}
	steps := 0
	documentLockSleep = func(time.Duration) {
		steps++
		if steps == 3 {
			release()
		}
	}
	gotRelease, gotLocked := acquireDocumentLock(path)
	if !gotLocked {
		t.Fatal("the waiter must take the lock once the holder releases")
	}
	gotRelease()
	if steps < 3 {
		t.Fatalf("the waiter degraded after %d steps instead of retrying", steps)
	}
}

// --- route handler integration -------------------------------------------------

// The route handler runs its whole read-modify-write under the route document
// lock: while a foreign writer holds it, the kernel restore must not publish,
// and once the foreign writer is done the restore lands on top of what that
// writer wrote — with the revision still moving strictly forward.
func TestRouteHandlersHoldTheRouteDocumentLock(t *testing.T) {
	withRouteStore(t)
	if err := os.MkdirAll(filepath.Join(sBasePath, documentsDirName), 0o755); err != nil {
		t.Fatal(err)
	}
	docPath := filepath.Join(sBasePath, documentsDirName, routeObjectDocumentName+".json")

	// A foreign writer (the Dart whole-set replace adopting the protocol)
	// holds the lock while it inspects and rewrites the document.
	release, locked := acquireDocumentLock(docPath + ".lock")
	if !locked {
		t.Fatal("the route document lock must be acquirable in a fresh store")
	}
	var saved sync.WaitGroup
	saveErr := make(chan error, 1)
	saved.Add(1)
	go func() {
		defer saved.Done()
		// The restore runs on a kernel action goroutine while the foreign writer
		// is between its own read and its write.
		_, err := callJSON(t, handleRestoreRouteObject,
			`{"route":{"rules":[],"final":"proxy"}}`)
		saveErr <- err
	}()
	time.Sleep(50 * time.Millisecond)
	if _, err := os.Stat(docPath); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("the restore must not publish while a foreign writer holds the lock, stat = %v", err)
	}
	// The foreign writer publishes its whole-set replace (revision 7) and
	// releases; the waiting restore then proceeds on top of those bytes.
	if err := os.WriteFile(docPath,
		[]byte(`{"version":2,"name":"route_object","profiles":[{"id":0,"name":"Default","route":{"rules":[],"final":"proxy"}}],"revision":7}`), 0o644); err != nil {
		t.Fatal(err)
	}
	release()
	saved.Wait()
	if err := <-saveErr; err != nil {
		t.Fatalf("restore after the foreign writer released: %v", err)
	}
	revision := routeDocumentRevision(t, docPath)
	if revision != 8 {
		t.Fatalf("the restore queued behind the foreign writer must bump the revision monotonically, got %d", revision)
	}
}

func routeDocumentRevision(t *testing.T, path string) uint64 {
	t.Helper()
	doc, _ := decodeRouteDocument(t, path)
	return doc.Revision
}

func decodeRouteDocument(t *testing.T, path string) (document, bool) {
	t.Helper()
	raw, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return document{}, false
	}
	if err != nil {
		t.Fatalf("read %s: %v", path, err)
	}
	var doc document
	if err := json.Unmarshal(raw, &doc); err != nil {
		t.Fatalf("decode %s: %v", path, err)
	}
	return doc, true
}
