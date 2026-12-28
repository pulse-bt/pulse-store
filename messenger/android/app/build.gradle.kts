plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "com.pulsebt.android"
    compileSdk = 34

    defaultConfig {
        applicationId = "com.pulsebt.android"
        minSdk = 26
        targetSdk = 34
        versionCode = 62
        versionName = "6.2.0"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    // The same key for every release, so new versions install over old ones. It lives in GitHub secrets.
    val keyFile = System.getenv("PULSE_KEYSTORE")
    if (keyFile != null) signingConfigs.create("pulse") {
        storeFile = file(keyFile)
        storeType = "pkcs12"
        storePassword = System.getenv("PULSE_KEYSTORE_PASSWORD")
        keyAlias = "pulse"
        keyPassword = System.getenv("PULSE_KEYSTORE_PASSWORD")
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("pulse")
            isMinifyEnabled = false
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = "17"
        freeCompilerArgs += listOf(
            "-opt-in=androidx.compose.foundation.ExperimentalFoundationApi",
            "-opt-in=androidx.compose.material3.ExperimentalMaterial3Api"
        )
    }

    buildFeatures {
        compose = true
    }

    composeOptions {
        kotlinCompilerExtensionVersion = "1.5.14"
    }
}

dependencies {
    val composeBom = platform("androidx.compose:compose-bom:2024.06.00")
    implementation(composeBom)
    implementation("androidx.core:core-ktx:1.13.1")
    implementation("androidx.activity:activity-compose:1.9.0")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.8.3")
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    val camera = "1.3.4"
    implementation("androidx.camera:camera-camera2:$camera")
    implementation("androidx.camera:camera-lifecycle:$camera")
    implementation("androidx.camera:camera-video:$camera")
    implementation("androidx.camera:camera-view:$camera")
    val media3 = "1.4.1"
    implementation("androidx.media3:media3-transformer:$media3")
    implementation("androidx.media3:media3-effect:$media3")
    implementation("androidx.media3:media3-common:$media3")
    androidTestImplementation("androidx.test:runner:1.5.2")
    androidTestImplementation("androidx.test.ext:junit:1.1.5")
    androidTestImplementation("androidx.test.uiautomator:uiautomator:2.3.0")
    implementation("dev.chrisbanes.haze:haze:0.7.3")
}
