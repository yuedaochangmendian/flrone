package io.flrone.bridge

import org.junit.After
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * KB-05: FlroneKernel's hooks and ffiMode are process-scoped, but they belong
 * to one engine session. A fast engine swap must not let the old engine's
 * dispose clear the new engine's callbacks or FFI claim.
 */
class FlroneKernelHooksTest {

    @After
    fun tearDown() {
        FlroneKernel.onWifiChanged = null
        FlroneKernel.onReloadWanted = null
        FlroneKernel.onStopWanted = null
        FlroneKernel.onStartWanted = null
        FlroneKernel.setFfiMode(false, null)
    }

    private class Hooks(tag: String) {
        // Capture a value so Kotlin does not share one singleton lambda
        // instance for both engines' hooks.
        val wifi: () -> Unit = { tag.hashCode() }
        val reload: () -> Unit = { tag.hashCode() }
        val stop: (Long) -> Unit = { tag.hashCode() }
        val start: () -> Unit = { tag.hashCode() }
    }

    @Test
    fun `an old engine releasing hooks leaves a newer engine's bindings intact`() {
        val old = Hooks("old")
        val oldOwner = Any()
        val new = Hooks("new")
        val newOwner = Any()

        FlroneKernel.onWifiChanged = old.wifi
        FlroneKernel.onReloadWanted = old.reload
        FlroneKernel.onStopWanted = old.stop
        FlroneKernel.onStartWanted = old.start
        FlroneKernel.setFfiMode(true, oldOwner)

        // A re-attach overwrites every hook before the old bridge's close lands.
        FlroneKernel.onWifiChanged = new.wifi
        FlroneKernel.onReloadWanted = new.reload
        FlroneKernel.onStopWanted = new.stop
        FlroneKernel.onStartWanted = new.start
        FlroneKernel.setFfiMode(true, newOwner)

        FlroneKernel.releaseEngineHooks(oldOwner, old.wifi, old.reload, old.stop, old.start)

        assertSame("the new Wi-Fi hook was cleared by the old engine", new.wifi, FlroneKernel.onWifiChanged)
        assertSame(new.reload, FlroneKernel.onReloadWanted)
        assertSame(new.stop, FlroneKernel.onStopWanted)
        assertSame("the new start hook was cleared by the old engine", new.start, FlroneKernel.onStartWanted)
        assertTrue("the old engine reset a newer FFI claim", FlroneKernel.ffiMode)
        assertSame(newOwner, FlroneKernel.ffiModeOwner)
    }

    @Test
    fun `the owning engine's release clears every hook and the ffi claim`() {
        val hooks = Hooks("only")
        val owner = Any()
        FlroneKernel.onWifiChanged = hooks.wifi
        FlroneKernel.onReloadWanted = hooks.reload
        FlroneKernel.onStopWanted = hooks.stop
        FlroneKernel.onStartWanted = hooks.start
        FlroneKernel.setFfiMode(true, owner)

        FlroneKernel.releaseEngineHooks(owner, hooks.wifi, hooks.reload, hooks.stop, hooks.start)

        assertNull(FlroneKernel.onWifiChanged)
        assertNull(FlroneKernel.onReloadWanted)
        assertNull(FlroneKernel.onStopWanted)
        assertNull(FlroneKernel.onStartWanted)
        assertFalse(FlroneKernel.ffiMode)
        assertNull(FlroneKernel.ffiModeOwner)
    }

    @Test
    fun `a driver answer without a ready FFI attach drops the claim`() {
        val owner = Any()
        FlroneKernel.setFfiMode(true, owner)
        FlroneKernel.setFfiMode(false, owner)
        assertFalse(FlroneKernel.ffiMode)
        assertNull(FlroneKernel.ffiModeOwner)
    }
}
