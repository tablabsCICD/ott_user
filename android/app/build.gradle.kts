import org.gradle.api.JavaVersion
import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    id("com.google.gms.google-services")
    id("org.jetbrains.kotlin.android")
    id("dev.flutter.flutter-gradle-plugin")
}

// 🔐 Load keystore properties
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")

if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

fun keystoreValue(name: String): String =
    keystoreProperties.getProperty(name)?.trim().orEmpty()

val hasReleaseKeystore = keystorePropertiesFile.exists() &&
    listOf("storePassword", "keyPassword", "keyAlias", "storeFile").all { name ->
        val value = keystoreValue(name)
        value.isNotEmpty() && !value.startsWith("REPLACE_WITH_")
    }

android {
    namespace = "com.filmytell.ott"
    compileSdk = 36

    // ✅ Required for desugaring + Java 17
    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = "17"
    }

    buildFeatures {
        buildConfig = true
    }

    dependenciesInfo {
        includeInApk = false
        includeInBundle = false
    }

    defaultConfig {
        applicationId = "com.filmytell.ott"
        minSdk = flutter.minSdkVersion
        targetSdk = 34
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        ndk {
            abiFilters.addAll(listOf("armeabi-v7a", "arm64-v8a"))
        }
    }

    packaging {
        jniLibs {
            excludes.addAll(listOf("lib/x86/**", "lib/x86_64/**"))
        }
        resources {
            excludes.addAll(
                listOf(
                    "META-INF/com/razorpay/**",
                    "META-INF/com.razorpay.**",
                )
            )
        }
    }

    flavorDimensions += "platform"

    productFlavors {
        create("mobile") {
            dimension = "platform"
            applicationId = "com.filmytell.ott"
            versionCode = flutter.versionCode
            versionName = flutter.versionName
            resValue("string", "app_name", "Filmytell")
            manifestPlaceholders["appAuthRedirectScheme"] = "com.filmytell.ott"
        }

        create("tv") {
            dimension = "platform"
            applicationId = "com.filmytell.ott"
            versionCode = flutter.versionCode
            versionName = flutter.versionName
            resValue("string", "app_name", "Filmytell")
            manifestPlaceholders["appAuthRedirectScheme"] = "com.filmytell.ott"
            ndk {
                abiFilters.addAll(listOf("armeabi-v7a", "arm64-v8a", "x86_64"))
            }
        }

        create("jio") {
            dimension = "platform"
            applicationId = "com.filmytell.ott"
            versionCode = flutter.versionCode
            versionName = flutter.versionName
            resValue("string", "app_name", "Filmytell")
            manifestPlaceholders["appAuthRedirectScheme"] = "com.filmytell.ott"
            ndk {
                abiFilters.addAll(listOf("armeabi-v7a", "arm64-v8a"))
            }
        }
    }

    // 🔐 Release signing config
    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                keyAlias = keystoreValue("keyAlias")
                keyPassword = keystoreValue("keyPassword")
                storeFile = file(keystoreValue("storeFile"))
                storePassword = keystoreValue("storePassword")
                enableV1Signing = true
                enableV2Signing = true
            }
        }
    }

    buildTypes {
        release {
            // Only enforce release signing when a release build is actually
            // requested, so debug/profile runs work without key.properties.
            val isReleaseBuildRequested = gradle.startParameter.taskNames.any {
                it.contains("Release", ignoreCase = true)
            }
            require(hasReleaseKeystore || !isReleaseBuildRequested) {
                "Release signing configuration is missing or incomplete. Check android/key.properties."
            }

            if (hasReleaseKeystore) {
                signingConfig = signingConfigs.getByName("release")
            }

            // ✅ Enabled R8 obfuscation & resource shrinking (generates mapping.txt)
            isMinifyEnabled = true
            isShrinkResources = true

            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }

    lint {
        checkReleaseBuilds = false
        abortOnError = false
    }
}

dependencies {
    // Firebase BoM
    implementation(platform("com.google.firebase:firebase-bom:34.11.0"))

    // Firebase Analytics (Scoped to Mobile and Google TV)
    add("mobileImplementation", "com.google.firebase:firebase-analytics")
    add("tvImplementation", "com.google.firebase:firebase-analytics")

    // Google Play Install Referrer
    implementation("com.android.installreferrer:installreferrer:2.2")

    // Desugaring support
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}

flutter {
    source = "../.."
}

tasks.matching { it.name.startsWith("collect") && it.name.endsWith("Dependencies") }.configureEach {
    doNotTrackState("Avoid snapshotting race on dependency metadata")
}
