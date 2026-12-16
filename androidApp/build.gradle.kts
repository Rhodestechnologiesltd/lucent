plugins {
    // AGP 9 compiles Kotlin itself; the separate kotlin-android plugin is no longer applied.
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
}

android {
    namespace = "app.lucent.android"
    compileSdk = libs.versions.android.compileSdk.get().toInt()

    defaultConfig {
        // The Play Store package name. It can never change once the app is uploaded.
        applicationId = "mu.rhodes.lucent"
        minSdk = libs.versions.android.minSdk.get().toInt()
        targetSdk = libs.versions.android.targetSdk.get().toInt()
        versionCode = 1
        versionName = "1.0.0"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    // Release signing with your upload key. Nothing secret is stored in the project: the four values
    // are read from ~/.gradle/gradle.properties on your Mac (see docs/ANDROID-SETUP.md, "Upload key").
    // Without them, release builds are unsigned and Google Play will not accept them.
    val uploadStore = providers.gradleProperty("LUCENT_UPLOAD_STORE_FILE").orNull
    signingConfigs {
        if (uploadStore != null) {
            create("upload") {
                storeFile = file(uploadStore)
                storePassword = providers.gradleProperty("LUCENT_UPLOAD_STORE_PASSWORD").get()
                keyAlias = providers.gradleProperty("LUCENT_UPLOAD_KEY_ALIAS").get()
                keyPassword = providers.gradleProperty("LUCENT_UPLOAD_KEY_PASSWORD").get()
            }
        }
    }

    buildTypes {
        release {
            if (uploadStore != null) signingConfig = signingConfigs.getByName("upload")
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }

    testOptions {
        unitTests.isReturnDefaultValues = true
    }
}

dependencies {
    implementation(project(":shared"))

    implementation(libs.androidx.activity.compose)
    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.foundation)
    implementation(libs.androidx.compose.material3)
    implementation(libs.androidx.compose.material.icons)
    implementation(libs.androidx.compose.ui.tooling.preview)
    debugImplementation(libs.androidx.compose.ui.tooling)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.lifecycle.viewmodel.compose)

    implementation(libs.camerax.core)
    implementation(libs.camerax.camera2)
    implementation(libs.camerax.lifecycle)
    implementation(libs.camerax.video)
    implementation(libs.camerax.view)
    implementation(libs.camerax.effects)

    implementation(libs.androidx.exifinterface)
    implementation(libs.billing)
    implementation(libs.kotlinx.coroutines.android)

    testImplementation(libs.junit)
    androidTestImplementation(libs.androidx.test.ext.junit)
    androidTestImplementation(libs.androidx.test.runner)
    androidTestImplementation(libs.androidx.test.rules)
}

// A release build must never ship placeholder links: the privacy policy and terms pages are
// required by Google Play. Set them in pro/LucentLinks.kt.
// Only local values are used inside doLast, so the configuration cache can store the task.
val checkReleaseLinks = tasks.register("checkReleaseLinks") {
    val linksFile = project.file("src/main/kotlin/app/lucent/android/pro/LucentLinks.kt")
    inputs.file(linksFile)
    doLast {
        if (linksFile.readText().contains("PLACEHOLDER")) {
            throw GradleException("Release stopped: set the privacy policy and terms addresses in ${linksFile.name} first.")
        }
    }
}
tasks.matching { it.name == "preReleaseBuild" }.configureEach { dependsOn(checkReleaseLinks) }
