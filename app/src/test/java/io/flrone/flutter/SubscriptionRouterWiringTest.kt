package io.flrone.flutter

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * W1 follow-up: the subscription queue moved with the document owner. The
 * router delivers the poller's and the editor's commands to the owning
 * engine's Dart queue — the UI engine's `io.flrone/ui_subscriptions` channel
 * when its bridge is attached, the dormant service engine's
 * `io.flrone/service` channel otherwise — and a dispatch with no engine at
 * all fails loudly instead of being silently dropped.
 *
 * These pieces need device engines/loopers, so — like [SubscriptionPollWiringTest]
 * — this test pins the source contract on both ends of the move.
 */
class SubscriptionRouterWiringTest {

    private fun source(path: String): String {
        val file = File(path)
        assertTrue("source not found: ${file.absolutePath}", file.exists())
        return file.readText()
    }

    private val router by lazy {
        source("src/main/java/io/flrone/flutter/SubscriptionRouter.kt")
    }
    private val bridge by lazy {
        source("src/main/java/io/flrone/flutter/FlronePlatformBridge.kt")
    }
    private val serviceBridge by lazy {
        source("src/main/java/io/flrone/flutter/ServiceBridge.kt")
    }
    private val scheduler by lazy {
        source("src/main/java/io/nekohasekai/sagernet/group/SubscriptionScheduler.kt")
    }
    private val profiles by lazy {
        source("src/main/java/io/flrone/bridge/FlroneProfiles.kt")
    }
    private val commands by lazy {
        source("src/main/java/io/flrone/bridge/FlroneCommands.kt")
    }
    private val uiEngine by lazy { source("../flutter/lib/ui_engine.dart") }
    private val boxApi by lazy { source("../flutter/lib/box_api/configurations_api.dart") }
    private val serviceEntry by lazy { source("../flutter/lib/service_entry.dart") }
    private val runtime by lazy {
        source("../flutter/lib/services/subscription_runtime.dart")
    }

    @Test
    fun `the router prefers the UI queue and fails when no engine is attached`() {
        assertTrue(
            "the router must carry a live UI channel handle",
            router.contains("internal var uiChannel: MethodChannel? = null"),
        )
        assertTrue(
            "a UI-attached dispatch must ride ui_subscriptions, never the box channel",
            router.contains("routed to the UI engine queue") &&
                router.contains("awaitUi("),
        )
        assertTrue(
            "single-engine has no service fallback to route to",
            !router.contains("ServiceBridge.requestSubscription") &&
                !router.contains("ServiceBridge.requestSubscriptionAwait"),
        )
        assertTrue(
            "an ownerless command fails loudly",
            router.contains("needs the UI engine, which is not attached"),
        )
    }

    @Test
    fun `the router channel is the dedicated ui_subscriptions surface`() {
        assertTrue(
            "the bridge must register the dedicated channel at attach",
            bridge.contains("\"io.flrone/ui_subscriptions\"") &&
                bridge.contains("SubscriptionRouter.uiChannel ="),
        )
        assertTrue(
            "the box channel must NOT be the router's target (its Dart side installs no handler)",
            !bridge.contains("SubscriptionRouter.uiBoxChannel"),
        )
        assertTrue(
            "close must detach the router channel before the ownership falls back, " +
                "so a command cannot be routed into a dead handler",
            bridge.indexOf("SubscriptionRouter.uiChannel = null") <
                bridge.indexOf("DartProfileWriter.detach(DartProfileWriter.OwnerRole.UI)"),
        )
    }

    @Test
    fun `the fire-and-forget reply means delivery, not completion`() {
        assertTrue(
            "the contract comment must pin the enqueue-not-await semantics",
            router.contains("NOT \"refresh finished\""),
        )
    }

    @Test
    fun `the Dart handler answers the five commands with the service reply shapes`() {
        assertTrue(
            "the ui engine installs the router's Dart handler",
            uiEngine.contains("uiSubscriptionsChannel.setMethodCallHandler"),
        )
        for (method in listOf(
            "subscription.refresh",
            "subscription.refreshAll",
            "subscription.awaitIdle",
            "subscription.refreshMany",
            "subscription.create",
        )) {
            assertTrue(
                "the handler must answer $method",
                uiEngine.contains("case '$method':"),
            )
        }
        assertTrue(
            "refreshMany must answer the poller's {ok, gids} envelope",
            uiEngine.contains("{'ok': true, 'gids': gids.toList()}"),
        )
        assertTrue(
            "create must answer through the runtime's {ok, gid, name, added, reportText}",
            uiEngine.contains("return runtime.create(map);"),
        )
        assertTrue(
            "the runtime's create keeps the service reply shape",
            runtime.contains("'ok': true,") &&
                runtime.contains("'gid': created.gid,") &&
                runtime.contains("'reportText': created.reportText,"),
        )
    }

    @Test
    fun `a UI-originated refresh takes the local runtime without the Kotlin round trip`() {
        assertTrue(
            "the update enqueue must prefer the local runtime",
            boxApi.contains("final runtime = subscriptionRuntime;") &&
                boxApi.contains("runtime.refresh(gid, showDiff: true)"),
        )
        assertTrue(
            "the no-runtime fallback (the Kotlin duty) stays",
            boxApi.contains("configurationPlatform('update', {'id': id})"),
        )
    }

    @Test
    fun `the Kotlin callers route through the router`() {
        assertTrue(
            "the poller dispatches through the router",
            scheduler.contains("SubscriptionRouter.dispatchSuspendAwait("),
        )
        assertTrue(
            "the editor's create dispatches through the router",
            profiles.contains("SubscriptionRouter.dispatchSuspendAwait(\"subscription.create\", payload)"),
        )
        assertTrue(
            "the URL-edit refresh dispatches through the router",
            profiles.contains("SubscriptionRouter.dispatchSuspend("),
        )
        assertTrue(
            "the manual update dispatches through the router",
            commands.contains("SubscriptionRouter.dispatchSuspend("),
        )
    }

    @Test
    fun `the service engine still hosts its own queue for the ownerless window`() {
        assertTrue(
            "the service runtime instantiation stays",
            serviceEntry.contains("SubscriptionRuntime(") &&
                serviceEntry.contains("storeOf: () => documentOwner.store"),
        )
        assertTrue(
            "the router command arms on the service channel stay",
            serviceBridge.contains("\"subscription.fetch\"") &&
                serviceBridge.contains("\"subscription.foreground\"") &&
                serviceBridge.contains("subscription.refreshMany"),
        )
    }

    @Test
    fun `the router cannot silently drop a command with no engine at all`() {
        // The awaitable path: a missing channel fails the caller
        assertTrue(
            serviceBridge.contains("no service channel"),
        )
        // The router's own detach-mid-dispatch contract
        assertTrue(
            router.contains("the UI engine detached"),
        )
        // The Kotlin-callable dispatch surfaces the same refusals as errors
        assertTrue(
            router.contains("cont.resumeWithException"),
        )
        assertFalse(
            "no fire-and-forget swallow of a dead-UI dispatch",
            router.contains("catch (_: IllegalStateException)"),
        )
    }
}
