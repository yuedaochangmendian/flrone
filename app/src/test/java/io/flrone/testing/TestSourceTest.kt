package io.flrone.testing

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The guards that keep the source pins honest: every failure mode T2b removed
 * (wrong working directory, missing anchor, unbounded slice) is asserted here,
 * so the helper cannot itself regress into a silent pass.
 */
class TestSourceTest {

    private val bridge = "src/main/java/io/flrone/flutter/FlronePlatformBridge.kt"

    @Test
    fun `a real source resolves and is readable`() {
        assertTrue(TestSource.file(bridge).isFile)
        assertTrue(TestSource.text(bridge).contains("class FlronePlatformBridge("))
        assertTrue(TestSource.exists(bridge))
    }

    @Test
    fun `a missing source fails loudly and names every candidate path`() {
        val failure = runCatching {
            TestSource.file("src/main/java/io/flrone/definitely/NotAFile.kt")
        }.exceptionOrNull()

        assertTrue("a missing pinned source must fail", failure is AssertionError)
        val message = failure!!.message.orEmpty()
        assertTrue("the failure must name the pin: $message", message.contains("definitely/NotAFile.kt"))
        assertTrue("the failure must list the tried paths: $message", message.contains("Tried:"))
    }

    @Test
    fun `an ordered pin with a missing anchor fails instead of comparing -1`() {
        val failure = runCatching {
            TestSource.ordered(bridge, "definitely missing anchor", "class FlronePlatformBridge(", "meta")
        }.exceptionOrNull()

        assertTrue("a missing 'earlier' anchor must fail the pin", failure is AssertionError)
        assertTrue(
            "the failure must name the missing anchor",
            failure!!.message.orEmpty().contains("definitely missing anchor"),
        )
    }

    @Test
    fun `an ordered pin still checks the order when both anchors exist`() {
        TestSource.ordered(
            bridge,
            "class FlronePlatformBridge(",
            "private fun attachDocumentOwner()",
            "class before its member",
        )
        val failure = runCatching {
            TestSource.ordered(
                bridge,
                "private fun attachDocumentOwner()",
                "class FlronePlatformBridge(",
                "reversed",
            )
        }.exceptionOrNull()
        assertTrue("a reversed order must fail", failure is AssertionError)
        assertEquals(true, failure!!.message.orEmpty().contains("must come before"))
    }

    @Test
    fun `an unbounded slice is rejected`() {
        val whole = TestSource.text(bridge)
        val failure = runCatching { TestSource.bounded(whole, whole, "whole file as a member body") }
            .exceptionOrNull()

        assertTrue("a slice that is the whole source must fail", failure is AssertionError)
        assertTrue(
            "the failure must say the slice was not bounded",
            failure!!.message.orEmpty().contains("not bounded"),
        )
        runCatching { TestSource.bounded("   ", whole, "blank") }
            .also { assertTrue("a blank slice must fail", it.exceptionOrNull() is AssertionError) }
    }
}
