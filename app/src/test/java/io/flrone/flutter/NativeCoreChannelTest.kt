package io.flrone.flutter

import io.flrone.bridge.NativeCoreOwner
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.nio.ByteBuffer
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class NativeCoreChannelTest {

    @After
    fun tearDown() {
        NativeCoreOwner.clearForTesting()
    }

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
    fun `oversized and NUL-bearing inputs are rejected without echoing them`() {
        val hugeConfig = "x".repeat(NativeCoreChannel.MAX_CONFIG_CHARS + 1)
        assertEquals(
            ParsedCall.Invalid("coreConfig is too large"),
            parseNativeCoreCall("core.nativeStart", mapOf("coreConfig" to hugeConfig, "identity" to "p")),
        )
        val hugeIdentity = "i".repeat(NativeCoreChannel.MAX_IDENTITY_CHARS + 1)
        assertEquals(
            ParsedCall.Invalid("identity is too large"),
            parseNativeCoreCall("core.nativeStart", mapOf("coreConfig" to "{}", "identity" to hugeIdentity)),
        )
        for (bad in listOf("a\u0000b", "\u0000", "a\u0000")) {
            val configParsed = parseNativeCoreCall(
                "core.nativeStart", mapOf("coreConfig" to "{$bad}", "identity" to "p"),
            ) as ParsedCall.Invalid
            assertEquals("strings must not contain NUL", configParsed.reason)
            assertFalse("payload echoed", configParsed.reason.contains(bad))
            val identityParsed = parseNativeCoreCall(
                "core.nativeStart", mapOf("coreConfig" to "{}", "identity" to bad),
            ) as ParsedCall.Invalid
            assertEquals("strings must not contain NUL", identityParsed.reason)
        }
        assertEquals(
            NativeCoreChannel.MAX_CONFIG_CHARS,
            (parseNativeCoreCall(
                "core.nativeStart",
                mapOf("coreConfig" to "x".repeat(NativeCoreChannel.MAX_CONFIG_CHARS), "identity" to "p"),
            ) as ParsedCall.Start).coreConfig.length,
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

    // ---- KB-01/CORE-03: main-thread reads must not wait on a lifecycle writer ----

    /**
     * A core whose [NativeCoreOwner.CoreAdapter.startInstance] parks inside the
     * JNI crossing until released, simulating the seconds-long tun bring-up.
     */
    private class BlockingStartCore : NativeCoreOwner.CoreAdapter {
        val startEntered = CountDownLatch(1)
        private val releaseStart = CountDownLatch(1)

        fun releaseStart() {
            releaseStart.countDown()
        }

        override fun startInstance(coreConfig: String): Long {
            startEntered.countDown()
            releaseStart.await(5, TimeUnit.SECONDS)
            return 77L
        }

        override fun closeInstance(handle: Long) {}
        override fun instanceAlive(handle: Long): Boolean = true
        override fun instanceStatus(handle: Long): String = "{}"
        override fun lastError(): String = ""
    }

    private class FakeMessenger : BinaryMessenger {
        override fun send(channel: String, message: ByteBuffer?) {}
        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {}
        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) {}
    }

    private class RecordingResult : MethodChannel.Result {
        val settled = CountDownLatch(1)

        @Volatile var successValue: Any? = null
        @Volatile var errorCode: String? = null

        override fun success(result: Any?) {
            successValue = result
            settled.countDown()
        }

        override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
            this.errorCode = errorCode
            settled.countDown()
        }

        override fun notImplemented() {
            settled.countDown()
        }
    }

    @Test
    fun `handle and ownerKind answer on the main thread while a start is blocked on JNI`() {
        val core = BlockingStartCore()
        val owner = NativeCoreOwner.forTesting(core)
        val channel = NativeCoreChannel(FakeMessenger(), owner)

        val startThread = Thread { owner.start("""{"inbounds":[]}""", "profile=1") }
        startThread.start()
        assertTrue("the start never reached the JNI crossing", core.startEntered.await(5, TimeUnit.SECONDS))

        // Platform-main-thread-like reads during the crossing: the handler
        // must answer synchronously from the volatile snapshot, never take the
        // writer lock, and never wait on the JNI start.
        val callsDone = CountDownLatch(1)
        val handleResult = RecordingResult()
        val kindResult = RecordingResult()
        Thread {
            channel.onMethodCall(MethodCall("core.nativeHandle", null), handleResult)
            channel.onMethodCall(MethodCall("core.ownerKind", null), kindResult)
            callsDone.countDown()
        }.start()
        assertTrue(
            "a Handle/OwnerKind read blocked behind the in-flight start",
            callsDone.await(100, TimeUnit.MILLISECONDS),
        )
        assertEquals(mapOf("handle" to 0L, "ok" to true), handleResult.successValue)
        assertEquals("none", kindResult.successValue)

        core.releaseStart()
        startThread.join(5000)
        assertEquals(77L, owner.nativeHandle)
        // After publication the same synchronous reads report the live handle.
        val published = RecordingResult()
        channel.onMethodCall(MethodCall("core.ownerKind", null), published)
        assertEquals("native", published.successValue)
    }
}
