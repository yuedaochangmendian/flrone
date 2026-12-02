#include "jni_helper.h"

#include <cstdlib>
#include <malloc.h>
#include <cstring>

static JavaVM *global_vm;

static jclass c_string;
static jmethodID m_new_string;
static jmethodID m_get_bytes;

bool initialize_jni(JavaVM *vm, JNIEnv *env) {
    global_vm = vm;

    c_string = reinterpret_cast<jclass>(new_global(find_class("java/lang/String")));
    if (c_string == nullptr) {
        // A failed lookup used to crash later on NewObject(null); report the
        // failure so JNI_OnLoad can refuse to load the library (CORE-09).
        if (env->ExceptionCheck() == JNI_TRUE) env->ExceptionClear();
        return false;
    }
    m_new_string = find_method(c_string, "<init>", "([B)V");
    m_get_bytes = find_method(c_string, "getBytes", "()[B");
    if (m_new_string == nullptr || m_get_bytes == nullptr) {
        if (env->ExceptionCheck() == JNI_TRUE) env->ExceptionClear();
        return false;
    }
    return true;
}

JavaVM *global_java_vm() {
    return global_vm;
}

char *jni_get_string(JNIEnv *env, jstring str) {
    if (str == nullptr || m_get_bytes == nullptr) {
        return strdup("");
    }
    const auto array = reinterpret_cast<jbyteArray>(env->CallObjectMethod(str, m_get_bytes));
    if (array == nullptr) {
        return strdup("");
    }
    const int length = env->GetArrayLength(array);
    const auto content = static_cast<char *>(malloc(length + 1));
    if (content == nullptr) {
        // The local reference outlives the failed malloc: without this it stayed in the frame's
        // local table until the native call returned, and callbacks that convert many strings
        // (package lists, interfaces) hit the 512-entry limit and threw.
        env->DeleteLocalRef(array);
        return strdup("");
    }
    env->GetByteArrayRegion(array, 0, length, reinterpret_cast<jbyte *>(content));
    content[length] = 0;
    env->DeleteLocalRef(array);
    return content;
}

jstring jni_new_string(JNIEnv *env, const char *str) {
    if (str == nullptr || c_string == nullptr || m_new_string == nullptr) {
        return env->NewStringUTF("");
    }
    const auto length = static_cast<int>(strlen(str));
    const auto array = env->NewByteArray(length);
    if (array == nullptr) {
        return env->NewStringUTF("");
    }
    env->SetByteArrayRegion(array, 0, length, reinterpret_cast<const jbyte *>(str));
    const auto result = reinterpret_cast<jstring>(env->NewObject(c_string, m_new_string, array));
    // NewObject copied the bytes into the new String, so the scratch array's reference is done.
    env->DeleteLocalRef(array);
    return result;
}

int jni_catch_exception(JNIEnv *env) {
    const int result = env->ExceptionCheck();
    if (result) {
        env->ExceptionDescribe();
        env->ExceptionClear();
    }
    return result;
}

bool jni_attach_thread(scoped_jni *jni) {
    jni->env = nullptr;
    jni->require_release = 0;
    if (global_vm == nullptr) return false;
    jint result = global_vm->GetEnv(reinterpret_cast<void **>(&jni->env), JNI_VERSION_1_6);
    if (result == JNI_OK && jni->env != nullptr) return true;
    if (result != JNI_EDETACHED) return false;
#ifdef __ANDROID__
    result = global_vm->AttachCurrentThread(&jni->env, nullptr);
#else
    result = global_vm->AttachCurrentThread(reinterpret_cast<void **>(&jni->env), nullptr);
#endif
    if (result != JNI_OK || jni->env == nullptr) {
        // A failed attach used to leave env null and crash on the first use;
        // the caller must treat this as "callback not deliverable" (CORE-09).
        jni->env = nullptr;
        jni->require_release = 0;
        return false;
    }
    jni->require_release = 1;
    return true;
}

void jni_detach_thread(const scoped_jni *jni) {
    if (jni->require_release) {
        global_vm->DetachCurrentThread();
    }
}

void release_string(char **str) {
    if (str != nullptr && *str != nullptr) {
        free(*str);
        *str = nullptr;
    }
}
