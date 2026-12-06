package io.nekohasekai.sagernet

import io.flrone.testing.TestSource
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** S-04: a non-boot action must never reach the VPN start path, and the receiver is not exported. */
class BootIntentPolicyTest {

    @Test
    fun `only the two boot actions are accepted`() {
        assertTrue(BootIntentPolicy.isBootAction(BootIntentPolicy.BOOT_COMPLETED))
        assertTrue(BootIntentPolicy.isBootAction(BootIntentPolicy.LOCKED_BOOT_COMPLETED))
        for (other in listOf(null, "", "android.intent.action.MY_PACKAGE_REPLACED", "com.evil.START_VPN")) {
            assertFalse(BootIntentPolicy.isBootAction(other))
        }
    }

    @Test
    fun `the manifest receiver is not exported`() {
        val manifest = TestSource.text("src/main/AndroidManifest.xml")
        val marker = "io.nekohasekai.sagernet.BootReceiver\""
        assertTrue("BootReceiver must be declared in the manifest", manifest.contains(marker))
        val receiver = manifest.substringAfter(marker).substringBefore("</receiver>")
        assertTrue(
            "the BootReceiver block must be the element, not the whole manifest",
            receiver.length < manifest.length,
        )
        assertTrue(receiver.contains("android:exported=\"false\""))
    }
}
