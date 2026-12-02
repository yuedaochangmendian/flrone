package io.nekohasekai.sagernet

import android.app.Activity
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.os.Build
import android.os.Process

/**
 * Android half of the exported-shortcut caller check (S-03). `getLaunchedFromPackage()`
 * alone is a name an installed app can choose; on API 34+ the launching UID is
 * additionally verified to belong to that package. On every API the package must
 * be a system app/UID, signed with our own certificate, or the resolved default
 * HOME launcher. `ACTION_CREATE_SHORTCUT`
 * is exempt: the launcher is asking us to *create* a shortcut, not to toggle.
 */
internal object ShortcutCallerGuard {

    /** True when the caller may cause a VPN toggle; activities must finish without acting otherwise. */
    fun isTrustedCaller(activity: Activity): Boolean {
        if (activity.intent?.action == Intent.ACTION_CREATE_SHORTCUT) return true
        val caller = runCatching { activity.launchedFromPackage }.getOrNull()
        if (caller.isNullOrBlank()) return false
        // `getLaunchedFromUid()` is API 34+. On older devices identity is
        // established from the PackageManager facts below (system flag /
        // signature / default launcher), which already resist a spoofed name.
        val uid = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            runCatching { activity.launchedFromUid }.getOrNull() ?: -1
        } else -1

        val pm = activity.packageManager
        val packagesForUid = runCatching {
            pm.getPackagesForUid(uid)?.toSet() ?: emptySet()
        }.getOrDefault(emptySet())
        val ownPackage = activity.packageName
        val facts = ShortcutCallerTrust.CallerFacts(
            packageName = caller,
            uidMatchesPackage = if (uid >= 0) caller in packagesForUid else true,
            isSystemUid = uid >= 0 && uid == Process.SYSTEM_UID,
            isSystemApp = isSystemApp(pm, caller),
            signatureMatchesOwn = signatureMatches(pm, caller, ownPackage),
            isResolvedHome = caller in resolveHomeLauncherPackages(pm),
        )
        return ShortcutCallerTrust.isTrusted(facts, ownPackage)
    }

    private fun isSystemApp(pm: PackageManager, packageName: String): Boolean = runCatching {
        val info = pm.getApplicationInfo(packageName, 0)
        (info.flags and (ApplicationInfo.FLAG_SYSTEM or ApplicationInfo.FLAG_UPDATED_SYSTEM_APP)) != 0
    }.getOrDefault(false)

    /** Same signing certificate as our own package; never trust a bare package name. */
    @Suppress("DEPRECATION")
    private fun signatureMatches(pm: PackageManager, caller: String, ownPackage: String): Boolean = runCatching {
        if (caller == ownPackage) return@runCatching true
        fun firstSignature(packageName: String): ByteArray? =
            pm.getPackageInfo(packageName, PackageManager.GET_SIGNATURES)
                ?.signatures?.firstOrNull()?.toByteArray()
        val mine = firstSignature(ownPackage) ?: return@runCatching false
        val theirs = firstSignature(caller) ?: return@runCatching false
        mine.contentEquals(theirs)
    }.getOrDefault(false)

    private fun resolveHomeLauncherPackages(pm: PackageManager): Set<String> {
        val home = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME)
        val flags = PackageManager.MATCH_DEFAULT_ONLY or PackageManager.GET_RESOLVED_FILTER
        return runCatching {
            pm.resolveActivity(home, flags)?.activityInfo?.packageName
                ?.let { setOf(it) }
                ?: emptySet()
        }.getOrDefault(emptySet())
    }
}
