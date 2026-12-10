package io.nekohasekai.sagernet.update

import android.content.Context
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequest
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.google.common.util.concurrent.ListenableFuture
import io.nekohasekai.sagernet.BuildConfig
import io.nekohasekai.sagernet.database.DataStore
import io.nekohasekai.sagernet.ktx.Logs
import io.nekohasekai.sagernet.ktx.app
import io.nekohasekai.sagernet.ktx.runOnDefaultDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/** The Android-only daily update check (updateCheckAuto): a notification when a newer release exists. */
object UpdateScheduler {

    private const val WORK_NAME = "UpdateCheck"

    /**
     * (Re)schedules or cancels the daily check; [keepExisting] (app start) leaves a scheduled check alone. [enabled]
     * overrides updateCheckAuto from a change listener, which runs before the new value is stored.
     */
    fun schedule(keepExisting: Boolean = false, enabled: Boolean? = null) {
        runOnDefaultDispatcher {
            val workManager = WorkManager.getInstance(app)
            try {
                if (!BuildConfig.IN_APP_UPDATER || !(enabled ?: DataStore.updateCheckAuto)) {
                    workManager.cancelUniqueWork(WORK_NAME).result.await()
                    return@runOnDefaultDispatcher
                }
                val request = PeriodicWorkRequest.Builder(CheckTask::class.java, 1, TimeUnit.DAYS)
                    .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                    .build()
                val policy = if (keepExisting) ExistingPeriodicWorkPolicy.KEEP else ExistingPeriodicWorkPolicy.UPDATE
                workManager.enqueueUniquePeriodicWork(WORK_NAME, policy, request).result.await()
            } catch (e: Throwable) {
                Logs.w("UpdateScheduler: scheduling failed", e)
            }
        }
    }

    private suspend fun <T> ListenableFuture<T>.await(): T = suspendCancellableCoroutine { cont ->
        addListener({
            try {
                cont.resume(get())
            } catch (e: Throwable) {
                cont.resumeWithException(e)
            }
        }, { it.run() })
    }

    class CheckTask(appContext: Context, params: WorkerParameters) : CoroutineWorker(appContext, params) {
        override suspend fun doWork(): Result {
            if (!BuildConfig.IN_APP_UPDATER || !DataStore.updateCheckAuto) return Result.success()
            val result = withContext(Dispatchers.IO) { UpdateChecker.check(applicationContext) }
            if (result is UpdateChecker.Result.Available) {
                val offer = result.offer
                if (offer.versionCode == 0L || offer.versionCode != DataStore.updateSkippedVersionCode) {
                    UpdateNotifications.available(applicationContext, offer)
                }
            }
            return Result.success()
        }
    }
}
