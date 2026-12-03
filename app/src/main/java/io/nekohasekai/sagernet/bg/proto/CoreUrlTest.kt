package io.nekohasekai.sagernet.bg.proto

import io.flrone.core.CoreTestRequest
import io.nekohasekai.sagernet.database.ProfileManager
import io.nekohasekai.sagernet.database.ProxyEntity
import io.nekohasekai.sagernet.database.StoredProfile

/**
 * vpn_exit_endpoint (mainwindow_view.cpp:360-371): [profile] leaves through an OpenVPN or OpenConnect endpoint, a
 * chain through its last hop, so a failed test of its running instance asks for the tunnel verdict of `proxy`.
 */
internal fun exitsThroughVpn(profile: ProxyEntity?): Boolean {
    val exit = if (profile?.isChain() == true) {
        StoredProfile.chainHops(profile.type, profile.outboundJson).lastOrNull()?.let(ProfileManager::getProfile)
    } else {
        profile
    }
    return exit?.isVpnProfile() == true
}

/** What a probe box is started with: the config and the tags to measure. */
internal fun CoreConfig.applyTo(request: CoreTestRequest) {
    request.coreConfig = coreConfig
    outboundTags.forEach(request::addOutboundTag)
}
