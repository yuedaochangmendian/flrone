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
        assertEquals("""{"inbounds":[]}""", parsed.first)
        assertEquals(listOf(7L, 9L), parsed.second)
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
        assertEquals(listOf(1L, 2L, 3L), parsed.second)
        assertTrue(
            NativeConfigBuild.parseConfigBuild(
                """{"code":0,"data":{"coreConfig":"{}"}}""",
            )!!.second.isEmpty(),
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
        val future = System.currentTimeMillis() + 60_000
        selectionFile().writeText(
            """{"version":1,"selectedProfileId":9,"currentGroupId":5,"updatedAt":$future}""",
        )
        // The headless prepare resolved an OLDER selection; the document holds a
        // newer UI intent (clock-drift tolerant comparison) and must win.
        assertTrue(NativeConfigBuild.writeSelection(dir.path, 1, 2) { false })
        val value = JSONObject(selectionFile().readText())
        assertEquals(9, value.getLong("selectedProfileId"))
        assertEquals(5, value.getLong("currentGroupId"))
        assertEquals(future, value.getLong("updatedAt"))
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
    fun `an unchanged or older selection is not rewritten`() {
        val now = System.currentTimeMillis() - 5_000
        selectionFile().writeText(
            """{"version":1,"selectedProfileId":1,"currentGroupId":2,"updatedAt":$now}""",
        )
        val before = selectionFile().readText()
        // Same selection, older stamp: no write, no updatedAt churn (the applied
        // config fingerprint must survive an automatic boot re-prepare).
        assertTrue(NativeConfigBuild.writeSelection(dir.path, 1, 2) { false })
        assertEquals(before, selectionFile().readText())
    }
}
