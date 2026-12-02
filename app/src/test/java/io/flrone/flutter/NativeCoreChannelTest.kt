package io.flrone.flutter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class NativeCoreChannelTest {

    @Test
    fun `nativeStart accepts only string config and identity`() {
        val parsed = parseNativeCoreCall(
            "core.nativeStart",
            mapOf("coreConfig" to """{"inbounds":[]}""", "identity" to "profile=1|route=default"),
        )
        assertTrue(parsed is ParsedCall.Start)
        val start = parsed as ParsedCall.Start
        assertEquals("""{"inbounds":[]}""", start.coreConfig)
        assertEquals("profile=1|route=default", start.identity)
    }

    @Test
    fun `a wrong config type is rejected without reading its value`() {
        val parsed = parseNativeCoreCall(
            "core.nativeStart",
            mapOf("coreConfig" to 7, "identity" to "profile=1"),
        )
        assertEquals(ParsedCall.Invalid("coreConfig must be a string"), parsed)
    }

    @Test
    fun `a missing or empty identity is rejected`() {
        assertEquals(
            ParsedCall.Invalid("identity must be a string"),
            parseNativeCoreCall("core.nativeStart", mapOf("coreConfig" to "{}")),
        )
        assertEquals(
            ParsedCall.Invalid("coreConfig and identity must not be empty"),
            parseNativeCoreCall("core.nativeStart", mapOf("coreConfig" to "", "identity" to "p")),
        )
    }

    @Test
    fun `non-map arguments are rejected for start`() {
        assertEquals(
            ParsedCall.Invalid("arguments must be a map"),
            parseNativeCoreCall("core.nativeStart", "{}"),
        )
    }

    @Test
    fun `status handle and close take no arguments`() {
        assertEquals(ParsedCall.Status, parseNativeCoreCall("core.nativeStatus", null))
        assertEquals(ParsedCall.Handle, parseNativeCoreCall("core.nativeHandle", null))
        assertEquals(ParsedCall.Close, parseNativeCoreCall("core.nativeClose", null))
        assertEquals(ParsedCall.OwnerKind, parseNativeCoreCall("core.ownerKind", null))
        assertEquals(
            ParsedCall.Invalid("arguments must be a map"),
            parseNativeCoreCall("core.nativeStatus", 42),
        )
        assertEquals(
            ParsedCall.Invalid("unexpected arguments"),
            parseNativeCoreCall("core.nativeClose", mapOf("coreConfig" to "secret")),
        )
    }

    @Test
    fun `ownerKind takes no arguments`() {
        assertEquals(
            ParsedCall.Invalid("arguments must be a map"),
            parseNativeCoreCall("core.ownerKind", 7),
        )
        assertEquals(
            ParsedCall.Invalid("unexpected arguments"),
            parseNativeCoreCall("core.ownerKind", mapOf("x" to 1)),
        )
    }

    @Test
    fun `uiMode requires a single boolean active flag`() {
        assertEquals(ParsedCall.SetUiMode(true), parseNativeCoreCall("core.uiMode", mapOf("active" to true)))
        assertEquals(ParsedCall.SetUiMode(false), parseNativeCoreCall("core.uiMode", mapOf("active" to false)))
        assertEquals(
            ParsedCall.Invalid("arguments must be a map"),
            parseNativeCoreCall("core.uiMode", null),
        )
        assertEquals(
            ParsedCall.Invalid("active must be a boolean"),
            parseNativeCoreCall("core.uiMode", mapOf("active" to "true")),
        )
        assertEquals(
            ParsedCall.Invalid("active must be a boolean"),
            parseNativeCoreCall("core.uiMode", emptyMap<String, Any?>()),
        )
        assertEquals(
            ParsedCall.Invalid("unexpected arguments"),
            parseNativeCoreCall("core.uiMode", mapOf("active" to true, "extra" to 1)),
        )
    }

    @Test
    fun `unknown methods are not implemented`() {
        assertEquals(ParsedCall.Unknown, parseNativeCoreCall("config.build", null))
        assertEquals(ParsedCall.Unknown, parseNativeCoreCall("core.nativeRestart", null))
    }
}
