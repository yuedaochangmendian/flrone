@file:Suppress("UnstableApiUsage")

plugins {
    id("com.android.application")
    id("kotlin-android")
    id("kotlin-parcelize")
    id("jacoco")
}

setupApp()

// JaCoCo for the JVM unit tests. The Gradle plugin attaches the agent to every
// Test task; the report below is pinned to the ossDebug unit-test task (CI's
// Kotlin gate) and emits both XML (for a machine reader) and HTML (for humans)
// under app/build/reports/jacoco/. See AGENTS.md "构建与测试" for the floors.
jacoco {
    toolVersion = "0.8.13"
}

// AGP writes compiled classes to two variant directories (Java/Kotlin); R,
// BuildConfig and databinding are generated glue, not app logic we can move by
// writing a test, so they stay out of both the denominator and the floor.
val appClassFiles = files(
    layout.buildDirectory.dir("intermediates/javac/ossDebug/classes"),
    layout.buildDirectory.dir("tmp/kotlin-classes/ossDebug")
).asFileTree.matching {
    include("io/flrone/**", "io/nekohasekai/sagernet/**")
    exclude("**/R.class", "**/R$*.class", "**/BuildConfig.*", "**/databinding/**")
}

afterEvaluate {
    val ossDebugUnitTest = tasks.named<org.gradle.api.tasks.testing.Test>("testOssDebugUnitTest")
    // AGP 8.x routes the Jacoco agent's output to build/jacoco/<task>.exec; the
    // default `executionData(task)` points at Test's `binaryResultsDirectory`,
    // which is a directory of result binaries, not JaCoCo data.
    val execData = layout.buildDirectory.file("jacoco/testOssDebugUnitTest.exec")
    tasks.register<org.gradle.testing.jacoco.tasks.JacocoReport>("jacocoTestReport") {
        group = "verification"
        description = "JaCoCo XML + HTML coverage for testOssDebugUnitTest (app classes only)."
        dependsOn(ossDebugUnitTest)
        executionData(execData)
        classDirectories.from(appClassFiles)
        sourceDirectories.from(files("src/main/java", "src/main/kotlin"))
        reports {
            xml.required.set(true)
            html.required.set(true)
            csv.required.set(false)
            xml.outputLocation.set(layout.buildDirectory.file("reports/jacoco/jacocoTestReport/jacocoTestReport.xml"))
            html.outputLocation.set(layout.buildDirectory.dir("reports/jacoco/jacocoTestReport/html"))
        }
    }

    // Separate verification task (JacocoReport itself has no violationRules in
    // the Gradle API). Ratchet, not a target: measured 2026-11-29 on this branch
    // was 21.94% line coverage overall (3,754/17,108) and 27.16% for io.flrone
    // (1,590/5,855). 18% leaves headroom but fails if the test task stops
    // instrumenting or coverage collapses.
    tasks.register<org.gradle.testing.jacoco.tasks.JacocoCoverageVerification>("jacocoTestCoverageVerification") {
        group = "verification"
        description = "Fail when ossDebug unit-test line coverage drops below 18%."
        dependsOn(ossDebugUnitTest)
        executionData(execData)
        classDirectories.from(appClassFiles)
        violationRules {
            rule {
                element = "BUNDLE"
                limit {
                    counter = "LINE"
                    value = "COVEREDRATIO"
                    minimum = "0.18".toBigDecimal()
                }
            }
        }
    }
}

val generatedLicenseAssets = layout.buildDirectory.dir("generated/assets/rootLicense")
val generateRootLicenseAsset by tasks.registering(Copy::class) {
    from(rootProject.layout.projectDirectory.file("LICENSE"))
    into(generatedLicenseAssets)
}

android {
    lint {
        // Historical findings are frozen in app/lint-baseline.xml; the baseline may only shrink.
        // Any new or reintroduced error fails lintOssDebug (and the nightly/release CI gate).
        baseline = file("lint-baseline.xml")
    }
    compileOptions {
        isCoreLibraryDesugaringEnabled = true
    }
    bundle {
        language {
            enableSplit = false
        }
    }
    buildFeatures {
        buildConfig = true
        viewBinding = true
        aidl = true
    }
    namespace = "io.nekohasekai.sagernet"
    packaging {
        jniLibs {
            // Legacy packaging keeps the .so files deflated in the APK and extracts them
            // at install time. `useLegacyPackaging = false` was tried in 3.2.4 and reverted:
            // it forces every library to be STORED uncompressed (libthrone.so alone is
            // 82 MB), which doubled the download to 120 MB per ABI for a disk saving that
            // the extracted copy mostly paid back anyway. This app updates in-app over
            // mobile networks — the download is the scarcer resource.
            useLegacyPackaging = true
            // Flutter's *debug* engine ships the Vulkan validation layer: 237 MB uncompressed, ~65 MB inside the APK,
            // second only to libflutter.so itself. It exists purely for graphics debugging and is absent from the
            // release engine jar (verified: 0 VkLayer entries there), so nothing can depend on it at runtime.
            excludes += setOf("**/libVkLayer_khronos_validation.so")
        }
    }
    androidResources {
        generateLocaleConfig = true
    }
    sourceSets.named("main") {
        assets.srcDir(generatedLicenseAssets)
    }
}

tasks.matching { it.name == "preBuild" }.configureEach {
    dependsOn(generateRootLicenseAsset)
}

dependencies {

    implementation(project(":model"))

    // The self-owned kernel JNI shim (libcore.so + TunInterface/CorePlatform).
    implementation(project(":core"))

    // B-box's own interface, built by `flutter build aar` into flutter/build/host/outputs/repo.
    // Every variant links the release AAR, not just release builds. The debug one ships the JIT engine plus Dart as
    // interpreted kernel, which costs ~150 MB of APK and buys hot reload — something this host never exercises,
    // because the Dart lives in the Flutter module and is developed there on its own.
    implementation("io.flrone.ui:flutter_release:1.0")

    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.11.0")
    implementation("androidx.core:core-ktx:1.9.0")
    implementation("androidx.recyclerview:recyclerview:1.3.0")
    implementation("androidx.activity:activity-ktx:1.10.1")
    implementation("androidx.fragment:fragment-ktx:1.5.6")
    implementation("androidx.browser:browser:1.5.0")
    implementation("androidx.preference:preference-ktx:1.2.0")
    implementation("androidx.appcompat:appcompat:1.6.1")
    implementation("androidx.work:work-runtime-ktx:2.8.1")
    implementation("androidx.work:work-multiprocess:2.8.1")

    implementation("com.google.android.material:material:1.8.0")
    implementation("com.google.code.gson:gson:2.15.0")

    implementation("com.github.jenly1314:zxing-lite:3.5.0")
    // 0.24.x compiles with the host's Kotlin 2.4 toolchain and no longer needs a stdlib exclusion.
    implementation("io.github.rosemoe:editor:0.24.7")

    implementation("com.squareup.okhttp3:okhttp:5.5.1")
    implementation("com.github.daniel-stoneuk:material-about-library:3.2.0-rc01")

    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20231013")

    implementation("com.simplecityapps:recyclerview-fastscroll:2.0.1") {
        exclude(group = "androidx.recyclerview")
        exclude(group = "androidx.appcompat")
    }

    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.0.3")
}

// config-golden harness: forward the oracle's update switch and output directory to the JVM test
// worker. Only tools/diagnostics/config_golden.py passes configGoldenUpdate; the absolute default
// keeps the actual output under app/build/config-golden regardless of the test worker's cwd.
tasks.withType<org.gradle.api.tasks.testing.Test>().configureEach {
    providers.gradleProperty("configGoldenUpdate").orNull?.let { systemProperty("config.golden.update", it) }
    val goldenOutput = providers.gradleProperty("configGoldenOutputDir").orNull
        ?: layout.buildDirectory.dir("config-golden").get().asFile.absolutePath
    systemProperty("config.golden.outputDir", goldenOutput)

    // The buildTest oracle (config-test-golden) has its own output directory and update switch, so
    // running one suite can never redirect or overwrite the other's committed expectations.
    providers.gradleProperty("configTestGoldenUpdate").orNull?.let { systemProperty("config.test.golden.update", it) }
    val testGoldenOutput = providers.gradleProperty("configTestGoldenOutputDir").orNull
        ?: layout.buildDirectory.dir("config-test-golden").get().asFile.absolutePath
    systemProperty("config.test.golden.outputDir", testGoldenOutput)

    // profile-corpus harness: forward the oracle's update switch and actual-output directory.
    providers.gradleProperty("profileCorpusUpdate").orNull?.let { systemProperty("profileCorpusUpdate", it) }
    providers.gradleProperty("profileCorpusOutputDir").orNull?.let { systemProperty("profile.corpus.outputDir", it) }
    providers.gradleProperty("profileCorpusFixtures").orNull?.let { systemProperty("profile.corpus.fixtures", it) }
}

// QR scanning is a host activity now (ZXingLite 2.1.1: CameraX + ZXing, both Java), not a Flutter
// plugin AAR, so mobile_scanner's ML Kit native libs and tflite models are no longer in the APK.
// The host still builds on Kotlin 2.4.10, and CI's tools/diagnostics/scan_aar_apis.py remains the
// out-of-band check that the Flutter AAR references nothing the resolved stdlib/coroutines lack.
