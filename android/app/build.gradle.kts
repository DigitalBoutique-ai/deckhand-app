plugins {
    id("com.android.application")
}

android {
    namespace = "ai.digitalboutique.deckhand"
    compileSdk = 37

    defaultConfig {
        applicationId = "ai.digitalboutique.deckhand"
        minSdk = 24
        targetSdk = 37
        versionCode = 2
        versionName = "0.9.0-beta"
    }

    buildTypes {
        release {
            isMinifyEnabled = false
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

// No dependencies: platform WebView and framework APIs only.
