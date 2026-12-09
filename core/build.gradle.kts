plugins {
    id("com.android.library")
    id("org.jetbrains.kotlin.android")
}

// The Go kernel is a plain c-shared library (buildScript/build-cshared.sh) and
// the per-ABI libthrone.so files are build outputs, not sources: they are copied
// into the build directory and nothing writes into this source tree any more.
// A source-tree copy was an undeclared input (an incremental build could not
// tell a stale .so from a fresh one), it dirtied `git status`-adjacent paths on
// every build, and it made the three 60-75 MB files impossible to cache.
val throneJniLibsDir = layout.buildDirectory.dir("generated/throneJniLibs")

// CachedCopyTask (buildSrc Helpers.kt) is Copy with the build cache enabled: the
// inputs are three content-addressed .so files, so a replay is always valid.
// Edition selected with -Pthrone.flavor / THRONE_FLAVOR (default full). The lite
// kernel is built separately into deployment/android-cshared-lite by
// buildScript/build-cshared.sh with THRONE_FLAVOR=lite.
val throneFlavor = project.throneFlavor()
val throneKernelDir = if (throneFlavor == "lite") "deployment/android-cshared-lite" else "deployment/android-cshared"

val copyNativeLibs by tasks.register<CachedCopyTask>("copyNativeLibs") {
    description = "Stages $throneKernelDir/<abi>/libthrone.so for packaging and the CMake link."
    from(rootProject.file(throneKernelDir)) {
        include("*/libthrone.so")
        // The full flavour links cronet (C++), whose operator delete/new are left
        // undefined in libthrone.so and resolved at load time by libc++_shared.so.
        // build-cshared.sh stages it beside the kernel; without carrying it here the
        // APK would omit it and dlopen would fail on _ZdlPv. lite stages no such file,
        // so the pattern simply matches nothing there.
        include("*/libc++_shared.so")
    }
    into(throneJniLibsDir)
}

android {
    namespace = "io.flrone.core"
    compileSdk = 35

    defaultConfig {
        minSdk = 21
        consumerProguardFiles("proguard-rules.pro")
        // The APK ships these three ABIs only; skip the x86 CMake build.
        ndk { abiFilters += listOf("arm64-v8a", "armeabi-v7a", "x86_64") }
        // CMake probes this .so for the throne_* ABI and links it. The path is the
        // copyNativeLibs output; CMakeLists.txt still falls back to ../jniLibs for
        // a direct `cmake` invocation. (AGP 8.13 exposes CMake arguments only as
        // per-dimension flags -- com.android.build.api.dsl.CmakeFlags.)
        externalNativeBuild {
            cmake {
                arguments("-DLIB_GOJNI_DIR=${throneJniLibsDir.get().asFile.invariantSeparatorsPath}")
            }
        }
    }

    buildTypes {
        release {
            isJniDebuggable = false
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }

    sourceSets {
        getByName("main") {
            // The staged copy, not src/main/jniLibs: the preBuild dependency below
            // guarantees the directory exists before AGP reads it.
            jniLibs.srcDirs(throneJniLibsDir)
        }
    }

    externalNativeBuild {
        cmake {
            path("src/main/cpp/CMakeLists.txt")
            version = "3.22.1"
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

dependencies {
    implementation("androidx.annotation:annotation-jvm:1.9.1")
}

// AGP's CMake configure step decides whether the shim links the kernel by
// probing LIB_GOJNI_DIR/<abi>/libthrone.so. That probe runs at configure/build
// time, before preBuild, so the staging must be ordered explicitly; otherwise a
// clean build would silently produce a libcore.so without the kernel bridge.
tasks.matching { it.name.startsWith("configureCMake") || it.name.startsWith("externalNativeBuild") }
    .configureEach { dependsOn(copyNativeLibs) }

afterEvaluate {
    tasks.named("preBuild") {
        dependsOn(copyNativeLibs)
    }
}
