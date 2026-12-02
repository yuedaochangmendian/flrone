// The JNI shim for the self-owned kernel bridge (bettbox android/core shape).
//
// JNI_OnLoad fills throne_callbacks_t with thunks that reach Kotlin: the tun
// token handed to throne_start_tun is a TunInterface global ref (protect /
// resolverProcess); everything else goes to the CorePlatform registered through
// Core.setPlatform. The Kotlin->Go direction (startTun, interface-monitor
// reports) calls the throne_* C ABI exported by the Go shared library directly.

#ifdef LIBCORE
#include <jni.h>
#include <android/log.h>
#include <cerrno>
#include <cstring>
#include <cstdlib>
#include <mutex>
#include <string>
#include "jni_helper.h"
#include "bridge_symbols.h"

static jobject g_platform;   // CorePlatform global ref
static jmethodID m_platform_request;
static jmethodID m_tun_protect;
static jmethodID m_tun_resolver;
// setPlatform replaces the global ref while Go-owned callback threads read it;
// without this mutex del_global could race a concurrent platformRequest.
static std::mutex g_platform_mu;

// --- tun-scoped thunks (the TunInterface token) -----------------------------

static void cb_protect(void *tun, int32_t fd) {
    if (tun == nullptr) return;
    ATTACH_JNI();
    if (!_jni_attached) return;
    env->CallVoidMethod(static_cast<jobject>(tun), m_tun_protect, fd);
    jni_catch_exception(env);
}

static const char *cb_resolver_process(void *tun, int32_t protocol,
                                       const char *source, const char *target,
                                       int32_t uid) {
    if (tun == nullptr) return strdup("");
    ATTACH_JNI();
    if (!_jni_attached) return strdup("");
    if (env->PushLocalFrame(8) < 0) return strdup("");
    const auto src_str = new_string(source != nullptr ? source : "");
    const auto dst_str = new_string(target != nullptr ? target : "");
    const auto result = reinterpret_cast<jstring>(env->CallObjectMethod(
        static_cast<jobject>(tun), m_tun_resolver, protocol, src_str, dst_str, uid));
    jni_catch_exception(env);
    const auto out = get_string(result);
    env->PopLocalFrame(nullptr);
    return out;
}

static void cb_release_object(void *obj) {
    if (obj == nullptr) return;
    ATTACH_JNI();
    if (!_jni_attached) return;
    del_global(static_cast<jobject>(obj));
}

// --- platform-wide thunk (the CorePlatform singleton) -----------------------

// The single JSON duty facade: Kotlin takes (method, payload JSON) and returns
// a JSON string on the Go-owned thread; the Go caller frees it via goStr. Keep
// the result's local ref deleted: this runs on attached Go threads whose local
// table lives for the whole thread.
static const char *cb_platform_request(const char *method, const char *payload_json) {
    // Take a short snapshot of the global ref; the lock must NOT span the
    // CallObjectMethodA below — DNS, logging and notifications run concurrently
    // on Go-owned threads and serialising them here would stall the kernel.
    // The ref is never deleted (see setPlatform), so it stays valid for the
    // whole call even if a re-registration lands concurrently.
    jobject platform;
    {
        const std::lock_guard<std::mutex> guard(g_platform_mu);
        platform = g_platform;
    }
    // With no platform registered there is nothing to answer: return the empty
    // reply the Go side already treats as "duty absent" and make the miss
    // diagnosable in the device log instead of silently pretending success.
    if (platform == nullptr) {
        __android_log_print(ANDROID_LOG_WARN, "ThroneCore",
                            "platform_request(%s) with no registered platform",
                            method != nullptr ? method : "");
        return strdup("");
    }
    ATTACH_JNI();
    if (!_jni_attached) return strdup("");
    if (env->PushLocalFrame(4) < 0) return strdup("");
    jvalue args[2];
    args[0].l = new_string(method != nullptr ? method : "");
    args[1].l = new_string(payload_json != nullptr ? payload_json : "{}");
    const auto result = reinterpret_cast<jstring>(env->CallObjectMethodA(
        platform, m_platform_request, args));
    jni_catch_exception(env);
    const auto out = get_string(result);
    if (result != nullptr) env->DeleteLocalRef(result);
    env->PopLocalFrame(nullptr);
    return out;
}

// --- Kotlin -> Go ------------------------------------------------------------

extern "C"
JNIEXPORT void JNICALL
Java_io_flrone_core_Core_startTun(JNIEnv *env, jobject, const jint fd, jobject tun) {
    const auto token = new_global(tun);
    throne_start_tun(fd, token);
}

extern "C"
JNIEXPORT void JNICALL
Java_io_flrone_core_Core_stopTun(JNIEnv *) {
    throne_stop_tun();
}

extern "C"
JNIEXPORT void JNICALL
Java_io_flrone_core_Core_setPlatform(JNIEnv *env, jobject, jobject platform) {
    const std::lock_guard<std::mutex> guard(g_platform_mu);
    // Publish the new ref under the lock but keep the old one: a concurrent
    // platformRequest may still be using it, and deleting a JNI global ref
    // under an in-flight call is a use-after-free. setPlatform is registered
    // once at Application.onCreate, so retaining at most one orphan ref is
    // harmless and avoids serialising all platform duties behind this lock.
    g_platform = new_global(platform);
}

extern "C"
JNIEXPORT void JNICALL
Java_io_flrone_core_Core_updateDefaultInterface(JNIEnv *env, jobject,
                                                     const jlong listener,
                                                     jstring name, const jint index,
                                                     const jboolean is_expensive,
                                                     const jboolean is_constrained) {
    scoped_string n = get_string(name);
    throne_InterfaceUpdateListener_updateDefaultInterface(
        listener, n, index, is_expensive ? 1 : 0, is_constrained ? 1 : 0);
}

extern "C"
JNIEXPORT jstring JNICALL
Java_io_flrone_core_Core_tunSpecJson(JNIEnv *env, jobject, const jlong handle) {
    const auto json = throne_TunOptions_toJSON(handle);
    const char *text = json != nullptr ? json : "";
    if (text[0] == '\0') {
        // An empty spec used to surface only as a JSONException in VpnService,
        // which hid whether the handle was unknown or the marshaling panicked.
        const auto last = throne_last_error();
        __android_log_print(ANDROID_LOG_WARN, "ThroneTun",
                            "tunSpecJson(handle=%lld) is empty; last_error=%s",
                            static_cast<long long>(handle),
                            last != nullptr ? last : "(none)");
        if (last != nullptr) throne_free(const_cast<char *>(last));
    }
    const auto out = env->NewStringUTF(text);
    if (json != nullptr) throne_free(const_cast<char *>(json));
    return out;
}

extern "C"
JNIEXPORT jstring JNICALL
Java_io_flrone_core_Core_runAction(JNIEnv *env, jobject, jstring action) {
    scoped_string input = get_string(action);
    const auto result = throne_run_action(input);
    const auto out = env->NewStringUTF(result != nullptr ? result : "");
    if (result != nullptr) throne_free(const_cast<char *>(result));
    return out;
}

extern "C"
JNIEXPORT jstring JNICALL
Java_io_flrone_core_Core_hostCall(JNIEnv *env, jobject, jstring request) {
    scoped_string input = get_string(request);
    const auto result = throne_host_call(input);
    const auto out = env->NewStringUTF(result != nullptr ? result : "");
    if (result != nullptr) throne_free(const_cast<char *>(result));
    return out;
}

extern "C"
JNIEXPORT void JNICALL
Java_io_flrone_core_Core_exchangeSuccess(JNIEnv *env, jobject, const jlong handle, jstring result) {
    scoped_string r = get_string(result);
    throne_ExchangeContext_success(handle, r);
}

extern "C"
JNIEXPORT void JNICALL
Java_io_flrone_core_Core_exchangeRawSuccess(JNIEnv *env, jobject, const jlong handle, jbyteArray result) {
    const jsize len = result != nullptr ? env->GetArrayLength(result) : 0;
    jbyte *bytes = nullptr;
    if (len > 0) {
        bytes = env->GetByteArrayElements(result, nullptr);
        if (bytes == nullptr) {
            // GetByteArrayElements failed (OOM): handing a null pointer with a
            // non-zero length to the Go side makes C.GoBytes memmove from nil
            // and aborts the process. Turn the crossing into an errno failure
            // instead, so the local-DNS transport answers "retry later" the
            // same way it does for any other resolver error.
            if (env->ExceptionCheck() == JNI_TRUE) env->ExceptionClear();
            throne_ExchangeContext_errnoCode(handle, ENOMEM);
            return;
        }
    }
    throne_ExchangeContext_rawSuccess(handle, reinterpret_cast<uint8_t *>(bytes), len);
    if (bytes != nullptr) env->ReleaseByteArrayElements(result, bytes, JNI_ABORT);
}

extern "C"
JNIEXPORT void JNICALL
Java_io_flrone_core_Core_exchangeErrorCode(JNIEnv *, jobject, const jlong handle, const jint code) {
    throne_ExchangeContext_errorCode(handle, code);
}

extern "C"
JNIEXPORT void JNICALL
Java_io_flrone_core_Core_exchangeErrnoCode(JNIEnv *, jobject, const jlong handle, const jint code) {
    throne_ExchangeContext_errnoCode(handle, code);
}

extern "C"
JNIEXPORT void JNICALL
Java_io_flrone_core_Core_exchangeOnCancel(JNIEnv *, jobject, const jlong handle) {
    throne_ExchangeContext_onCancel(handle);
}

// --- native core startup (the Kotlin cold-start path) ------------------------
//
// A minimal native launch of the kernel that bypasses the Dart FFI driver: one
// JNI call chains StartOptions -> setCoreConfig -> newInstance -> start. No
// FlutterEngine, no UI, no service engine involvement — the caller owns the
// returned instance handle and must eventually close it via
// Core.closeInstance (or adopt it from Dart in a later phase). On failure the
// C++ side returns 0 and the reason stays readable through Core.lastError()
// (the start-failure buffer above, then throne_last_error + throne_free). The
// options handle is released on every path; on success the instance handle is
// NOT released — that would drop the kernel from the Go handle table — core
// ownership transfers to the caller.

// --- start-failure error buffer (CORE-01) ------------------------------------
//
// The Go error channel is read-once: this shim must read it to detect a failed
// Start, and throne_Instance_close (called below to drop the failed instance)
// clears it again at its entry. Kotlin's Core.lastError() therefore always saw
// "" for a failed Start and every cold-start failure surfaced as the generic
// StartFailed reason with no detail. The buffer gives the failing crossing its
// text back: cleared at startInstance entry, filled only on failure, and
// drained (read-once) by nativeLastError before the live channel is polled.

static std::mutex g_start_error_mu;
static std::string g_start_error;

static void clear_start_error() {
    const std::lock_guard<std::mutex> guard(g_start_error_mu);
    g_start_error.clear();
}

static void set_start_error(const char *text) {
    if (text == nullptr) return;
    const std::lock_guard<std::mutex> guard(g_start_error_mu);
    g_start_error.assign(text);
}

static std::string take_start_error() {
    const std::lock_guard<std::mutex> guard(g_start_error_mu);
    std::string out;
    out.swap(g_start_error);
    return out;
}

extern "C"
JNIEXPORT jlong JNICALL
Java_io_flrone_core_Core_startInstance(JNIEnv *env, jobject, jstring core_config) {
    // Each startInstance crossing owns the buffer slot: a fresh start must not
    // surface a previous failure's text.
    clear_start_error();
    scoped_string config = get_string(core_config);
    const auto options = throne_StartOptions_new();
    if (options == 0) {
        return 0;
    }
    throne_StartOptions_setCoreConfig(options, config);
    const auto instance = throne_Mobile_newInstance(options);
    // The options handle is Kotlin-owned scaffolding; drop it either way.
    throne_handle_release(options);
    if (instance == 0) {
        // newInstance failed: the error is on the typed channel (clearErr was
        // called on the newInstance crossing), leave it for Core.lastError().
        return 0;
    }
    throne_Instance_start(instance);
    const auto last = throne_last_error();
    const bool start_failed = last != nullptr && last[0] != '\0';
    if (start_failed) {
        // The channel text was consumed above and the close below clears it
        // again: buffer it so Kotlin's lastError() can still read the reason.
        set_start_error(last);
    }
    if (last != nullptr) throne_free(const_cast<char *>(last));
    if (start_failed) {
        // A failed Start closes the box on the Go side; drop the instance so no
        // orphan handle lingers.
        throne_Instance_close(instance);
        return 0;
    }
    // Core ownership: the handle belongs to the caller from here on (Dart may
    // adopt it through the FFI wrappers in a later phase).
    return instance;
}

extern "C"
JNIEXPORT void JNICALL
Java_io_flrone_core_Core_closeInstance(JNIEnv *, jobject, const jlong handle) {
    if (handle == 0) return;
    // throne_Instance_close releases the handle in the Go table itself
    // (bridge_calls.go); releasing it again here would be a double drop.
    throne_Instance_close(handle);
}

extern "C"
JNIEXPORT jboolean JNICALL
Java_io_flrone_core_Core_instanceAlive(JNIEnv *, jobject, const jlong handle) {
    if (handle == 0) return JNI_FALSE;
    return throne_Instance_alive(handle) != 0 ? JNI_TRUE : JNI_FALSE;
}

extern "C"
JNIEXPORT jstring JNICALL
Java_io_flrone_core_Core_instanceStatus(JNIEnv *env, jobject, const jlong handle) {
    if (handle == 0) return env->NewStringUTF("");
    const auto json = throne_status_snapshot(handle);
    const auto out = env->NewStringUTF(json != nullptr ? json : "");
    if (json != nullptr) throne_free(const_cast<char *>(json));
    return out;
}

extern "C"
JNIEXPORT jstring JNICALL
Java_io_flrone_core_Core_nativeLastError(JNIEnv *env, jobject) {
    // A failed startInstance buffered its reason (the channel was consumed to
    // detect the failure and the instance close cleared it again); drain that
    // buffer first so the reason reaches Kotlin's Core.lastError().
    const auto buffered = take_start_error();
    if (!buffered.empty()) {
        return env->NewStringUTF(buffered.c_str());
    }
    const auto last = throne_last_error();
    const auto out = env->NewStringUTF(last != nullptr ? last : "");
    if (last != nullptr) throne_free(const_cast<char *>(last));
    return out;
}

// --- registration ------------------------------------------------------------

extern "C"
JNIEXPORT jint JNICALL
JNI_OnLoad(JavaVM *vm, void *) {
    JNIEnv *env = nullptr;
    if (vm->GetEnv(reinterpret_cast<void **>(&env), JNI_VERSION_1_6) != JNI_OK) {
        return JNI_ERR;
    }

    if (!initialize_jni(vm, env)) {
        return JNI_ERR;
    }

    const auto c_tun = find_class("io/flrone/core/TunInterface");
    const auto c_platform = find_class("io/flrone/core/CorePlatform");
    if (c_tun == nullptr || c_platform == nullptr) {
        // A class lookup failure (proguard/renaming, classloader change) used
        // to crash on GetMethodID(null) further down; fail the load instead so
        // the kernel is simply unavailable and diagnosable.
        if (env->ExceptionCheck() == JNI_TRUE) env->ExceptionClear();
        return JNI_ERR;
    }
    m_tun_protect = find_method(c_tun, "protect", "(I)V");
    m_tun_resolver = find_method(c_tun, "resolverProcess",
                                 "(ILjava/lang/String;Ljava/lang/String;I)Ljava/lang/String;");
    m_platform_request = find_method(c_platform, "platformRequest",
                                     "(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;");
    if (m_tun_protect == nullptr || m_tun_resolver == nullptr || m_platform_request == nullptr) {
        if (env->ExceptionCheck() == JNI_TRUE) env->ExceptionClear();
        return JNI_ERR;
    }

    throne_callbacks_t table{};
    table.protect = cb_protect;
    table.resolver_process = cb_resolver_process;
    table.release_object = cb_release_object;
    table.platform_request = cb_platform_request;
    throne_register_callbacks(&table);
    return JNI_VERSION_1_6;
}
#endif

// --- native heap purge (the platform_request "purge_memory" duty) -----------
//
// The Go runtime owns its own heap, but the process's C allocator (bionic)
// holds the ART/native side of the split. After the kernel's idle GC ran, the
// forceGc action asks for this hint so freed pages actually go back to the OS.
//
// The export lives OUTSIDE the LIBCORE block on purpose: the no-ABI shim build
// still has to answer the JNI symbol, and on a non-Android toolchain (unit
// tests, JVM) the Kotlin side treats an absent library as "nothing purged"
// instead of failing. Under bionic the hint is mallopt(M_PURGE); M_PURGE_ALL
// is used only where the toolchain's headers declare it.

#include <jni.h>
#if defined(__ANDROID__)
#include <dlfcn.h>
// Older NDK/bionic headers do not expose mallopt; resolve it at runtime and
// keep bionic's parameter value as a fallback (the value is stable).
#ifndef M_PURGE
#define M_PURGE (-101)
#endif

extern "C"
JNIEXPORT jboolean JNICALL
Java_io_flrone_core_CoreHost_nativePurgeMemory(JNIEnv *, jobject) {
    using MalloptFn = int (*)(int, int);
    static const auto mallopt_fn =
        reinterpret_cast<MalloptFn>(dlsym(RTLD_DEFAULT, "mallopt"));
    if (mallopt_fn == nullptr) {
        return JNI_FALSE;
    }
    return mallopt_fn(M_PURGE, 0) == 1 ? JNI_TRUE : JNI_FALSE;
}
#else
extern "C"
JNIEXPORT jboolean JNICALL
Java_io_flrone_core_CoreHost_nativePurgeMemory(JNIEnv *, jobject) {
    return JNI_FALSE;
}
#endif
