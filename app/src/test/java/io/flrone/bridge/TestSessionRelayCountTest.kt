package io.flrone.bridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * C-08: the `test_session` relay's comment said "six `speedTestSession*`
 * actions" while Go registers five. A count in prose drifts silently, so it is
 * now checked against the Go registry: adding or removing a session action
 * without updating the Kotlin doc fails here.
 */
class TestSessionRelayCountTest {

    private fun source(path: String): String {
        val file = File(path)
        assertTrue("source not found: ${file.absolutePath}", file.exists())
        return file.readText()
    }

    private val numberWords = listOf(
        "zero", "one", "two", "three", "four", "five",
        "six", "seven", "eight", "nine", "ten",
    )

    @Test
    fun `the relay doc names the number of speedTestSession actions Go registers`() {
        val go = source("../buildScript/core-patch/core/mobile/test_session_actions.go")
        val registered = Regex("""register\(speedTestSession\w+Method""").findAll(go).count()
        assertTrue("the Go registry parse found no actions", registered in 1..10)

        val kotlin = source("src/main/java/io/flrone/bridge/FlroneTestSessions.kt")
        val expected = "the ${numberWords[registered]} `speedTestSession*` actions"
        assertTrue(
            "FlroneTestSessions' relay doc must name $registered actions (\"$expected\")",
            kotlin.contains(expected),
        )
        assertEquals(
            "the relay handles start/stop/dismiss/sort/remove for every session action",
            registered,
            listOf(
                "test_session_start", "test_session_stop", "test_session_dismiss",
                "test_session_sort", "test_session_remove",
            ).count { method -> kotlin.contains("\"$method\"") },
        )
    }
}
