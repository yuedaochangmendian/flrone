package io.nekohasekai.sagernet.ktx

import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.util.TypedValue
import android.view.View
import android.widget.FrameLayout
import android.widget.Toast
import androidx.annotation.AttrRes
import androidx.annotation.ColorRes
import androidx.core.content.ContextCompat
import androidx.core.view.isGone
import androidx.core.view.isVisible
import androidx.fragment.app.DialogFragment
import androidx.fragment.app.Fragment
import androidx.fragment.app.FragmentManager
import androidx.preference.Preference
import io.nekohasekai.sagernet.BuildConfig
import io.nekohasekai.sagernet.R
import com.google.android.material.snackbar.Snackbar
import io.nekohasekai.sagernet.SagerNet
import io.nekohasekai.sagernet.database.DataStore
import io.nekohasekai.sagernet.ui.MainActivity
import io.nekohasekai.sagernet.ui.MessageStore
import io.nekohasekai.sagernet.ui.ThemedActivity
import kotlinx.coroutines.CancellableContinuation
import kotlinx.coroutines.delay

inline fun <T> Iterable<T>.forEachTry(action: (T) -> Unit) {
    var result: Exception? = null
    for (element in this) try {
        action(element)
    } catch (e: Exception) {
        if (result == null) result = e else result.addSuppressed(e)
    }
    if (result != null) {
        throw result
    }
}

val Throwable.readableMessage
    get() = localizedMessage.takeIf { !it.isNullOrBlank() } ?: javaClass.simpleName

/**
 * The file a share carries: ACTION_SEND keeps it in EXTRA_STREAM rather than in the data slot, and
 * the typed getter is the only one Android 13 left. The intent the platform hands us may hold a
 * file in either, so callers read this after the data slot has been tried.
 */
val Intent.streamUri: Uri?
    get() = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
        getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
    } else {
        @Suppress("DEPRECATION")
        getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
    }

fun broadcastReceiver(callback: (Context, Intent) -> Unit): BroadcastReceiver =
    object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) = callback(context, intent)
    }

fun Preference.remove() = parent!!.removePreference(this)

@JvmOverloads
fun DialogFragment.showAllowingStateLoss(fragmentManager: FragmentManager, tag: String? = null) {
    if (!fragmentManager.isStateSaved) show(fragmentManager, tag)
}

val app get() = SagerNet.application

val shortAnimTime by lazy {
    app.resources.getInteger(android.R.integer.config_shortAnimTime).toLong()
}

fun View.crossFadeFrom(other: View) {
    clearAnimation()
    other.clearAnimation()
    if (isVisible && other.isGone) return
    alpha = 0F
    visibility = View.VISIBLE
    animate().alpha(1F).duration = shortAnimTime
    other.animate().alpha(0F).setListener(object : AnimatorListenerAdapter() {
        override fun onAnimationEnd(animation: Animator) {
            other.visibility = View.GONE
        }
    }).duration = shortAnimTime
}


/**
 * The message host in three steps: the fragment's activity, the foreground activity recorded by
 * MessageStore, then that window's decor view; a detached or destroyed host never crashes requireActivity().
 */
fun Fragment.snackbar(textId: Int) = snackbar(getString(textId))

fun Fragment.snackbar(text: CharSequence): Snackbar {
    // 1. the fragment's activity
    (activity as? MainActivity)?.takeIf { it.window != null }?.let { host ->
        try {
            return host.snackbar(text)
        } catch (e: Exception) {
            Logs.w(e)
        }
    }
    // 2. the foreground activity recorded by MessageStore
    (MessageStore.getCurrentActivity() as? MainActivity)?.takeIf { it.window != null }
        ?.let { host ->
            try {
                return host.snackbar(text)
            } catch (e: Exception) {
                Logs.w(e)
            }
        }
    // 3. any activity's decor view (independent of MainActivity's layout)
    (activity ?: MessageStore.getCurrentActivity())?.window?.decorView
        ?.findViewById<View>(android.R.id.content)?.let { decorView ->
            try {
                return Snackbar.make(decorView, text, Snackbar.LENGTH_LONG)
            } catch (e: Exception) {
                Logs.w(e)
            }
        }
    // Last resort: a detached container shows nothing but never crashes;
    // background flows that must be seen use safeSnackbar (Toast fallback).
    return Snackbar.make(FrameLayout(app), text, Snackbar.LENGTH_LONG)
}

/** [snackbar] with a Toast fallback when no host is usable; never throws. */
fun Fragment.safeSnackbar(text: CharSequence) {
    val host = activity as? MainActivity ?: MessageStore.getCurrentActivity() as? MainActivity
    if (host != null && host.window != null) {
        try {
            host.snackbar(text).show()
            return
        } catch (e: Exception) {
            Logs.w(e)
        }
    }
    Toast.makeText(app, text, Toast.LENGTH_LONG).show()
}

fun Fragment.needReload() {
    if (DataStore.serviceState.started) {
        snackbar(getString(R.string.need_reload)).setAction(R.string.apply) {
            SagerNet.reloadService()
        }.show()
    }
}

fun ThemedActivity.needReload() {
    if (DataStore.serviceState.started) {
        snackbar(getString(R.string.need_reload)).setAction(R.string.apply) {
            SagerNet.reloadService()
        }.show()
    }
}

fun Fragment.needRestart() {
    snackbar(R.string.need_restart).setAction(R.string.apply) {
        triggerFullRestart(requireContext())
    }.show()
}

/**
 * Stops the service and rebirths the process. Returns false when the relaunch could not be
 * requested, in which case nothing is stopped or killed and the caller can keep the Apply
 * badge and report the failure.
 *
 * The request is made synchronously, while the caller still owns the foreground window: the
 * old version started the activity 500 ms later from an Application context after stopping
 * the service, where Android 10+ background-activity rules can refuse it. The unconditional
 * `killProcess` then closed the app with nothing to relaunch it (the reported crash).
 */
fun triggerFullRestart(ctx: Context): Boolean {
    val restart = Intent(ctx, io.flrone.flutter.FlroneActivity::class.java)
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
    val accepted = runCatching { ctx.startActivity(restart) }
        .onFailure {
            Logs.w("restart: could not start ${restart.component?.flattenToShortString()}: ${it.message}")
        }
        .isSuccess
    if (!accepted) return false
    runOnDefaultDispatcher {
        // Service + UI share one process, and there is no binder any more: ask the running service
        // to stop in place, then die; the task requested above lets the system reopen it.
        SagerNet.stopService()
        delay(500)
        // The request is in the activity manager by now; the short pause lets it read the task
        // before this process (the caller) disappears.
        android.os.SystemClock.sleep(150)
        android.os.Process.killProcess(android.os.Process.myPid())
    }
    return true
}

/**
 * Restarts the app into [next]: the new task is requested while this process still owns the
 * calling window, then the process is killed.
 *
 * The order is the whole point. ProcessPhoenix's `:phoenix` helper killed the main process
 * first and started the activity from a second process whose window had not appeared yet;
 * since Android 10 a process without a visible window may not start activities, so the
 * relaunch could be dropped and the app simply disappeared when a restart was applied. This
 * is the platform's own restart pattern (`Intent.makeRestartActivityTask` uses the same two
 * flags): request the task, give the activity manager a moment to record it, then die.
 */
fun restartInto(ctx: Context, next: Intent) {
    val restart = Intent(next).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
    runCatching { ctx.startActivity(restart) }
        .onFailure { Logs.w("restart: could not start ${next.component?.flattenToShortString()}: ${it.message}") }
    // The request is in the binder queue by now; the short pause lets the activity manager read
    // it before this process (the caller) disappears.
    android.os.SystemClock.sleep(150)
    android.os.Process.killProcess(android.os.Process.myPid())
}

fun Context.getColour(@ColorRes colorRes: Int): Int {
    return ContextCompat.getColor(this, colorRes)
}

fun Context.getColorAttr(@AttrRes resId: Int): Int {
    // Transparent when the attribute is missing or unresolvable, instead of crashing
    return try {
        val typedValue = TypedValue()
        if (theme.resolveAttribute(resId, typedValue, true)) {
            ContextCompat.getColor(this, typedValue.resourceId)
        } else 0
    } catch (e: Exception) {
        Logs.w(e)
        0
    }
}

const val isOss = BuildConfig.FLAVOR == "oss"

// Resumes once; later results are dropped (CancellableContinuation.tryResume is internal).
fun <T> CancellableContinuation<T>.completeWith(result: Result<T>) {
    if (!isActive) return
    try {
        resumeWith(result)
    } catch (ignored: IllegalStateException) {
    }
}
