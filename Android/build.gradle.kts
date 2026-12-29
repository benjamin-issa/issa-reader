plugins {
    alias(libs.plugins.android.application) apply false
    alias(libs.plugins.android.library) apply false
    alias(libs.plugins.android.asset.pack) apply false
    alias(libs.plugins.kotlin.jvm) apply false
    alias(libs.plugins.kotlin.compose) apply false
    alias(libs.plugins.kotlin.serialization) apply false
    alias(libs.plugins.roborazzi) apply false
}

// The repository root, one level up: the Android suites read the Swift
// packages' captured server responses and books in place
// (`Packages/*/Tests/Fixtures`), so every generation's fixtures are checked by
// both clients from one copy.
val repoRoot: File = rootDir.parentFile

// Robolectric's Android runtimes, resolved by Gradle (so they are cached,
// mirrored and available offline like every other dependency) instead of
// downloaded by Robolectric itself at test time: Android 16's, which every
// suite runs on (robolectric.properties), and Android 11's and 14's, for the
// suites that check what differs on older phones. One configuration each,
// since one configuration resolves one version of a module.
val robolectricRuntime: Configuration = configurations.create("robolectricRuntime")
val robolectricRuntimeAndroid11: Configuration = configurations.create("robolectricRuntimeAndroid11")
val robolectricRuntimeAndroid14: Configuration = configurations.create("robolectricRuntimeAndroid14")
dependencies {
    robolectricRuntime(libs.robolectric.android.all)
    robolectricRuntimeAndroid11(libs.robolectric.android.all.android11)
    robolectricRuntimeAndroid14(libs.robolectric.android.all.android14)
}
tasks.register<Sync>("syncRobolectricRuntime") {
    from(robolectricRuntime, robolectricRuntimeAndroid11, robolectricRuntimeAndroid14)
    into(layout.buildDirectory.dir("robolectric-runtime"))
}

subprojects {
    tasks.withType<Test>().configureEach {
        systemProperty("issa.repoRoot", repoRoot.absolutePath)
        // The release switch (.agents/skills/release/rule.md): a suite whose
        // input is absent fails instead of skipping.
        providers.environmentVariable("ISSA_RELEASE_RUN").orNull?.let { environment("ISSA_RELEASE_RUN", it) }
        inputs.property("issaReleaseRun", providers.environmentVariable("ISSA_RELEASE_RUN").orElse("0"))
        maxHeapSize = "2g"
        // Opt-in recorders, not release checks: they report themselves skipped
        // unless asked for, so a release run leaves them out by name, as
        // scripts/release-tests.sh does for the Swift ones.
        if (providers.environmentVariable("ISSA_RELEASE_RUN").orNull == "1") {
            filter {
                excludeTestsMatching("*AskScorecard*")
                excludeTestsMatching("*RethinkExperiments*")
                isFailOnNoMatchingTests = false
            }
        }
        // The live check (scripts/android-live-check.sh --jvm) needs a server
        // and is run by its script, by name.
        val live = System.getenv().filterKeys { it.startsWith("ISSA_LIVE_") }
        if ("ISSA_LIVE_SERVER" in live) {
            environment(live)
            outputs.upToDateWhen { false }
        } else {
            exclude("**/LiveServerTest*")
        }
        dependsOn(rootProject.tasks.named("syncRobolectricRuntime"))
        systemProperty("robolectric.offline", "true")
        systemProperty("robolectric.dependency.dir", rootProject.layout.buildDirectory.dir("robolectric-runtime").get().asFile.path)
        // Robolectric reaches into FileDescriptor and friends, which JDK 17+
        // only allows when the packages are opened to it.
        jvmArgs(
            "--add-opens=java.base/java.io=ALL-UNNAMED",
            "--add-opens=java.base/java.lang=ALL-UNNAMED",
            "--add-opens=java.base/java.util=ALL-UNNAMED",
            "--add-exports=java.base/jdk.internal.access=ALL-UNNAMED",
        )
        testLogging {
            events("failed", "skipped")
            exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL
        }
    }
}
