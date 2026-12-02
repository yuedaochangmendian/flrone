package io.flrone.bridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The tile/boot native bootstrap is the only start with no Dart isolate to
 * build a config. These pin the fail-closed rule: an accepted record is used
 * only when its fingerprint still matches; anything else must be rejected so
 * the caller stops the service instead of creating a service engine.
 */
class NativeTileStartTest {

    private val options = mapOf<String, Any?>(
        "coreConfig" to """{"inbounds":[{"type":"mixed"}]}""",
        "involvedProfileIds" to listOf(7L, 9),
        "routeId" to 0L,
    )

    @Test
    fun `a matching accepted record yields the config identity and profile ids`() {
        val accepted = NativeTileStart.from("fp-1", options)!!
        assertEquals("""{"inbounds":[{"type":"mixed"}]}""", accepted.coreConfig)
        assertEquals("fp-1", accepted.identity)
        assertEquals(listOf(7L, 9L), accepted.involvedProfileIds)
    }

    @Test
    fun `a deferred config carries the rule-set retry flag`() {
        assertTrue(NativeTileStart.from("fp-1", options + ("deferRuleSets" to true))!!.deferRuleSets)
        assertFalse(NativeTileStart.from("fp-1", options)!!.deferRuleSets)
    }

    @Test
    fun `a stale fingerprint is rejected`() {
        assertNull(NativeTileStart.fromStore("fp-2", { "fp-1" }, { options }))
    }

    @Test
    fun `a missing fingerprint or options record is rejected`() {
        assertNull(NativeTileStart.fromStore("fp-1", { null }, { options }))
        assertNull(NativeTileStart.fromStore("fp-1", { "fp-1" }, { null }))
        assertNull(NativeTileStart.fromStore("fp-1", { "" }, { options }))
    }

    @Test
    fun `an empty or missing coreConfig is rejected`() {
        assertNull(NativeTileStart.from("fp-1", options + ("coreConfig" to "")))
        assertNull(NativeTileStart.from("fp-1", mapOf("involvedProfileIds" to listOf(1L))))
        assertNull(NativeTileStart.from("fp-1", mapOf("coreConfig" to 7)))
    }

    @Test
    fun `profile ids are optional and tolerate the codec's number shapes`() {
        val accepted = NativeTileStart.from(
            "fp-1",
            options + ("involvedProfileIds" to listOf(1, 2L, "3", "bad", null, 4.5)),
        )!!
        assertEquals(listOf(1L, 2L, 3L, 4L), accepted.involvedProfileIds)
        assertEquals(emptyList<Long>(), NativeTileStart.from("fp-1", mapOf("coreConfig" to "{}"))!!.involvedProfileIds)
    }

    @Test
    fun `an empty identity is rejected`() {
        assertNull(NativeTileStart.from("", options))
    }

    @Test
    fun `hasCurrent is exactly the fromStore accept rule`() {
        assertTrue(NativeTileStart.hasCurrent("fp-1", { "fp-1" }, { options }))
        assertFalse(NativeTileStart.hasCurrent("fp-2", { "fp-1" }, { options }))
        assertFalse(NativeTileStart.hasCurrent("fp-1", { null }, { options }))
        assertFalse(NativeTileStart.hasCurrent("fp-1", { "fp-1" }, { null }))
        assertFalse(
            NativeTileStart.hasCurrent(
                "fp-1",
                { "fp-1" },
                { options + ("coreConfig" to "") },
            ),
        )
    }
}
