package io.nekohasekai.sagernet.bg

/**
 * Which channel a service notification posts on.
 *
 * Bettbox's keep-alive switch: `notificationHighPriority` reposts the service
 * notification on a HIGH-importance channel, because some vendor ROMs demote or
 * kill foreground services whose notification is minimal. Each service keeps its
 * base channel (`service-vpn` / `service-proxy`); the high variant is the same id
 * with a `-high` suffix, so the mapping stays a pure function and a JVM test can
 * pin it without an emulator.
 */
object NotificationChannelPolicy {

    const val HIGH_SUFFIX = "-high"

    fun channelFor(baseChannel: String, highPriority: Boolean): String =
        if (highPriority) baseChannel + HIGH_SUFFIX else baseChannel
}
