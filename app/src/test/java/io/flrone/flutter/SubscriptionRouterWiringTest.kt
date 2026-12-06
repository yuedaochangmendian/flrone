package io.flrone.flutter

import io.flrone.testing.TestSource
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * W1 follow-up: the subscription queue moved with the document owner. The
 * router delivers the poller's and the editor's commands to the UI engine's
 * `io.flrone/ui_subscriptions` channel when the document owner (the UI
 * engine's bridge) is attached; with no UI engine attached there is nothing
 * to deliver to, so a dispatch fails loudly instead of being silently
 * dropped — and the poller's no-owner case returns Result.success() before
 * it ever reaches the router.
 *
 * These pieces need device engines/loopers, so — like [SubscriptionPollWiringTest]
 * — this test pins the source contract on both ends of the move.
 */
class SubscriptionRouterWiringTest {

    /** T2b: the shared resolver; a missing file fails with every candidate path. */
    private fun source(path: String): String = TestSource.text(path)

    private val router by lazy {
        source("src/main/java/io/flrone/flutter/SubscriptionRouter.kt")
    }
    private val bridge by lazy {
        source("src/main/java/io/flrone/flutter/FlronePlatformBridge.kt")
    }
    private val profiles by lazy {
        source("src/main/java/io/flrone/bridge/FlroneProfiles.kt")
    }
    private val commands by lazy {
        source("src/main/java/io/flrone/bridge/FlroneCommands.kt")
    }
    private val uiEngine by lazy { source("../flutter/lib/ui_engine.dart") }
    private val boxApi by lazy { source("../flutter/lib/box_api/configurations_api.dart") }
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
        // A bare indexOf() comparison passes when the anchor is missing (-1 < n);
        // ordered() fails with the missing anchor's name instead.
        TestSource.ordered(
            "src/main/java/io/flrone/flutter/FlronePlatformBridge.kt",
            "SubscriptionRouter.uiChannel = null",
            "DartProfileWriter.detach(DartProfileWriter.OwnerRole.UI)",
            "close must detach the router channel before the document owner lets go, " +
                "so a command cannot be routed into a dead handler",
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
            "refreshMany must answer the router's {ok, gids} envelope",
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
    fun `the router cannot silently drop a command with no engine at all`() {
        // No UI channel (the only engine in the single-engine app): fail the caller.
        assertTrue(router.contains("needs the UI engine, which is not attached"))
        // A detach between the channel read and the invoke still fails the suspend call.
        assertTrue(router.contains("owner changed"))
        assertTrue(router.contains("cont.resumeWithException"))
    }
}
