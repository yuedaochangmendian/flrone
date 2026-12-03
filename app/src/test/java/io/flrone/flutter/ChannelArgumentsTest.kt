package io.flrone.flutter

import io.flutter.plugin.common.MethodCall
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * KB-14: `preferences.set` / `settings.patch` reject a malformed `value`.
 *
 * Both arms read the argument as `Map?` and fell back to an empty map, so a
 * string/list/missing payload answered success after writing nothing. The
 * helper keeps a real (even empty) map and returns null for every other shape;
 * the bridge turns null into an `invalid_argument` reply.
 */
class ChannelArgumentsTest {

    @Test
    fun `a map value keeps its entries with string keys`() {
        val call = MethodCall("settings.patch", mapOf("value" to mapOf("a" to 1, "b" to true)))
        assertEquals(mapOf("a" to 1, "b" to true), call.mapArgument("value"))
    }

    @Test
    fun `an empty map is a valid (no-op) patch`() {
        val call = MethodCall("settings.patch", mapOf("value" to emptyMap<String, Any?>()))
        assertEquals(emptyMap<String, Any?>(), call.mapArgument("value"))
    }

    @Test
    fun `a non-map value is rejected instead of becoming an empty write`() {
        assertNull(MethodCall("preferences.set", mapOf("value" to "oops")).mapArgument("value"))
        assertNull(MethodCall("preferences.set", mapOf("value" to listOf(1, 2))).mapArgument("value"))
        assertNull(MethodCall("settings.patch", mapOf("value" to 7)).mapArgument("value"))
        assertNull(MethodCall("settings.patch", mapOf("value" to null)).mapArgument("value"))
    }

    @Test
    fun `a missing value or non-map arguments are rejected`() {
        assertNull(MethodCall("preferences.set", emptyMap<String, Any?>()).mapArgument("value"))
        assertNull(MethodCall("preferences.set", null).mapArgument("value"))
        assertNull(MethodCall("settings.patch", listOf("not", "a", "map")).mapArgument("value"))
    }

    @Test
    fun `a map with non-string keys is normalised like the wire decoder does`() {
        val call = MethodCall("settings.patch", mapOf("value" to mapOf(3 to "x")))
        assertEquals(mapOf("3" to "x"), call.mapArgument("value"))
    }
}
