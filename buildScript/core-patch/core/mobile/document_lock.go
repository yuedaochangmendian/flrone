// The cross-process document lock (`$path.lock`): the Go half of the write
// protocol Dart's `ConfigurationStoreFs.withExclusiveLock` and Kotlin's
// `bridge/SelectionDocumentLock` already implement (docs/atomic-write-protocol.md).
//
// The kernel is the everyday writer of `route_object.json`, and the D-10
// §5.2 residual is exactly the window a writer without a shared lock cannot
// close: a whole-set replace that re-checks the revision just before its rename
// still races a kernel save landing between that re-check and the rename. The
// fix is the same primitive the other documents with two writers already use —
// an exclusive-create lock file with identical parameters on every side — and
// this file is the kernel's side of it. A Dart-side whole-set writer that takes
// the same `$path.lock` (the route fallback writer adopting the protocol) is
// then fully excluded from every kernel read-modify-write, and vice versa.
//
// Protocol (identical on every language side; differences may only be
// narrower, never wider):
//
//   - the lock file is `<target>.lock` and stays empty: existence plus mtime
//     is its whole state;
//   - acquisition is an atomic exclusive create (Dart `create(exclusive:
//     true)`, Kotlin `File.createNewFile`, Go `O_CREATE|O_EXCL`), retried on
//     "already exists" every 10 ms for up to 5 s;
//   - a lock whose mtime is older than 10 s belongs to a dead holder and is
//     reclaimed — never by a bare delete (ATOM-2): the stale file is TAKEN by
//     renaming it to a name only this call can pick (rename either moves the
//     file just stat'ed or the path was already empty), the taken file is
//     re-checked, and a live lock found there is put back through the same
//     exclusive create — never over a third writer's lock — so the
//     check-then-take race cannot remove a live owner's lock;
//   - when the lock cannot be created at all (the directory is not writable)
//     or the deadline passes with the lock still held, the caller degrades to
//     the unlocked action, like Dart's `withExclusiveLock` does: every writer
//     keeps working, only with the pre-lock race window back;
//   - release removes the name only while it still names the file this call
//     created: a holder that overran the stale age has already lost the lock to
//     a reaper, and the name then belongs to whoever took it over.
package mobile

import (
	"errors"
	"os"
	"strconv"
	"sync/atomic"
	"time"
)

// The three timing parameters, shared verbatim with Dart
// (`ConfigurationStoreFs._lockRetryLimit/_lockRetryStep/_lockStaleAge`) and
// Kotlin (`SelectionDocumentLock`). They must move together or not at all.
const (
	documentLockRetryLimit = 5 * time.Second
	documentLockRetryStep  = 10 * time.Millisecond
	documentLockStaleAge   = 10 * time.Second
)

// The seams the tests use to pin the protocol without waiting on real clocks:
// the clock every age decision reads, the retry sleep, and the take half of
// the stale reclamation (the ATOM-2 window a test injects a live owner into).
var (
	documentLockNow   = time.Now
	documentLockSleep = time.Sleep
	documentLockTake  = func(from, to string) bool {
		return os.Rename(from, to) == nil
	}
)

// documentLockReapSeq separates two takes in the same clock tick, the same
// job Dart's `_reapSeq` does for its `.stale-` names.
var documentLockReapSeq atomic.Int64

// acquireDocumentLock creates `<lockPath>` exclusively and returns the release
// function plus whether the lock was actually taken. A `false` lock is the
// degrade path: the caller runs unlocked and must not call the release.
func acquireDocumentLock(lockPath string) (release func(), locked bool) {
	deadline := documentLockNow().Add(documentLockRetryLimit)
	for {
		file, err := os.OpenFile(lockPath, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o644)
		if err == nil {
			// The name, not the caller, decides ownership: a holder that overran
			// documentLockStaleAge is reclaimed by the next writer, and an
			// unconditional remove here would delete *that* writer's lock and let two
			// writers into the read-modify-write the lock exists to protect. Keep the
			// created file's identity and only remove the name while it still resolves
			// to the same file (identity and mtime), never to a lock a reaper handed on.
			//
			// The check and the remove are not one atomic step; the remaining window is
			// the same one the owner-token variant of this protocol has, and only an OS
			// advisory lock closes it (which needs Dart and Kotlin to move too).
			owned, statErr := file.Stat()
			file.Close()
			return func() {
				if statErr != nil {
					// Without the identity, leaving the name is the safe direction: a
					// leftover lock is reaped by mtime, deleting a live one loses an update.
					return
				}
				current, err := os.Stat(lockPath)
				if err != nil || !os.SameFile(owned, current) || !owned.ModTime().Equal(current.ModTime()) {
					return
				}
				_ = os.Remove(lockPath)
			}, true
		}
		// Contention is signalled by "already exists" (EEXIST on POSIX,
		// ERROR_FILE_EXISTS on Windows) — or, in the racing window where a
		// holder is releasing while we create, by an access/sharing error
		// Windows reports for a name that is mid-delete. The name still being
		// (or just having been) there means another writer is contending, so
		// retry instead of degrading — the same fallback Dart's
		// `withExclusiveLock` uses for an unclassified error with the lock
		// present. A create failure with no lock name left is a real
		// environment failure (read-only directory, missing parent): degrade
		// immediately rather than spin. So does a deadline reached with the
		// lock still held: the writers above all survive unlocked.
		info, statErr := os.Stat(lockPath)
		contended := errors.Is(err, os.ErrExist) || (statErr == nil && !info.IsDir())
		if !contended && errors.Is(err, os.ErrPermission) {
			// Windows reports ERROR_ACCESS_DENIED, not ERROR_FILE_EXISTS, for a
			// name another writer is mid-delete: the create fails with a sharing
			// error and the stat can already miss the name. That is contention,
			// not a read-only directory, so retry until the deadline instead of
			// degrading — the same fallback Dart's withExclusiveLock takes for an
			// unclassified error while the lock is present. A genuinely
			// unwritable directory keeps failing and still degrades at the
			// deadline, so the degrade path is preserved, only later.
			contended = true
		}
		if !contended {
			// No lock name left and the error is not "exists": a real
			// environment failure (read-only directory, a directory squatting
			// on the lock path). Degrade immediately rather than spin.
			return func() {}, false
		}
		if documentLockNow().After(deadline) {
			return func() {}, false
		}
		reapDocumentLockIfStale(lockPath)
		documentLockSleep(documentLockRetryStep)
	}
}

// reapDocumentLockIfStale reclaims a lock whose holder died without releasing
// it (mtime older than documentLockStaleAge). The take-then-recheck sequence
// is the ATOM-2 discipline shared with Dart's `_reapIfStale` and Kotlin's
// `reapIfStale`: see the package comment.
func reapDocumentLockIfStale(lockPath string) {
	examined, err := os.Stat(lockPath)
	if err != nil {
		// The holder removed it between our create attempt and the stat; the
		// caller's next attempt retries from a fresh create.
		return
	}
	// Resolve the file identity while the name still exists. On Windows
	// os.SameFile re-opens each FileInfo's path to read the volume serial and
	// file index, so the FileInfo above answers false once the take below has
	// renamed the name away: the re-verify then "restores" the lock it just
	// took, which creates a fresh, dead lock no later writer can reclaim — the
	// stale lock is refreshed forever instead of reclaimed, and every writer
	// waits out the retry limit and runs unlocked. Reading the identity here
	// makes the SameFile check below decide on the file that was actually
	// taken. On Unix the identity is already eager and this is a no-op.
	loadFileIdentity(examined)
	if documentLockNow().Sub(examined.ModTime()) <= documentLockStaleAge {
		return
	}
	taken := lockPath + ".stale-" + strconv.FormatInt(documentLockNow().UnixNano(), 10) +
		"-" + strconv.FormatInt(documentLockReapSeq.Add(1), 10)
	if !documentLockTake(lockPath, taken) {
		// Rename is atomic: either it moved the file just stat'ed (success) or
		// the path was already empty and there is nothing to reclaim.
		return
	}
	takenInfo, err := os.Stat(taken)
	if err != nil {
		// The taken file is already gone: nothing left to restore or remove.
		return
	}
	// Only the file this call examined may be dropped. A writer that re-created
	// the lock between the stat and the take (or a live holder that lost the race)
	// owns the taken file, so the name goes back through the same exclusive create
	// as acquisition - never over a third writer's lock - before the taken copy is
	// dropped.
	if !os.SameFile(examined, takenInfo) || !examined.ModTime().Equal(takenInfo.ModTime()) {
		restoreDocumentLockName(lockPath)
	} else if documentLockNow().Sub(takenInfo.ModTime()) <= documentLockStaleAge {
		// A holder re-created the lock in the window: put the name back. A lock
		// file is empty, so existence plus mtime is the whole of its state, and the
		// fresh mtime is the safe direction for the next reaper.
		restoreDocumentLockName(lockPath)
	}
	// Best effort: a leftover `.stale-` file is inert (nothing looks at it).
	_ = os.Remove(taken)
}

// loadFileIdentity forces info's platform identity to be read while info's path
// still resolves. os.SameFile on Windows loads it lazily by re-opening the path,
// which a rename has already removed by the time the reaper re-verifies its take.
func loadFileIdentity(info os.FileInfo) {
	if info != nil {
		_ = os.SameFile(info, info)
	}
}

// restoreDocumentLockName puts a taken lock name back for its owner through the
// same exclusive create as acquisition; a third writer that already took the name
// keeps it.
func restoreDocumentLockName(lockPath string) {
	if file, err := os.OpenFile(lockPath, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o644); err == nil {
		file.Close()
	}
}
