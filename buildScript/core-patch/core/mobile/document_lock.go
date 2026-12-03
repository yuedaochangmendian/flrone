// The cross-process document lock (`$path.lock`): the Go half of the write
// protocol Dart's `ConfigurationStoreFs.withExclusiveLock` and Kotlin's
// `bridge/SelectionDocumentLock` already implement (docs/atomic-write-protocol.md).
//
// The kernel is the everyday writer of `global_route_rules.json`, and the D-10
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
//   - release is a plain remove.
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
			file.Close()
			return func() { _ = os.Remove(lockPath) }, true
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
	info, err := os.Stat(lockPath)
	if err != nil {
		// The holder removed it between our create attempt and the stat; the
		// caller's next attempt retries from a fresh create.
		return
	}
	if documentLockNow().Sub(info.ModTime()) <= documentLockStaleAge {
		return
	}
	taken := lockPath + ".stale-" + strconv.FormatInt(documentLockNow().UnixNano(), 10) +
		"-" + strconv.FormatInt(documentLockReapSeq.Add(1), 10)
	if !documentLockTake(lockPath, taken) {
		// Rename is atomic: either it moved the file just stat'ed (success) or
		// the path was already empty and there is nothing to reclaim.
		return
	}
	info, err = os.Stat(taken)
	if err != nil {
		// The taken file is already gone: nothing left to restore or remove.
		return
	}
	if documentLockNow().Sub(info.ModTime()) <= documentLockStaleAge {
		// A holder re-created the lock in the window: put the name back, and
		// never over a third writer's lock. A lock file is empty, so existence
		// plus mtime is the whole of its state, and the fresh mtime is the
		// safe direction for the next reaper.
		if file, err := os.OpenFile(lockPath, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o644); err == nil {
			file.Close()
		}
	}
	// Best effort: a leftover `.stale-` file is inert (nothing looks at it).
	_ = os.Remove(taken)
}
