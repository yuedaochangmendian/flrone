// Top-level build file where you can add configuration options common to all sub-projects/modules.
allprojects {
    apply(from = "${rootProject.projectDir}/repositories.gradle.kts")
}

tasks.register<Delete>("clean") {
    // Delete every module's build directory, not only the root one: app/build,
    // core/build, model/build and flutter/build otherwise survive `clean` and
    // leak stale APKs/lint/test outputs into the next release.
    delete(rootProject.layout.buildDirectory, subprojects.map { it.layout.buildDirectory })
}
