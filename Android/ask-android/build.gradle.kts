import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    alias(libs.plugins.android.library)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.kotlin.serialization)
}

android {
    namespace = "com.benjaminissa.issareader.ask.android"
    // 37.1, as Compose 1.13 asks (see the app's build file).
    compileSdk {
        version = release(37) { minorApiLevel = 1 }
    }
    defaultConfig {
        minSdk = 30
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        consumerProguardFiles("consumer-rules.pro")
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    buildFeatures { compose = true }
    testOptions { unitTests.isIncludeAndroidResources = true }
}

// The device suites read IssaAsk's own fixtures — the two books and the
// question files — packed into the test APK, as the JVM suites read them in
// place.
androidComponents {
    onVariants { variant ->
        val fixtures = rootDir.parentFile.resolve("Packages/IssaAsk/Tests/Fixtures").path
        variant.deviceTests.values.forEach { test -> test.sources.assets?.addStaticSourceDirectory(fixtures) }
    }
}

kotlin {
    compilerOptions { jvmTarget.set(JvmTarget.JVM_17) }
}

dependencies {
    api(project(":ask"))
    implementation(libs.mlkit.genai.prompt)
    // The search model's runtime, and of what it depends on only the native
    // library it links (`litert-ynnpack` from 0.21.0, which carries
    // `libLiteRt.so` with its YNNPACK CPU kernels; `litert` before). Left
    // out, because the model runs on the CPU backend through the runtime's
    // own JNI and loads neither:
    // - `litert-gpu`, the GPU accelerator, 3.4 MB of native code per processor;
    // - `litert-api`, LiteRT's own Kotlin API, which the runtime does not call
    //   and which would merge into the app's manifest two foreground-service
    //   permissions, an NPU feature and thirty-one vendor libraries, and bring
    //   Guava and Play's asset delivery with its services and receiver.
    // `LiteRtEmbeddingModelDeviceTest` is what shows the runtime still loads
    // and embeds without them.
    implementation(libs.litertlm.android) {
        exclude(group = "com.google.ai.edge.litert", module = "litert-gpu")
        exclude(group = "com.google.ai.edge.litert", module = "litert-api")
    }
    implementation(libs.kotlinx.coroutines.android)
    api(platform(libs.compose.bom))
    api(libs.compose.ui)
    api(libs.compose.foundation)
    api(libs.compose.material3)
    implementation(libs.compose.ui.tooling.preview)
    debugImplementation(libs.compose.ui.tooling)
    testImplementation(project(":testing"))
    testImplementation(libs.robolectric)
    // The search model's download, against a local server: over TLS for the
    // redirect that must not leave it.
    testImplementation(libs.mockwebserver)
    testImplementation(libs.okhttp.tls)
    // The store's delivery of it, and the wait for one that has stalled, on a clock of the suite's own.
    testImplementation(libs.kotlinx.coroutines.test)
    testImplementation(platform(libs.compose.bom))
    testImplementation(libs.compose.ui.test.junit4)
    debugImplementation(libs.compose.ui.test.manifest)
    androidTestImplementation(project(":testing"))
    androidTestImplementation(libs.androidx.test.runner)
    androidTestImplementation(libs.androidx.test.ext.junit)
}
