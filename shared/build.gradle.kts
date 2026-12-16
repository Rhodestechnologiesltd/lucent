plugins {
    alias(libs.plugins.kotlin.multiplatform)
    alias(libs.plugins.android.kmp.library)
}

kotlin {
    // Android target via the AGP 9 Android-KMP library plugin (unified `android { }` DSL).
    android {
        namespace = "app.lucent.shared"
        compileSdk = libs.versions.android.compileSdk.get().toInt()
        minSdk = libs.versions.android.minSdk.get().toInt()
    }

    // JVM target exists only so the common tests run fast on any CI host (Linux included).
    jvm()

    listOf(iosArm64(), iosSimulatorArm64()).forEach { target ->
        target.binaries.framework {
            baseName = "Shared"
            isStatic = true
        }
    }

    sourceSets {
        commonTest.dependencies {
            implementation(libs.kotlin.test)
        }
    }
}

// An App Store build must never ship placeholder links. Xcode runs this task before every build;
// for the Release configuration (Archive) it stops if LucentLinks.swift still has a placeholder.
// Only local values are used inside doFirst, so the configuration cache can store the task.
tasks.matching { it.name == "embedAndSignAppleFrameworkForXcode" }.configureEach {
    val iosLinksFile = project.rootProject.file("iosApp/Lucent/Store/LucentLinks.swift")
    val xcodeConfiguration = project.providers.environmentVariable("CONFIGURATION")
    doFirst {
        if (xcodeConfiguration.orNull == "Release" && iosLinksFile.readText().contains("PLACEHOLDER")) {
            throw GradleException("Release stopped: set the privacy policy and terms addresses in LucentLinks.swift first.")
        }
    }
}
