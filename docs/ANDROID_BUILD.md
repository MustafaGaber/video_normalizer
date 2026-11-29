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
* No ProGuard/R8 rules. The R8-shrunk release build was run on two emulators
  (see "Checking a release build on a device" below).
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

What Gradle resolves for the plugin (`gradlew :video_normalizer_android:dependencies
--configuration debugRuntimeClasspath`): the three declared Media3 artifacts
and, through them, `media3-muxer`, `-extractor`, `-container`, `-exoplayer`,
`-datasource`, `-decoder` and `-database` 1.11.1, Guava 33.3.1-android and
kotlinx-coroutines 1.9.0. The plugin's own code uses no coroutines (the Pigeon
definition uses callbacks for that reason, D-007) and no AppCompat.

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

| Consumer | What happens | Status |
|---|---|---|
| AGP 9+, built-in Kotlin (AGP's default) | AGP compiles Kotlin. Nothing is applied; applying KGP here would fail the build. | **Built**, **Integration tested** (`agp9`) |
| AGP 9+, `android.builtInKotlin=false` (what `flutter create` generates today) | Flutter's Gradle plugin applies KGP to plugin projects before this script runs; `hasPlugin` sees it and does nothing. | **Built**, **Integration tested** (`agp9_kgp`); **Built** (`agp9_kotlin_off`) |
| The same, on a Flutter version that does not apply KGP for plugins | This script applies KGP, exactly once. | **Implemented**, **Not tested**: Flutter 3.50 always applies it |
| AGP 8.x | As the previous two rows. | **Blocked**: not buildable with Flutter 3.50, see below |

The Kotlin version always comes from the consumer's classpath; the plugin never
names one. Compiler options are set by task type
(`tasks.withType<KotlinJvmCompile>()`) because the `kotlin {}` accessor does
not exist in every one of these cases (D-028).

Flutter's own detection of "plugins that apply KGP", which prints a warning
under AGP 9, scans a plugin's `plugins {}` block. This plugin declares nothing
there, so the warning does not appear in any configuration.

## Consumer configurations that were built

Flutter 3.50.1, Dart 3.14.0, JDK = JetBrains Runtime 21.0.8, Windows 11.

`tool\build_android_examples.ps1` builds every configuration on its own:
`flutter build apk --release`, `flutter build appbundle --release`, then
`tool/check_16kb.py` on both artifacts. Result of 2026-11-29, with the
complete plugin (`docs/logs/M1/build_matrix.txt`, `build_*_release.log`):

| Configuration | AGP | Gradle | Kotlin | APK | AAB | 16 KB check |
|---|---|---|---|---|---|---|
| `agp9`: `packages/video_normalizer/example`, built-in Kotlin, new DSL, no KGP | 9.5.3 | 9.6.0 | 2.4.10, built into AGP | PASS, 45.7 MB, 46 s | PASS, 47.4 MB, 10 s | PASS |
| `agp9_kgp`: `example_agp9_kgp`, the unmodified `flutter create` template | 9.3.1 | 9.5.0 | KGP 2.4.20 | PASS, 45.7 MB, 52 s | PASS, 47.4 MB, 7 s | PASS |
| `agp9_kotlin_off`: the canonical example with `-Pandroid.builtInKotlin=false -Pandroid.newDsl=false` | 9.5.3 | 9.6.0 | KGP 2.4.10, applied by Flutter | PASS, 45.7 MB, 93 s | PASS, 47.4 MB, 39 s | PASS |
| `agp8`: `example_agp8` | 8.13.2 | 8.13 | KGP 2.3.21 | **Blocked** | **Blocked** | – |

Notes:

* `example_agp9_kgp/android` is byte-identical to `flutter create` output
  before and after its builds (`git status` is clean for it). Nothing in it
  was edited to make the plugin build.
* In `agp9_kotlin_off` the build log carries Flutter's own warning
  "Flutter support for your project's Kotlin version (2.4.10) will soon be
  dropped", which is how one can tell that Flutter's Kotlin Gradle Plugin, and
  not AGP's built-in Kotlin, compiled that build. It is about the app's Kotlin
  version, not about this plugin.
* On this machine the pub cache is on `C:` and the project on `D:`, so every
  build is run with `-Pkotlin.incremental=false` (see `TROUBLESHOOTING.md`).
  The scripts add the flag by themselves when the drives differ, and the first
  line of every build log is the exact command.

### Checking a release build on a device

A build that succeeds proves little about R8. `tool\run_android_release_check.ps1`
builds the example in release mode with a self-driving entry point
(`integration_test/release_check.dart`), installs it, and lets it report
(D-040):

| Device | Result |
|---|---|
| API 34 emulator, 4 KB pages | 11 of 11 steps passed (capabilities, clean-up, inspect, three transcodes, remux, skip, typed error, cancellation, manifest); 6 of 6 outputs and errors validated with ffprobe; no load failure or crash in the app's log |
| API 35 emulator, 16 KB pages | the same: 11 of 11, 6 of 6, none |

The configuration with the Kotlin Gradle Plugin was run as a debug build:
`tool\run_android_integration.ps1 -Project example_agp9_kgp -Label android-kgp
-Target smoke_test.dart -Manifest smoke_manifest.json` passed 5 of 5 tests on
the API 34 emulator, including one that opens the example app's own screen.

Logs: `docs/logs/M1/android-release*.{summary.txt,device.log,ffprobe.log}`,
`android-kgp.smoke_test.*`.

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

### Findings for the example app (2026-11-29)

The same for all three configurations (`docs/logs/M1/check_16kb_*.log`):

| Library | ABI | Comes from | `LOAD` alignment | In the APK |
|---|---|---|---|---|
| `libflutter.so` | arm64-v8a, armeabi-v7a, x86_64 | the Flutter engine | 0x10000 (64 KB) | stored, 16 KB aligned |
| `libapp.so` | arm64-v8a, x86_64 | the app's own Dart code, compiled by Flutter | 0x10000 (64 KB) | stored, 16 KB aligned |
| `libapp.so` | armeabi-v7a | the same | 0x4000 (16 KB) | stored, 16 KB aligned |

* There is no other native library in the APK or the AAB. `video_normalizer`
  contributes none, and neither do the example's other plugins (`file_picker`,
  `video_player`).
* `zipalign -c -P 16 -v 4 app-release.apk`: "Verification successful".
* Every `LOAD` segment is aligned to at least 0x4000: **PASS** for the APK and
  the AAB of each configuration.

At run time, on an emulator with 16 KB pages (Android 15, API 35,
`getconf PAGE_SIZE` = 16384):

* the release check passed (table above);
* the ordinary release build of the example app starts and shows its screen:
  `am start -W` status ok, activity resumed, nothing in the app's log about a
  library that failed to load (`tool\run_android_launch_check.ps1`;
  `docs/logs/M1/example-release-16k.summary.txt` and `.png`).

A physical 16 KB device was not available: **Not tested**, see
`handoff/ANDROID_DEVICES.md`, T6.

## Building on a machine with a non-English regional format

See `TROUBLESHOOTING.md`. In short: pin the locale of the Gradle and Kotlin
daemons, and on Windows set `kotlin.incremental=false` when the project and the
pub cache are on different drives. The canonical example's
`android/gradle.properties` does both and explains why.
