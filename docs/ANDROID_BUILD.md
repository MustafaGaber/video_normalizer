# Android build

How `video_normalizer_android` integrates with a consumer's Gradle build, which
consumer configurations were built, and how to check an app for 16 KB page-size
compatibility. Every result names the command that produced it; logs are under
`docs/logs/`.

## What the plugin asks of a consumer

Nothing beyond adding the dependency:

```yaml
dependencies:
  video_normalizer: ^0.1.0
```

* No edits to `settings.gradle(.kts)` or the root `build.gradle(.kts)`.
* No permission in the manifest. Inputs are read through the path or content
  URI the app already has access to; outputs go to the app's cache directory.
* No ProGuard/R8 rules.
* No native libraries: the plugin ships no `.so`, and neither does Media3
  1.11.1 (`media3-transformer`, `-effect`, `-common`, `-muxer`, `-exoplayer`
  were listed with `unzip -l`).

| Setting | Value | Why |
|---|---|---|
| `minSdk` | 24 | Flutter 3.50's default; Media3 1.11.1 needs 23 |
| `compileSdk` | 36 | Flutter 3.50's default and Media3 1.11.1's `minCompileSdk` |
| Java source/target | 17 | |
| Kotlin `jvmTarget` | 17 | |
| Dependencies | `media3-transformer`, `media3-effect`, `media3-common` 1.11.1; `media3-container` compile-only | D-032 |

## Kotlin integration across AGP generations

`packages/video_normalizer_android/android/build.gradle.kts` applies only
`com.android.library` in its `plugins {}` block, has no `buildscript {}` block,
and decides at configuration time whether Kotlin still needs to be applied:

```kotlin
val agpVersion = androidComponents.pluginVersion
val usesBuiltInKotlin =
    agpVersion >= AndroidPluginVersion(9, 0, 0) &&
        (providers.gradleProperty("android.builtInKotlin").orNull?.toBoolean() ?: true)

if (!usesBuiltInKotlin && !pluginManager.hasPlugin("org.jetbrains.kotlin.android")) {
    pluginManager.apply("org.jetbrains.kotlin.android")
}
```

| Consumer | What happens |
|---|---|
| AGP 9+, built-in Kotlin (AGP's default) | AGP compiles Kotlin. Nothing is applied; applying KGP here would fail the build. |
| AGP 9+, `android.builtInKotlin=false` (what `flutter create` generates today) | Flutter's Gradle plugin applies KGP to plugin projects before this script runs; `hasPlugin` sees it and does nothing. |
| The same, on a Flutter version that does not apply KGP for plugins | This script applies KGP, exactly once. |
| AGP 8.x | As the previous two rows. **Not buildable with Flutter 3.50**, see below. |

The Kotlin version always comes from the consumer's classpath; the plugin never
names one. Compiler options are set by task type
(`tasks.withType<KotlinJvmCompile>()`) because the `kotlin {}` accessor does
not exist in every one of these cases (D-028).

Flutter's own detection of "plugins that apply KGP", which prints a warning
under AGP 9, scans a plugin's `plugins {}` block. This plugin declares nothing
there, so the warning does not appear in any configuration.

## Consumer configurations that were built

Flutter 3.50.1, Dart 3.14.0, JDK = JetBrains Runtime 21.0.8, Windows 11.

<!-- BUILD-MATRIX:BEGIN -->
Results with the skeleton plugin (M0) are in `STATUS.md`. The table for the
complete plugin is filled in at the end of M1.
<!-- BUILD-MATRIX:END -->

### AGP 8.x: Blocked

The brief asks for a build on the latest AGP 8.x. Flutter 3.50.1 cannot build
one, with or without this plugin:

* `flutter build apk` stops with
  `Error: Your project's Gradle version (8.13.0) is lower than Flutter's minimum supported version of 9.3.1.`
  Flutter 3.50.1's minimums are Gradle 9.3.1, AGP 9.1.1 and Kotlin 2.4.10.
* With `--android-skip-build-dependency-validation`, applying Flutter's Gradle
  plugin fails:

  ```
  java.lang.NoSuchMethodError: 'com.android.build.api.dsl.ApplicationDefaultConfig
      com.android.build.api.dsl.ApplicationExtension.getDefaultConfig()'
      at com.flutter.gradle.FlutterPlugin$Companion.configureAbiWithoutSplits(FlutterPlugin.kt:435)
  ```

`example_agp8/` (AGP 8.13.2, Gradle 8.13, KGP 2.3.21) is kept as the
reproducer. Logs: `docs/logs/M0/build_agp8.13.2_*.log`. Decision: D-006.

The AGP < 9 branch of the Gradle script therefore has the status *Implemented,
Not tested*. It can only be exercised with an older Flutter SDK, which also
requires lowering this package's SDK floor.

## 16 KB page sizes

Android 15+ devices may use 16 KB memory pages. A native library loads there
only if its ELF `LOAD` segments are aligned to 16 KB and, when it is stored
uncompressed in the APK, its position in the zip is 16 KB aligned too.

`video_normalizer` contributes no native library, so it cannot break this by
itself. The risk in a real app is transitive: every plugin's dependencies end
up in one APK. `tool/check_16kb.py` checks the artifact you actually ship:

```
python tool/check_16kb.py build/app/outputs/flutter-apk/app-release.apk ^
                          build/app/outputs/bundle/release/app-release.aab
```

For every `.so` it prints the ABI, where the library comes from, the alignment
of each `LOAD` segment (read with `llvm-readelf -l` from the NDK), whether the
entry is stored uncompressed and 16 KB aligned inside the zip, and the verdict
of `zipalign -c -P 16 -v 4`. It runs on Windows, macOS and Linux and exits
non-zero when anything fails.

<!-- 16KB:BEGIN -->
Artifact-level findings for the complete plugin are filled in at the end of M1.
<!-- 16KB:END -->

## Building on a machine with a non-English regional format

See `TROUBLESHOOTING.md`. In short: pin the locale of the Gradle and Kotlin
daemons, and on Windows set `kotlin.incremental=false` when the project and the
pub cache are on different drives. The canonical example's
`android/gradle.properties` does both and explains why.
