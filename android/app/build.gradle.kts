plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "com.pulsebt.store"
    compileSdk = 34

    defaultConfig {
        applicationId = "com.pulsebt.store"
        minSdk = 26
        targetSdk = 34
        versionCode = 21
        versionName = "2.0.1"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    // The same key for every release, or Android would refuse to update the store
    val keyFile = System.getenv("PULSE_KEYSTORE")
    if (!keyFile.isNullOrEmpty()) signingConfigs.create("store") {
        storeFile = file(keyFile)
        storeType = "pkcs12"
        storePassword = System.getenv("PULSE_KEYSTORE_PASSWORD")
        keyAlias = "pulse"
        keyPassword = System.getenv("PULSE_KEYSTORE_PASSWORD")
    }

    buildTypes { release { signingConfig = signingConfigs.findByName("store") } }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = "17"
        freeCompilerArgs += "-opt-in=androidx.compose.material3.ExperimentalMaterial3Api"
    }

    buildFeatures { compose = true }
    composeOptions { kotlinCompilerExtensionVersion = "1.5.14" }
}

dependencies {
    implementation(platform("androidx.compose:compose-bom:2024.06.00"))
    implementation("androidx.core:core-ktx:1.13.1")
    implementation("androidx.activity:activity-compose:1.9.0")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    androidTestImplementation("androidx.test:runner:1.5.2")
    androidTestImplementation("androidx.test.ext:junit:1.1.5")
    androidTestImplementation("androidx.test.uiautomator:uiautomator:2.3.0")
}
