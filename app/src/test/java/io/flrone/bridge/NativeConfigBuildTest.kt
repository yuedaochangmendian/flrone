package io.flrone.bridge

import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File

/** The native first-run builder's wire parser; no libcore, no Android prefs. */
class NativeConfigBuildTest {

    private lateinit var dir: File
    private lateinit var originalSleep: (Long) -> Unit

    @Before
    fun setUp() {
        dir = File.createTempFile("native-config", "").let { probe ->
            probe.delete()
            probe.mkdirs()
            probe
        }
        originalSleep = SelectionDocumentLock.sleep
    }

    @After
    fun tearDown() {
        SelectionDocumentLock.sleep = originalSleep
        dir.deleteRecursively()
    }

    private fun selectionFile() = File(dir, "profile_selection.json")

    @Test
    fun `a successful configBuild reply yields the config and profile ids`() {
        val parsed = NativeConfigBuild.parseConfigBuild(
            """{"id":"native-boot","method":"configBuild","code":0,"data":{"coreConfig":"{\"inbounds\":[]}","involvedProfileIds":[7,9],"deferRuleSets":false}}""",
        )!!
        assertEquals("""{"inbounds":[]}""", parsed.coreConfig)
        assertEquals(listOf(7L, 9L), parsed.involvedProfileIds)
    }

    // --- C-09: the reply's deferRuleSets is what the builder actually used ---------

    @Test
    fun `the reply's deferRuleSets is parsed for both values`() {
        assertEquals(
            false,
            NativeConfigBuild.parseConfigBuild(
                """{"code":0,"data":{"coreConfig":"{}","deferRuleSets":false}}""",
            )!!.deferRuleSets,
        )
        assertEquals(
            true,
            NativeConfigBuild.parseConfigBuild(
                """{"code":0,"data":{"coreConfig":"{}","deferRuleSets":true}}""",
            )!!.deferRuleSets,
        )
    }

    @Test
    fun `an absent or malformed deferRuleSets stays unknown so the request value wins`() {
        // The reply is authoritative only when it carries a real boolean: a
        // partial reply must not turn the request's "defer" into a default false
        // (the headless caller falls back to the value it sent).
        assertNull(
            NativeConfigBuild.parseConfigBuild(
                """{"code":0,"data":{"coreConfig":"{}"}}""",
            )!!.deferRuleSets,
        )
        assertNull(
            NativeConfigBuild.parseConfigBuild(
                """{"code":0,"data":{"coreConfig":"{}","deferRuleSets":"true"}}""",
            )!!.deferRuleSets,
        )
    }

    @Test
    fun `an error code is rejected`() {
        assertNull(
            NativeConfigBuild.parseConfigBuild(
                """{"id":"native-boot","code":-1,"data":"no profile"}""",
            ),
        )
    }

    @Test
    fun `a missing or empty coreConfig is rejected`() {
        assertNull(NativeConfigBuild.parseConfigBuild("""{"code":0,"data":{}}"""))
        assertNull(
            NativeConfigBuild.parseConfigBuild(
                """{"code":0,"data":{"coreConfig":""}}""",
            ),
        )
        assertNull(NativeConfigBuild.parseConfigBuild("""{"code":0,"data":"not-json"}"""))
    }

    @Test
    fun `profile ids tolerate the codec's number shapes and are optional`() {
        val parsed = NativeConfigBuild.parseConfigBuild(
            """{"code":0,"data":{"coreConfig":"{}","involvedProfileIds":[1,"2",3.5,"bad"]}}""",
        )!!
        assertEquals(listOf(1L, 2L, 3L), parsed.involvedProfileIds)
        assertTrue(
            NativeConfigBuild.parseConfigBuild(
                """{"code":0,"data":{"coreConfig":"{}"}}""",
            )!!.involvedProfileIds.isEmpty(),
        )
    }

    // --- D-04: the headless write joins the Dart lock/observe protocol ----------

    @Test
    fun `a UI owner attached inside the lock refuses the headless write`() {
        // The outer build() check passed, but the attach lands before the write:
        // the lock-internal re-check is the TOCTOU guard.
        val result = NativeConfigBuild.writeSelection(dir.path, 1, 2) { true }
        assertFalse(result)
        assertFalse("no document may be written over the UI owner", selectionFile().exists())
    }

    @Test
    fun `the headless write persists when no owner is attached`() {
        assertTrue(NativeConfigBuild.writeSelection(dir.path, 1, 2) { false })
        val value = JSONObject(selectionFile().readText())
        assertEquals(1, value.getLong("selectedProfileId"))
        assertEquals(2, value.getLong("currentGroupId"))
        assertEquals(1, value.getInt("version"))
        assertTrue(value.getLong("updatedAt") > 0)
    }

    @Test
    fun `a newer UI selection is not overwritten`() {
        // Inside the 60 s drift tolerance: a UI selection that landed while (or
        // after) this prepare ran, i.e. genuinely newer than the build.
        val newer = System.currentTimeMillis() + 5_000
        selectionFile().writeText(
            """{"version":1,"selectedProfileId":9,"currentGroupId":5,"updatedAt":$newer}""",
        )
        // The headless prepare resolved an OLDER selection; the document holds a
        // newer UI intent and must win.
        assertTrue(NativeConfigBuild.writeSelection(dir.path, 1, 2) { false })
        val value = JSONObject(selectionFile().readText())
        assertEquals(9, value.getLong("selectedProfileId"))
        assertEquals(5, value.getLong("currentGroupId"))
        assertEquals(newer, value.getLong("updatedAt"))
    }

    @Test
    fun `a stamp beyond the drift tolerance is a clock jump and is projected over`() {
        // 90 s ahead of this build cannot be a selection that landed during it:
        // trusting the stamp would skip every projection until the wall clock
        // caught up (ATOM-1). It is stale input for this build and is rewritten.
        val jumped = System.currentTimeMillis() + 90_000
        selectionFile().writeText(
            """{"version":1,"selectedProfileId":9,"currentGroupId":5,"updatedAt":$jumped}""",
        )
        assertTrue(NativeConfigBuild.writeSelection(dir.path, 1, 2) { false })
        val value = JSONObject(selectionFile().readText())
        assertEquals(1, value.getLong("selectedProfileId"))
        assertEquals(2, value.getLong("currentGroupId"))
        assertTrue("the jumped stamp must be replaced", value.getLong("updatedAt") < jumped)
    }

    @Test
    fun `a different selection stamped before this prepare is projected over`() {
        // The document is older than this build and names another selection
        // (a deletion fallback resolved a different profile): the prepare answer
        // is the current intent and must land. The old ">= now - 60 s" test
        // skipped this write and left the document stale for up to a minute.
        val older = System.currentTimeMillis() - 5_000
        selectionFile().writeText(
            """{"version":1,"selectedProfileId":9,"currentGroupId":5,"updatedAt":$older}""",
        )
        assertTrue(NativeConfigBuild.writeSelection(dir.path, 1, 2) { false })
        val value = JSONObject(selectionFile().readText())
        assertEquals(1, value.getLong("selectedProfileId"))
        assertEquals(2, value.getLong("currentGroupId"))
        assertTrue(value.getLong("updatedAt") > older)
    }

    @Test
    fun `an unchanged selection is not rewritten even with an implausible stamp`() {
        // Same selection: the document already describes this build's input, so
        // no rewrite (and no applied-config fingerprint churn) is allowed even
        // when the stamp is a wall-clock anomaly.
        val jumped = System.currentTimeMillis() + 90_000
        selectionFile().writeText(
            """{"version":1,"selectedProfileId":1,"currentGroupId":2,"updatedAt":$jumped}""",
        )
        val before = selectionFile().readText()
        assertTrue(NativeConfigBuild.writeSelection(dir.path, 1, 2) { false })
        assertEquals(before, selectionFile().readText())
    }

    @Test
    fun `the freshness reference is this prepare's start, not the write instant`() {
        // The documented rule compares against the instant prepare started, the
        // same reference Dart's projector takes. A stamp 25 s in the past but
        // 5 s AFTER the prepare start therefore still counts as newer intent:
        // the prepare cannot have observed it.
        val prepareStartedAt = System.currentTimeMillis() - 30_000
        val landedDuringPrepare = prepareStartedAt + 5_000
        selectionFile().writeText(
            """{"version":1,"selectedProfileId":9,"currentGroupId":5,"updatedAt":$landedDuringPrepare}""",
        )
        assertTrue(NativeConfigBuild.writeSelection(dir.path, 1, 2, prepareStartedAt) { false })
        val value = JSONObject(selectionFile().readText())
        assertEquals(9, value.getLong("selectedProfileId"))
        assertEquals(landedDuringPrepare, value.getLong("updatedAt"))
    }

    @Test
    fun `the headless write waits for Dart's lock instead of racing it`() {
        val lock = File(dir.path, "profile_selection.json.lock")
        assertTrue(lock.createNewFile())
        // Release the lock on the first retry step: proves the writer actually
        // waited on `$path.lock` (the same file Dart's withExclusiveLock holds).
        SelectionDocumentLock.sleep = {
            lock.delete()
        }
        try {
            assertTrue(NativeConfigBuild.writeSelection(dir.path, 1, 2) { false })
            assertFalse(lock.exists())
            assertEquals(1, JSONObject(selectionFile().readText()).getLong("selectedProfileId"))
        } finally {
            SelectionDocumentLock.sleep = originalSleep
        }
    }

    @Test
    fun `an unchanged selection is not rewritten`() {
        val older = System.currentTimeMillis() - 5_000
        selectionFile().writeText(
            """{"version":1,"selectedProfileId":1,"currentGroupId":2,"updatedAt":$older}""",
        )
        val before = selectionFile().readText()
        // Same selection (whatever its stamp): no write, no updatedAt churn — the
        // applied config fingerprint must survive an automatic boot re-prepare.
        // This is the ids branch of the rule, identical to Dart's projector.
        assertTrue(NativeConfigBuild.writeSelection(dir.path, 1, 2) { false })
        assertEquals(before, selectionFile().readText())
    }
}
