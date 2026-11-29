plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.kidgenix.video_normalizer_example"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.kidgenix.video_normalizer_example"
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

// The release check (tool/run_android_release_check.ps1) runs a release build
// that talks to the fixture server on the development machine. That needs the
// INTERNET permission, which a release build of this example does not have
// and the plugin does not need. It is merged in only when asked for:
//   flutter build apk --release --android-project-arg=vnReleaseCheck=true
if (providers.gradleProperty("vnReleaseCheck").orNull == "true") {
    android.sourceSets.getByName("release").manifest.srcFile("src/releaseCheck/AndroidManifest.xml")
}

flutter {
    source = "../.."
}

dependencies {
    // Debug builds only: FileProvider for the content:// integration test.
    debugImplementation("androidx.core:core:1.16.0")
}
