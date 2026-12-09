plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}

android {
    namespace = "com.crispvane.snipvane"
    // 37 so that the app builds against the newest AndroidX releases (see the dependencies). targetSdk stays 36
    // (Android 16): targeting 37 changes how Android 17 runs the app, which needs testing on a device.
    compileSdk = 37
    // NDK r28c, the NDK the Rust core is built with (compliance/COMPLIANCE_CHECKLIST.md). The release build uses it to strip
    // native libraries. It is also the Android Gradle plugin 9.1's default NDK; pinning it keeps the NDK the same when the
    // plugin changes (the plugin 8.10 defaulted to 27.0.12077973).
    ndkVersion = "28.2.13676358"

    defaultConfig {
        applicationId = "com.crispvane.snipvane"
        minSdk = 26
        targetSdk = 36
        versionCode = 1
        versionName = "0.1.0"

        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"

        ndk {
            // Mandatory 64-bit ABIs for Android phones/tablets and Googlebook (Aluminium OS x86_64)
            abiFilters += listOf("arm64-v8a", "x86_64")
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
        debug {
            isMinifyEnabled = false
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    packaging {
        jniLibs {
            // Required alongside NDK r28 16 KB ELF alignment so uncompressed .so files page-align cleanly in APK/AAB
            useLegacyPackaging = false
        }
        resources {
            excludes += "/META-INF/{AL2.0,LGPL2.1}"
        }
    }

    bundle {
        language {
            enableSplit = true
        }
        density {
            enableSplit = true
        }
        abi {
            enableSplit = true
        }
    }
}

dependencies {
    // core-ktx 1.19, Compose from the BOM 2026.08.00 on and lifecycle 2.11 need compileSdk 37 and the Android Gradle
    // plugin 9.1; googleid 1.2.1 is built with Kotlin 2.4, which needs Kotlin 2.3 or later to compile against.
    implementation("androidx.core:core-ktx:1.19.1")
    implementation("androidx.activity:activity-compose:1.13.0")
    implementation(platform("androidx.compose:compose-bom:2026.12.00"))
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-graphics")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material3:material3-window-size-class")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.11.1")
    implementation("androidx.work:work-runtime-ktx:2.12.0")

    // Google Credential Manager & AuthorizationClient (with automatic GMS-free PKCE fallback)
    implementation("androidx.credentials:credentials:1.6.0")
    implementation("androidx.credentials:credentials-play-services-auth:1.6.0")
    implementation("com.google.android.libraries.identity.googleid:googleid:1.2.1")
    implementation("com.google.android.gms:play-services-auth:22.0.0")

    // UniFFI native Rust core JNA bridge. JNA 5.17.0 and later fix the arm64 libjnidispatch.so crash on devices with
    // 16 KB memory pages (JNA issue 1647), and 5.18.0 and 5.18.1 a deadlock and a race when Structures are created.
    implementation("net.java.dev.jna:jna:5.19.1@aar")

    testImplementation("junit:junit:4.13.2")
}
