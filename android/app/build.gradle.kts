plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.animax.animax"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.animax.animax"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // Two apps from one codebase: Animax itself, and «مشغّل أنيماكس», the
    // separate player Animax requires and plays every video in
    // (lib/main_player.dart, --dart-define=ANIMAX_PLAYER=true).
    flavorDimensions += "role"
    productFlavors {
        create("app") {
            dimension = "role"
            applicationId = "com.animax.animax"
            manifestPlaceholders["appLabel"] = "أنيماكس"
        }
        create("player") {
            dimension = "role"
            applicationId = "com.animax.player"
            manifestPlaceholders["appLabel"] = "مشغّل أنيماكس"
        }
    }

    // Compress native libraries inside the APK: the universal APK carries
    // three ABIs (Flutter engine + Cronet each), and compressed it stays
    // small enough to share over chat apps (Telegram bots cap at 50 MB).
    packaging {
        jniLibs {
            useLegacyPackaging = true
        }
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    // Offline phone-to-phone sharing (Bluetooth + Wi-Fi Direct).
    implementation("com.google.android.gms:play-services-nearby:19.3.0")
    // FileProvider (player install + offline files shared with the player).
    implementation("androidx.core:core:1.13.1")
}
