repositories {
    // Maven Central rate-limits the shared GitHub Actions egress: CI hit HTTP 429
    // while resolving junit/org.json (2026-11-22), which failed the unit-test job
    // on unchanged code. The Aliyun mirrors serve the same coordinates and are
    // tried first; the upstream repositories below remain the fallback.
    //
    // -Pthrone.disableAliyunMirrors=true resolves from the canonical repositories
    // only, so a release audit can pin the official hosts. A Gradle
    // verification-metadata.xml with SHA-256 pins is the durable fix for the
    // mirror trust surface; it needs a --write-verification-metadata run and is
    // deliberately not generated here.
    if (providers.gradleProperty("throne.disableAliyunMirrors").orNull != "true") {
        maven(url = "https://maven.aliyun.com/repository/public")
        maven(url = "https://maven.aliyun.com/repository/google")
    }
    google()
    mavenCentral()
    gradlePluginPortal()
    maven(url = "https://jitpack.io")
    // The AAR `flutter build aar` writes; see docs/bbox-flutter.md.
    // Also hosts the io.flutter engine artifacts (flutter_embedding_*, *_debug/profile/release)
    // copied from the Gradle cache so resolution works offline.
    maven { url = uri(rootProject.file("flutter/build/host/outputs/repo")) }
    // Fallback for the Flutter engine artifacts if the local repo is missing any.
    // Try the canonical host first (GitHub Actions runners resolve it reliably);
    // the China mirror stays as the fallback for networks where Google Storage is
    // slow or blocked. Gradle disables a repository after an HTTP error, so a
    // 5xx from the mirror must not be the first attempt.
    maven { url = uri("https://storage.googleapis.com/download.flutter.io") }
    maven { url = uri("https://storage.flutter-io.cn/download.flutter.io") }
}