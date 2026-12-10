package io.nekohasekai.sagernet.ui.settings

/**
 * The editor-only checks the bridge still needs.
 *
 * The old native settings/group editors are gone (the UI is Flutter), so the
 * per-field checks they carried were deleted with them; the bridge keeps only
 * [HTTP], the scheme allowlist `SubscriptionUrlCheck` (called by
 * `FlroneProfiles`) validates a subscription URL against.
 */
object SettingChecks {

    @JvmField
    val HTTP = listOf("http", "https")
}
