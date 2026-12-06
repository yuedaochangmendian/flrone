package io.flrone.testing

import io.flrone.bridge.DartProfileStore
import io.flrone.bridge.DartProfileWriter
import io.flrone.bridge.DocumentAtomicWrite
import io.flrone.bridge.HostFactsStore
import io.flrone.bridge.SelectionDocumentLock
import io.nekohasekai.sagernet.bg.ProfileValidator
import io.nekohasekai.sagernet.database.RouteJsonStore
import io.nekohasekai.sagernet.database.SettingsJsonStore
import io.nekohasekai.sagernet.utils.CrashStore
import org.junit.rules.ExternalResource
import java.io.File

/**
 * T16: the one rule for the process-wide seams a JVM test mutates.
 *
 * Kotlin unit tests run in a shared JVM whose singletons ([DartProfileStore],
 * [SettingsJsonStore], [RouteJsonStore], [HostFactsStore], [CrashStore],
 * [SelectionDocumentLock], [DartProfileWriter], [DocumentAtomicWrite],
 * [ProfileValidator]) keep test-injected values between classes. Hand-written
 * `@Before` capture / `@After` restore is easy to get wrong (a hardcoded reset
 * leaked `pid == 0` into later classes, see the CrashStore review) and easy to
 * forget for a new seam. This rule snapshots every seam before the test body and
 * restores exactly those values afterwards, so a class only states what it
 * changes.
 *
 * Usage: `@get:Rule val seams = TestSeams()`. Do not also save/restore the same
 * values by hand in that class; the rule is the single owner of the restore.
 */
class TestSeams : ExternalResource() {

    private var dartProfilesDirectory: File? = null
    private var dartProfilesLogger: (String, Throwable?) -> Unit = { _, _ -> }

    private var settingsDirectory: File? = null
    private var settingsLogger: (String, Throwable?) -> Unit = { _, _ -> }

    private var routeDirectory: File? = null
    private var routeLogger: (String, Throwable?) -> Unit = { _, _ -> }

    private var hostFactsDirectory: File? = null
    private var hostFactsLogger: (String, Throwable?) -> Unit = { _, _ -> }

    private var lockSleep: (Long) -> Unit = {}
    private var lockTakeForReap: (File, File) -> Boolean = { _, _ -> false }

    private var crashDirectory: File? = null
    private var crashClock: () -> Long = { 0L }
    private var crashPid: () -> Int = { 0 }

    private var writerTransport: (suspend (String, Any?) -> Any?)? = null
    private var writerElectionTimeoutMs: Long = 0L

    private var atomicMove: DocumentAtomicWrite.Move = DocumentAtomicWrite.Move { _, _ -> }
    private var atomicSyncFile: DocumentAtomicWrite.Sync = DocumentAtomicWrite.Sync { _ -> }
    private var atomicSyncDirectory: DocumentAtomicWrite.Sync = DocumentAtomicWrite.Sync { _ -> }

    private var validatorCore: ProfileValidator.Core? = null

    override fun before() {
        dartProfilesDirectory = DartProfileStore.directory
        dartProfilesLogger = DartProfileStore.logger

        settingsDirectory = SettingsJsonStore.directory
        settingsLogger = SettingsJsonStore.logger

        routeDirectory = RouteJsonStore.directory
        routeLogger = RouteJsonStore.logger

        hostFactsDirectory = HostFactsStore.directory
        hostFactsLogger = HostFactsStore.logger

        lockSleep = SelectionDocumentLock.sleep
        lockTakeForReap = SelectionDocumentLock.takeForReap

        crashDirectory = CrashStore.dir
        crashClock = CrashStore.clock
        crashPid = CrashStore.pid

        writerTransport = DartProfileWriter.testTransport
        writerElectionTimeoutMs = DartProfileWriter.ownerElectionTimeoutMs

        atomicMove = DocumentAtomicWrite.move
        atomicSyncFile = DocumentAtomicWrite.syncFile
        atomicSyncDirectory = DocumentAtomicWrite.syncDirectory

        validatorCore = ProfileValidator.core
    }

    override fun after() {
        // A directory setter clears the store's parsed cache, so restoring the
        // path is also restoring the read view; invalidate() is belt and braces
        // for a seam that was never a directory in the first place.
        DartProfileStore.directory = dartProfilesDirectory
        DartProfileStore.logger = dartProfilesLogger
        DartProfileStore.invalidate()

        SettingsJsonStore.directory = settingsDirectory
        SettingsJsonStore.logger = settingsLogger

        RouteJsonStore.directory = routeDirectory
        RouteJsonStore.logger = routeLogger

        HostFactsStore.directory = hostFactsDirectory
        HostFactsStore.logger = hostFactsLogger

        SelectionDocumentLock.sleep = lockSleep
        SelectionDocumentLock.takeForReap = lockTakeForReap

        CrashStore.dir = crashDirectory
        CrashStore.clock = crashClock
        CrashStore.pid = crashPid

        DartProfileWriter.testTransport = writerTransport
        DartProfileWriter.ownerElectionTimeoutMs = writerElectionTimeoutMs

        DocumentAtomicWrite.move = atomicMove
        DocumentAtomicWrite.syncFile = atomicSyncFile
        DocumentAtomicWrite.syncDirectory = atomicSyncDirectory

        // A null snapshot cannot happen (before() always runs first); the guard
        // keeps the interface type non-null on the restore side.
        validatorCore?.let { ProfileValidator.core = it }
    }
}
