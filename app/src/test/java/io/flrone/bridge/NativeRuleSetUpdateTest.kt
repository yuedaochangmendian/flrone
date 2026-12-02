package io.flrone.bridge

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The native deferred-rule-set retry's pure decisions: the schedule matches the
 * Dart driver, and a replaced/stopped core ends the loop.
 */
class NativeRuleSetUpdateTest {

    @Test
    fun `the retry schedule matches the Dart driver`() {
        assertArrayEquals(
            longArrayOf(15_000L, 60_000L, 300_000L),
            NativeRuleSetUpdate.pausesMs,
        )
    }

    @Test
    fun `only the owner's running handle keeps the retry alive`() {
        assertTrue(NativeRuleSetUpdate.owned(handle = 7L, ownerHandle = 7L, running = true))
        assertFalse(
            "a replaced core must stop the old config's retry",
            NativeRuleSetUpdate.owned(handle = 7L, ownerHandle = 8L, running = true),
        )
        assertFalse(
            "a stopped core must stop the retry",
            NativeRuleSetUpdate.owned(handle = 7L, ownerHandle = 7L, running = false),
        )
        assertFalse(
            "there is no handle to update",
            NativeRuleSetUpdate.owned(handle = 0L, ownerHandle = 0L, running = true),
        )
    }
}
