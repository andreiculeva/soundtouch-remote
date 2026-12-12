plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "com.soundtouch.remote"
    compileSdk = 34

    defaultConfig {
        applicationId = "com.soundtouch.remote"
        minSdk = 29
        targetSdk = 34
        versionCode = 2
        versionName = "1.0.1"
    }

    // One fixed key for every build (local and CI), so a new APK always installs
    // over the previous one. Private, sideloaded app: the key lives in the repo.
    signingConfigs {
        create("release") {
            storeFile = rootProject.file("keystore/soundtouch-remote.jks")
            storePassword = "soundtouch"
            keyAlias = "soundtouch"
            keyPassword = "soundtouch"
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            signingConfig = signingConfigs.getByName("release")
        }
        debug {
            signingConfig = signingConfigs.getByName("release")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions {
        jvmTarget = "17"
    }
    lint {
        // Sideloaded app: don't fail release builds on Play Store policy checks
        // (e.g. the target SDK version requirement).
        checkReleaseBuilds = false
        abortOnError = false
    }
}

// No libraries: the app only uses Android platform APIs.
