import com.android.build.api.dsl.ApplicationExtension
import com.android.build.gradle.AbstractAppExtension
import com.android.build.gradle.internal.api.BaseVariantOutputImpl
import org.gradle.api.DefaultTask
import org.gradle.api.GradleException
import org.gradle.api.JavaVersion
import org.gradle.api.Project
import org.gradle.api.file.RegularFileProperty
import org.gradle.api.plugins.ExtensionAware
import org.gradle.api.tasks.CacheableTask
import org.gradle.api.tasks.Copy
import org.gradle.api.tasks.OutputFile
import org.gradle.api.tasks.TaskAction
import org.gradle.kotlin.dsl.getByName
import org.gradle.kotlin.dsl.register
import org.gradle.work.DisableCachingByDefault
import org.jetbrains.kotlin.gradle.dsl.JvmTarget
import org.jetbrains.kotlin.gradle.dsl.KotlinAndroidProjectExtension
import java.util.Base64
import java.util.Properties

private val Project.android get() = extensions.getByName<ApplicationExtension>("android")

/**
 * `Copy` with the build cache enabled. Gradle's Copy is not a `@CacheableTask`,
 * and the staged Go libraries (three content-addressed .so files, ~200 MB) are
 * exactly what a cache replay should skip.
 */
@CacheableTask
abstract class CachedCopyTask : Copy()

/**
 * Writes the release keystore from SIGNING_KEYSTORE_B64 at execution time.
 *
 * Deliberately untracked (see `doNotTrackState` at the registration site): the
 * input is a secret, so it may not reach the task history or the configuration
 * cache, and the output may not reach the build cache. The write costs a few
 * milliseconds, so "always run" is the right trade.
 */
@DisableCachingByDefault(because = "writes a secret from the environment; the output must never be cached")
abstract class WriteReleaseKeystore : DefaultTask() {
    @get:OutputFile
    abstract val outputFile: RegularFileProperty

    @TaskAction
    fun write() {
        val encoded = System.getenv("SIGNING_KEYSTORE_B64")?.trim().orEmpty()
        if (encoded.isEmpty()) {
            throw GradleException("SIGNING_KEYSTORE_B64 is not set: the release keystore cannot be written")
        }
        val file = outputFile.get().asFile
        file.parentFile.mkdirs()
        file.writeBytes(Base64.getMimeDecoder().decode(encoded))
    }
}

/** Read on every call: buildSrc statics live as long as the Gradle daemon, so a cache would keep old versions. */
fun Project.requireMetadata(): Properties = Properties().apply {
    rootProject.file("nb4a.properties").inputStream().use { load(it) }
}

/** A `-P<property>` Gradle property, else the [env] variable (CI), else null. */
private fun Project.buildOption(property: String, env: String): String? =
    providers.gradleProperty(property).orNull?.trim()?.takeIf { it.isNotEmpty() }
        ?: providers.environmentVariable(env).orNull?.trim()?.takeIf { it.isNotEmpty() }

/** `stable` (default) or `preview`: `-Pthrone.channel` / `THRONE_CHANNEL`. */
fun Project.buildChannel(): String {
    val channel = buildOption("throne.channel", "THRONE_CHANNEL") ?: "stable"
    if (channel != "stable" && channel != "preview") throw GradleException("throne.channel must be stable or preview, got $channel")
    return channel
}

/**
 * Build edition: `full` (default) or `lite`. `-Pthrone.flavor` / `THRONE_FLAVOR`.
 *
 * `lite` packages the kernel built without the optional protocol families
 * (QUIC/hysteria/tuic, WireGuard, OpenVPN, OpenConnect, naive) from
 * `deployment/android-cshared-lite`, so a fat full kernel is never shipped by
 * accident. `full` uses the existing `deployment/android-cshared`.
 */
fun Project.throneFlavor(): String {
    val flavor = buildOption("throne.flavor", "THRONE_FLAVOR") ?: "full"
    if (flavor != "full" && flavor != "lite") throw GradleException("throne.flavor must be full or lite, got $flavor")
    return flavor
}

/**
 * The last three digits of versionCode: 999 for a stable tag build, the commit count since the last stable tag for a
 * preview, 0 for a local build (`-Pthrone.build` / `THRONE_BUILD`).
 */
fun Project.buildNumber(): Int {
    val raw = buildOption("throne.build", "THRONE_BUILD") ?: return 0
    return raw.toIntOrNull()?.takeIf { it in 0..999 } ?: throw GradleException("throne.build must be 0..999, got $raw")
}

/** SHA-256 of the release signing certificate pinned by the in-app updater, "" = no pin (`UPDATE_SIGNER_SHA256`). */
fun Project.updateSignerPin(): String {
    val raw = buildOption("throne.updateSignerSha256", "UPDATE_SIGNER_SHA256") ?: return ""
    val hex = raw.replace(":", "").lowercase()
    if (!hex.matches(Regex("[0-9a-f]{64}"))) throw GradleException("UPDATE_SIGNER_SHA256 is not a SHA-256 hex digest")
    return hex
}

/**
 * Whether release builds run R8 + resource shrinking. The shipped oss/fdroid
 * release is minified: measured on arm64, minify takes the dex from 19.07 MiB
 * (4 dex files) to 4.42 MiB (1 dex) and the APK from 45.78 to 39.83 MiB — a
 * ~5.95 MiB / 12% saving. See docs/perf-host-audit.md.
 *
 * Default `true`, deliberately unchanged. Opt out with `-PthroneMinify=false`
 * for on-device stack traces; `throneMinify=true` is the explicit form of the
 * default. The legacy `nkmr_minify=0` env var is still honoured so existing
 * build scripts keep working.
 */
fun Project.releaseMinifyEnabled(): Boolean {
    val raw = (findProperty("throneMinify") as? String)?.trim()
        ?: (findProperty("throneMinify") as? Boolean)?.toString()
        ?: providers.environmentVariable("nkmr_minify").orNull?.trim()?.let {
            when (it) {
                "0" -> "false"
                "1" -> "true"
                else -> it
            }
        }
        ?: return true
    return when (raw.lowercase()) {
        "true" -> true
        "false" -> false
        else -> throw GradleException("throneMinify must be true or false, got $raw")
    }
}

fun Project.setupCommon() {
    val minify = releaseMinifyEnabled()
    android.apply {
        buildToolsVersion = "37.0.0"
        // The Flutter AAR declares minCompileSdk=36 and OkHttp 5.5 exposes API-37 TLS types.
        // Compile against 37; targetSdk 36 follows the Android 16 platform review.
        compileSdk = 37
        // This app has no C/C++ of its own, but every native library it ships arrives unstripped — including
        // Flutter's engine, whose debugging symbols are 327 MB of the 377 MB libflutter.so. Without an ndkVersion
        // the strip task cannot find llvm-strip and reports "Unable to strip the following libraries, packaging
        // them as they are", so all of that ships inside the APK.
        ndkVersion = "28.2.13676358"
        defaultConfig {
            minSdk = 24
            targetSdk = 36
        }
        buildTypes {
            getByName("release") {
                isMinifyEnabled = minify
                isShrinkResources = minify
            }
            getByName("debug") {
                applicationIdSuffix = "debug"
                isDebuggable = true
                isJniDebuggable = true
            }
        }
        compileOptions {
            sourceCompatibility = JavaVersion.VERSION_17
            targetCompatibility = JavaVersion.VERSION_17
        }
        (project.extensions.getByName("kotlin") as KotlinAndroidProjectExtension).compilerOptions {
            jvmTarget.set(JvmTarget.JVM_17)
        }
        lint {
            showAll = true
            checkAllWarnings = true
            checkReleaseBuilds = true
            warningsAsErrors = true
            textOutput = project.file("build/lint.txt")
            htmlOutput = project.file("build/lint.html")
        }
        packaging {
            resources.excludes.addAll(
                listOf(
                    "**/*.kotlin_*",
                    "/META-INF/*.version",
                    "/META-INF/native/**",
                    "/META-INF/native-image/**",
                    "/META-INF/INDEX.LIST",
                    "DebugProbesKt.bin",
                    "com/**",
                    "org/**",
                    "**/*.java",
                    "**/*.proto",
                    "okhttp3/**"
                )
            )
        }
    }
}

/**
 * Release signing from the environment (CI secrets): SIGNING_KEYSTORE_B64 (base64 keystore), SIGNING_STORE_PASSWORD,
 * SIGNING_KEY_ALIAS, SIGNING_KEY_PASSWORD (defaults to the store password). Without them release builds stay unsigned;
 * debug builds always use the SDK debug key.
 *
 * The keystore is written by the writeReleaseKeystore TASK, not as a configuration side effect. Under the configuration
 * cache a replay skips the configuration phase, so a side effect there runs once and never again: a cached run after
 * `rm -rf build/signing` would sign with a missing keystore. That is why every signed invocation used to pass
 * --no-configuration-cache; with the task in place the signed path caches like every other build.
 */
fun Project.setupAppCommon() {
    setupCommon()

    val keystoreB64 = providers.environmentVariable("SIGNING_KEYSTORE_B64").orNull?.trim()
    if (keystoreB64.isNullOrEmpty()) return
    fun requireEnv(name: String) = providers.environmentVariable(name).orNull?.takeIf { it.isNotEmpty() }
        ?: throw GradleException("SIGNING_KEYSTORE_B64 is set but $name is missing")
    val storePass = requireEnv("SIGNING_STORE_PASSWORD")
    val alias = requireEnv("SIGNING_KEY_ALIAS")
    val keyPass = providers.environmentVariable("SIGNING_KEY_PASSWORD").orNull?.takeIf { it.isNotEmpty() } ?: storePass
    val keystoreFile = layout.buildDirectory.file("signing/release.keystore")

    val writeKeystore = tasks.register<WriteReleaseKeystore>("writeReleaseKeystore") {
        description = "Writes build/signing/release.keystore from SIGNING_KEYSTORE_B64."
        outputFile.set(keystoreFile)
        doNotTrackState("the keystore is a secret: untracked state keeps it out of the task history and the build cache")
    }

    android.apply {
        val release = signingConfigs.create("release").apply {
            storeFile = keystoreFile.get().asFile
            storePassword = storePass
            keyAlias = alias
            keyPassword = keyPass
            // minSdk 24 needs neither v1 (JAR) nor v4 (adb incremental); v3 is
            // what allows a future signing-key rotation via an apksigner lineage.
            enableV1Signing = false
            enableV2Signing = true
            enableV3Signing = true
            enableV4Signing = false
        }
        buildTypes.getByName("release").signingConfig = release
    }

    // Only the release packaging path reads the keystore; debug variants and the
    // JVM tests must not wait for it. Matching by name covers the ABI-split package
    // tasks (packageOssRelease), AGP's signing validation and the bundle path.
    tasks.matching { task ->
        task.name.endsWith("Release") && (
            task.name.startsWith("package") ||
                task.name.startsWith("bundle") ||
                task.name.startsWith("validateSigning")
            )
    }.configureEach {
        dependsOn(writeKeystore)
    }
}

fun Project.setupApp() {
    val metadata = requireMetadata()
    val pkgName = metadata.getProperty("PACKAGE_NAME")
    val baseVersion = metadata.getProperty("VERSION_NAME")
    val versionIndex = metadata.getProperty("VERSION_CODE").toInt()
    val coreRef = metadata.getProperty("THRONE_CORE_REF")
    val preview = buildChannel() == "preview"
    val build = buildNumber()
    android.apply {
        defaultConfig {
            applicationId = pkgName
            versionCode = versionIndex * 1000 + build
            versionName = if (preview) "$baseVersion-pre.$build" else baseVersion
            buildConfigField("String", "THRONE_CORE_REF", "\"$coreRef\"")
            buildConfigField("boolean", "PREVIEW", preview.toString())
            buildConfigField("String", "UPDATE_SIGNER_SHA256", "\"${updateSignerPin()}\"")
        }
    }
    setupAppCommon()

    android.apply {
        buildTypes {
            getByName("release") {
                proguardFiles(
                    getDefaultProguardFile("proguard-android-optimize.txt"),
                    file("proguard-rules.pro")
                )
            }
        }

        // ThroneCore is built for android/arm64, android/arm and android/amd64
        // only. Both channels default to arm64-v8a alone (the same set
        // release_assets.py expects); THRONE_ABIS/-Pthrone.abis can select any
        // subset of the three.
        val splitAbis = buildOption("throne.abis", "THRONE_ABIS")
            ?.split(',')
            ?.map(String::trim)
            ?.filter(String::isNotEmpty)
            ?: listOf("arm64-v8a")
        val supportedAbis = setOf("armeabi-v7a", "arm64-v8a", "x86_64")
        if (splitAbis.isEmpty() || !supportedAbis.containsAll(splitAbis)) {
            throw GradleException("unsupported ABI list: $splitAbis (choose from $supportedAbis)")
        }
        splits.abi {
            reset()
            isEnable = true
            isUniversalApk = false
            splitAbis.forEach { include(it) }
        }

        flavorDimensions += "vendor"
        productFlavors {
            create("oss") {
                buildConfigField("boolean", "IN_APP_UPDATER", "true")
            }
            create("fdroid") {
                buildConfigField("boolean", "IN_APP_UPDATER", "false")
            }
        }

        // Flrone-<versionName>[-<flavor>]-<abi>[-<buildType>][-unsigned].apk; oss release = Flrone-<versionName>-<abi>.apk.
        // applicationVariants only exists on the internal DSL type (the public
        // ApplicationExtension has no variant collection), so keep the cast; the
        // runtime object is always BaseAppModuleExtension.
        @Suppress("DEPRECATION")
        (this as? AbstractAppExtension)?.apply {
            applicationVariants.all {
                val variant = this
                outputs.all {
                    this as BaseVariantOutputImpl
                    val editionSuffix = if (project.throneFlavor() == "lite") "-lite" else ""
                    outputFileName = "Flrone-${variant.versionName}$editionSuffix" + outputFileName.removePrefix(project.name)
                        .replace("-release", "")
                        .replace("-oss", "")
                }
            }
        }

        // Convenience aliases kept for existing scripts: all three depend on the
        // single aggregate assembleFdroidRelease, so they build whatever the ABI
        // split list allows instead of filtering one ABI. Pick the ABI with
        // THRONE_ABIS/-Pthrone.abis, not with the task name.
        for (abi in listOf("Arm64", "Arm", "X64")) {
            tasks.register("assemble" + abi + "FdroidRelease") {
                dependsOn("assembleFdroidRelease")
            }
        }
    }
}