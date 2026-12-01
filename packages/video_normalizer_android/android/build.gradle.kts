import com.android.build.api.AndroidPluginVersion
import org.jetbrains.kotlin.gradle.dsl.JvmTarget
import org.jetbrains.kotlin.gradle.tasks.KotlinJvmCompile

group = "com.kidgenix.video_normalizer"
version = "0.1.1"

plugins {
    id("com.android.library")
}

// ---------------------------------------------------------------------------
// Kotlin integration that adapts to the consumer's AGP generation.
//
//  * AGP 9+ compiles Kotlin itself ("built-in Kotlin") unless the consumer
//    opted out with `android.builtInKotlin=false`. Applying the Kotlin Gradle
//    Plugin (KGP) on top of built-in Kotlin fails the build, so it is skipped.
//  * AGP 8.x, and AGP 9 with built-in Kotlin switched off, need KGP. Recent
//    Flutter Gradle plugins already apply it to plugin projects; older ones do
//    not. `hasPlugin` makes either case safe: KGP is applied exactly once.
//
// The KGP version always comes from the consumer's classpath (declared in
// their settings.gradle(.kts)); this script never pins one.
// ---------------------------------------------------------------------------
val agpVersion: AndroidPluginVersion = androidComponents.pluginVersion
val usesBuiltInKotlin: Boolean =
    agpVersion >= AndroidPluginVersion(9, 0, 0) &&
        (providers.gradleProperty("android.builtInKotlin").orNull?.toBoolean() ?: true)

if (!usesBuiltInKotlin && !pluginManager.hasPlugin("org.jetbrains.kotlin.android")) {
    pluginManager.apply("org.jetbrains.kotlin.android")
}

repositories {
    google()
    mavenCentral()
}

android {
    namespace = "com.kidgenix.video_normalizer"

    compileSdk = 36

    defaultConfig {
        minSdk = 24
        consumerProguardFiles("consumer-rules.pro")
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

// Configured by task type rather than through the `kotlin {}` accessor: the
// accessor only exists when Kotlin support was registered before this script
// was compiled, which differs between the AGP generations described above.
tasks.withType<KotlinJvmCompile>().configureEach {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_17)
    }
}

val media3Version = "1.11.1"

dependencies {
    implementation("androidx.media3:media3-transformer:$media3Version")
    implementation("androidx.media3:media3-effect:$media3Version")
    implementation("androidx.media3:media3-common:$media3Version")

    // Compile-time only. media3-container is already a runtime dependency of
    // media3-transformer; it is named here solely so that the metadata filter
    // can refer to its entry types (Mp4LocationData, MdtaMetadataEntry,
    // XmpData) by class instead of by name, which would break under R8.
    compileOnly("androidx.media3:media3-container:$media3Version")

    testImplementation("junit:junit:4.13.2")
}
