package io.nekohasekai.sagernet

/**
 * The caller-trust predicate for the exported quick-toggle activities (S-03).
 *
 * Those activities are `exported="true"` and take no permission because they are the targets
 * of *pinned launcher shortcuts* and of our own widget PendingIntents — a permission gate would
 * break both. They do flip the VPN, so an arbitrary app must not be able to launch them.
 *
 * The old predicate trusted hardcoded OEM system-UI *package names*; an ordinary app can
 * install under `com.samsung.android.systemui` on a stock ROM and toggle the tunnel. Trust is
 * now based on facts resolved from the Android package manager: the launching UID must actually
 * belong to the reported package, and that package must be the system UI / a system app / signed
 * with our certificate / the currently resolved default HOME launcher. This object is the pure
 * decision, free of Android classes, so a JVM test can pin the truth table.
 */
internal object ShortcutCallerTrust {

    /** Facts the Android half resolves from `launchedFromUid` and the PackageManager. */
    data class CallerFacts(
        val packageName: String?,
        /** `PackageManager.getPackagesForUid(uid)` contains [packageName] — kills name spoofing. */
        val uidMatchesPackage: Boolean = false,
        val isSystemApp: Boolean = false,
        val isSystemUid: Boolean = false,
        /** Signed with the same certificate as our own package (e.g. our other components). */
        val signatureMatchesOwn: Boolean = false,
        /** The currently resolved default HOME launcher package. */
        val isResolvedHome: Boolean = false,
    )

    /**
     * Whether [caller] may toggle the VPN. An unknown origin is untrusted; a
     * package name alone is never sufficient (S-03).
     */
    fun isTrusted(caller: CallerFacts, ownPackage: String): Boolean {
        val pkg = caller.packageName
        if (pkg.isNullOrBlank() || !caller.uidMatchesPackage) return false
        if (pkg == ownPackage) return true
        if (caller.isSystemUid || caller.isSystemApp) return true
        if (caller.signatureMatchesOwn) return true
        return caller.isResolvedHome
    }
}
