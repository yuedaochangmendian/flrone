package io.nekohasekai.sagernet

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Truth table for the exported quick-toggle caller check (S-03). A package name
 * alone is never enough: the Android half resolves the launching UID and the
 * package facts; this pure predicate decides whether the VPN may flip.
 */
class ShortcutCallerTrustTest {

    private val own = "com.throneflclash"
    private val home = "com.google.android.apps.nexuslauncher"

    @Test
    fun `own package is trusted only when its uid matches`() {
        assertTrue(
            ShortcutCallerTrust.isTrusted(
                ShortcutCallerTrust.CallerFacts(own, uidMatchesPackage = true), own,
            )
        )
        assertFalse(
            ShortcutCallerTrust.isTrusted(
                ShortcutCallerTrust.CallerFacts(own, uidMatchesPackage = false), own,
            )
        )
    }

    @Test
    fun `the resolved default HOME launcher is trusted with a matching uid`() {
        assertTrue(
            ShortcutCallerTrust.isTrusted(
                ShortcutCallerTrust.CallerFacts(home, uidMatchesPackage = true, isResolvedHome = true), own,
            )
        )
        // A launcher that is not the current default must not toggle.
        assertFalse(
            ShortcutCallerTrust.isTrusted(
                ShortcutCallerTrust.CallerFacts(home, uidMatchesPackage = true), own,
            )
        )
        // Nor may a non-default launcher claim the default launcher's package name.
        assertFalse(
            ShortcutCallerTrust.isTrusted(
                ShortcutCallerTrust.CallerFacts(home, uidMatchesPackage = false, isResolvedHome = true), own,
            )
        )
    }

    @Test
    fun `system ui is trusted through system facts not its package name`() {
        assertTrue(
            ShortcutCallerTrust.isTrusted(
                ShortcutCallerTrust.CallerFacts("com.android.systemui", uidMatchesPackage = true, isSystemUid = true), own,
            )
        )
        assertTrue(
            ShortcutCallerTrust.isTrusted(
                ShortcutCallerTrust.CallerFacts("com.samsung.android.systemui", uidMatchesPackage = true, isSystemApp = true), own,
            )
        )
        assertTrue(
            ShortcutCallerTrust.isTrusted(
                ShortcutCallerTrust.CallerFacts("com.oneplus.systemui", uidMatchesPackage = true, signatureMatchesOwn = true), own,
            )
        )
    }

    @Test
    fun `a fake OEM package name is refused`() {
        // The original S-03 exploit: an installable package with an OEM systemui
        // name but no system flag / signature / launcher role.
        assertFalse(
            ShortcutCallerTrust.isTrusted(
                ShortcutCallerTrust.CallerFacts("com.samsung.android.systemui", uidMatchesPackage = true), own,
            )
        )
        assertFalse(
            ShortcutCallerTrust.isTrusted(
                ShortcutCallerTrust.CallerFacts("com.evil.app", uidMatchesPackage = true), own,
                )
        )
    }

    @Test
    fun `null or blank caller is refused`() {
        assertFalse(ShortcutCallerTrust.isTrusted(ShortcutCallerTrust.CallerFacts(null), own))
        assertFalse(ShortcutCallerTrust.isTrusted(ShortcutCallerTrust.CallerFacts("   ", uidMatchesPackage = true), own))
    }
}
