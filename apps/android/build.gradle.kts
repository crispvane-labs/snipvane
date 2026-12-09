plugins {
    // 9.1 is the first Android Gradle plugin release that supports API 37; it needs Gradle 9.3.1 (the wrapper's version).
    // Since 9.0 the plugin compiles Kotlin itself (built-in Kotlin), so the Kotlin Android plugin is no longer applied; the
    // Compose compiler plugin's version sets the Kotlin version of the build.
    id("com.android.application") version "9.1.1" apply false
    id("org.jetbrains.kotlin.plugin.compose") version "2.4.21" apply false
}
