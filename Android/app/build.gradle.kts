import java.util.Properties
import org.jetbrains.kotlin.gradle.dsl.JvmTarget

/**
 * The marketing version is the Apple apps' (`project.yml`), so one release
 * carries one number on every platform, unless `version.properties` names an
 * Android-only release of its own with `versionName`. Play's build number is
 * its own counter, in the same file, which `scripts/android-release.sh` raises.
 */
val versionProperties = Properties().apply { rootProject.file("version.properties").inputStream().use(::load) }
val marketingVersion: String = versionProperties.getProperty("versionName")
    ?: rootProject.file("../project.yml").readLines()
        .firstNotNullOfOrNull { Regex("""^\s*MARKETING_VERSION:\s*"?([^"\s]+)"?""").find(it)?.groupValues?.get(1) }
    ?: error("MARKETING_VERSION is missing from project.yml")
val buildNumber: Int = versionProperties.getProperty("versionCode").toInt()

/**
 * The upload key's properties file — `storeFile`, `storePassword`, `keyAlias`,
 * `keyPassword` — kept outside the repository: `ISSA_ANDROID_UPLOAD_KEY`, or
 * `~/.android-upload-key.properties`. Without one a release build is unsigned.
 */
val uploadKey: Properties? = (System.getenv("ISSA_ANDROID_UPLOAD_KEY")
    ?: "${System.getProperty("user.home")}/.android-upload-key.properties")
    .let(::File).takeIf { it.isFile }
    ?.let { file -> Properties().apply { file.inputStream().use(::load) } }

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.kotlin.serialization)
    alias(libs.plugins.roborazzi)
}

android {
    namespace = "com.benjaminissa.issareader"
    // 37.1, Android 17's first minor release: Compose 1.13 (BOM 2026.12.00)
    // is built against it and asks every module that uses it to compile
    // against it too. What the app runs on is minSdk and targetSdk's.
    compileSdk {
        version = release(37) { minorApiLevel = 1 }
    }

    defaultConfig {
        applicationId = "com.benjaminissa.issareader"
        // Android 11: the first Boox Palma, an e-ink phone a reader is made
        // for, never got Android 12. Every newer call is gated (lint's NewApi).
        minSdk = 30
        targetSdk = 36
        versionName = marketingVersion
        versionCode = buildNumber
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    signingConfigs {
        if (uploadKey != null) {
            create("upload") {
                storeFile = file(uploadKey.getProperty("storeFile"))
                storePassword = uploadKey.getProperty("storePassword")
                keyAlias = uploadKey.getProperty("keyAlias")
                keyPassword = uploadKey.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("upload")
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    buildFeatures { compose = true }
    testOptions { unitTests.isIncludeAndroidResources = true }
    // Look Up's dictionary is read where it lies in the APK
    // (`app.lookup.WordNetFile`), which only an uncompressed asset allows. It
    // is packed in blocks of its own, so there is little left to squeeze.
    androidResources { noCompress += "dict" }
    // Ask's optional search model, which Google Play delivers on demand
    // (`app.ask.PlayModelPack`). Only a bundle carries it; an APK built here
    // does not, and the app then downloads the same file itself.
    assetPacks += ":ask_search_model"
    packaging {
        resources.excludes += setOf("/META-INF/{AL2.0,LGPL2.1}", "META-INF/LICENSE*", "META-INF/NOTICE*")
        // The search model's runtime has native code for 64-bit processors
        // only, and the model is offered only in a 64-bit process
        // (`LiteRtEmbeddingModel.isSupportedOnThisDevice`). LiteRT's own
        // library also comes built for 32-bit ARM, where nothing exists to
        // load it: 5.8 MB a 32-bit phone would download and never open.
        jniLibs.excludes += "lib/armeabi-v7a/libLiteRt.so"
    }
}

kotlin {
    compilerOptions { jvmTarget.set(JvmTarget.JVM_17) }
}

// The unit tests run on this machine's JVM, where the Android build of
// bundled SQLite has no native library to load: its JVM build, which carries
// the host's, stands in, so the device store, every server's store and the
// Ask indexes open real databases, as `:core`'s and `:ask`'s suites do.
configurations.configureEach {
    if (name.endsWith("UnitTestRuntimeClasspath")) exclude(group = "androidx.sqlite", module = "sqlite-bundled-android")
}

dependencies {
    testRuntimeOnly("androidx.sqlite:sqlite-bundled-jvm:${libs.versions.sqlite.get()}")
    implementation(project(":core"))
    implementation(project(":epub"))
    implementation(project(":render"))
    implementation(project(":playback"))
    implementation(project(":ask"))
    implementation(project(":ui"))
    implementation(project(":render-android"))
    implementation(project(":playback-android"))
    implementation(project(":ask-android"))

    implementation(platform(libs.compose.bom))
    implementation(libs.compose.ui)
    implementation(libs.compose.foundation)
    implementation(libs.compose.material3)
    implementation(libs.compose.ui.tooling.preview)
    debugImplementation(libs.compose.ui.tooling)
    implementation(libs.activity.compose)
    implementation(libs.lifecycle.runtime.compose)
    implementation(libs.lifecycle.viewmodel.compose)
    implementation(libs.lifecycle.process)
    implementation(libs.navigation.compose)
    implementation(libs.core.ktx)
    implementation(libs.core.splashscreen)
    implementation(libs.browser)
    implementation(libs.work.runtime)
    implementation(libs.glance.appwidget)
    implementation(libs.glance.material3)
    implementation(libs.datastore.preferences)
    implementation(libs.kotlinx.coroutines.android)
    // The media session and Android Auto (app/media): the session's library
    // service, and the car library's connection state.
    implementation(libs.media3.session)
    implementation(libs.car.app)
    // Folds and hinges (WindowManager), for the reader's two-page spread on
    // a foldable.
    implementation(libs.androidx.window)
    // Google Play's delivery of the search model's asset pack.
    implementation(libs.play.asset.delivery)

    testImplementation(project(":testing"))
    testImplementation(libs.robolectric)
    testImplementation(libs.mockwebserver)
    testImplementation(libs.okhttp.tls)
    testImplementation(libs.turbine)
    testImplementation(libs.kotlinx.coroutines.test)
    testImplementation(libs.work.testing)
    testImplementation(libs.media3.test.utils)
    testImplementation(libs.media3.test.utils.robolectric)
    testImplementation(platform(libs.compose.bom))
    testImplementation(libs.compose.ui.test.junit4)
    testImplementation(libs.roborazzi)
    testImplementation(libs.roborazzi.compose)
    testImplementation(libs.roborazzi.junit.rule)
    testImplementation(libs.androidx.window.testing)
    debugImplementation(libs.compose.ui.test.manifest)

    androidTestImplementation(project(":testing"))
    androidTestImplementation(libs.androidx.test.runner)
    androidTestImplementation(libs.androidx.test.ext.junit)
    androidTestImplementation(libs.uiautomator)
    androidTestImplementation(platform(libs.compose.bom))
    androidTestImplementation(libs.compose.ui.test.junit4)
}
