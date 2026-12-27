buildscript {
    // The Kotlin that AGP builds with, held to the version of the two compiler plugins below.
    dependencies { classpath("org.jetbrains.kotlin:kotlin-gradle-plugin:2.5.0") }
}

plugins {
    id("com.android.application") version "9.5.3"
    id("org.jetbrains.kotlin.plugin.compose") version "2.5.0"
    id("org.jetbrains.kotlin.plugin.serialization") version "2.5.0"
}

android {
    namespace = "com.kinofin.tv"
    compileSdk { version = release(37) { minorApiLevel = 2 } }

    defaultConfig {
        // Kinofin Dev, until there is a key to sign releases with: Android only updates an app from the same key.
        applicationId = "com.kinofin.tv.dev"
        // Fire OS 6, the oldest a Fire TV Stick 4K runs, is Android 7.1.
        minSdk = 25
        targetSdk = 37
        versionCode = 1
        versionName = "0.1.0"
    }

    buildTypes {
        release {
            // Compose is only smooth on a stick once R8 has been over it: judge speed with this one.
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"))
            signingConfig = signingConfigs.getByName("debug")
        }
    }

    buildFeatures { compose = true }
}

// All from Google and JetBrains; nothing else goes in without asking (AGENTS.md).
dependencies {
    implementation(platform("androidx.compose:compose-bom:2026.12.00"))
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.activity:activity-compose:1.13.1")
    implementation("androidx.media3:media3-exoplayer:1.11.2")
    implementation("androidx.media3:media3-exoplayer-hls:1.11.2")
    implementation("androidx.media3:media3-ui:1.11.2")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.13.0")
    testImplementation("junit:junit:4.13.2")
}
