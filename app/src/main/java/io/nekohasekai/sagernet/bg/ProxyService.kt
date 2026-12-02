package io.nekohasekai.sagernet.bg

import android.app.Service
import android.content.Intent
import io.nekohasekai.sagernet.ktx.Logs

class ProxyService : Service(), BaseService.Interface {
    override val data = BaseService.Data(this)
    override val tag: String get() = "SagerNetProxyService"
    override fun createNotification(profileName: String): ServiceNotification =
        ServiceNotification(this, profileName, "service-proxy", true)

    override fun onBind(intent: Intent) = super.onBind(intent)
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int =
        super<BaseService.Interface>.onStartCommand(intent, flags, startId)

    override fun onDestroy() {
        // T7-03: ProxyService had no destroy tail at all — the foreground
        // notification, the action receiver and the connecting job all leaked
        // with the instance when stopOtherService or the system destroyed it.
        runCatching { data.notification?.destroy() }
            .onFailure { Logs.w("ProxyService: notification destroy failed: ${it.message}") }
        data.notification = null
        teardownAfterDestroy()
        super.onDestroy()
    }
}
