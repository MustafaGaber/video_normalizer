# Troubleshooting

Problems that were actually hit while building and testing this package, with
the fix that worked. Each entry says where the evidence is.

## Android builds are extremely slow, and the log shows "Failed connecting to the daemon in 4 retries"

**Symptom.** Every Kotlin compilation prints

```
e: Failed connecting to the daemon in 4 retries
java.lang.RuntimeException: Failed connecting to the daemon in 4 retries
```

and the build takes many minutes. The build still succeeds, because Kotlin
falls back to compiling inside the Gradle daemon.

**Cause.** The Windows regional format uses non-ASCII digits (seen with
`ar-EG`). The Kotlin compile daemon is a separate JVM; it names its run file
with a timestamp formatted in the default locale, for example
`kotlin-daemon.٢٠٢٦-٠٩-٢٠T١٤-٢٤-٤٢.٠١٤Z.<hash>.run`, and the client, which
expects ASCII digits, never finds it.

**Fix.** Pin the locale of the JVMs involved. Either per project, in
`android/gradle.properties`:

```properties
org.gradle.jvmargs=-Xmx4G -Duser.language=en -Duser.country=US
kotlin.daemon.jvmargs=-Xmx2G -Duser.language=en -Duser.country=US
```

(the Kotlin daemon does not inherit `-D` properties from `org.gradle.jvmargs`),
or for the whole shell:

```powershell
$env:JAVA_TOOL_OPTIONS = "-Duser.language=en -Duser.country=US"
```

**Evidence.** `docs/logs/M0/`: the same project built in 1287 s without the fix
and in 48 s with it.

## "Could not close incremental caches ... this and base files have different roots"

**Symptom.** A debug build fails in a *third-party* plugin's Kotlin compile
task, for example `:android_file_picker:compileDebugKotlin`:

```
java.lang.Exception: Could not close incremental caches in ...\caches-jvm\jvm\kotlin
  Suppressed: java.lang.IllegalArgumentException: this and base files have different roots:
  C:\Users\<you>\AppData\Local\Pub\Cache\hosted\pub.dev\android_file_picker-2.2.2\... and D:\<project>\android.
```

**Cause.** Windows only. Kotlin's incremental compiler stores source paths
relative to the project directory, which is impossible when the plugin's
sources (in the pub cache on `C:`) and the project (on `D:`) are on different
drives. With AGP 9's built-in Kotlin the failure is fatal.

**Fix.** In `android/gradle.properties`:

```properties
kotlin.incremental=false
```

or keep the project and the pub cache (`PUB_CACHE`) on the same drive.
`video_normalizer_android` is not affected itself; any Kotlin plugin from the
pub cache is.

**Evidence.** `docs/logs/M1/smoke_drive_incremental_cache_failure.log`.

## `flutter build` keeps adding `android.builtInKotlin=false` to gradle.properties

**Cause.** Flutter 3.50's project migrator appends
`android.builtInKotlin=false` and `android.newDsl=false` whenever the flags are
absent.

**Fix.** If you want AGP's built-in Kotlin, set both flags explicitly:

```properties
android.builtInKotlin=true
android.newDsl=true
```

`video_normalizer_android` builds in both modes.

## "Your project's Gradle version (8.x) is lower than Flutter's minimum supported version"

Flutter 3.50 requires Gradle 9.3.1, AGP 9.1.1 and Kotlin 2.4.10 or newer.
Passing `--android-skip-build-dependency-validation` does not help with AGP 8:
Flutter's own Gradle plugin then fails with a `NoSuchMethodError`. Upgrade the
app's Android toolchain. See decision D-006 in `DECISIONS.md`.

## `sdkmanager "system-images;android-34;default;x86_64"` prints "Package system-images not found" but exits 0

In cmdline-tools 23.0, `sdkmanager` forwards to the new Android CLI, which
splits the id on `;`. Use the new syntax:

```
android sdk install system-images/android-34/default/x86_64
```

## The emulator refuses to start an AVD created by `avdmanager` ("invalid hw.ramSize")

With a regional format that uses non-ASCII digits, `avdmanager` writes values
such as `hw.ramSize=٢G` into the AVD's `config.ini`. Edit the file and replace
them with ASCII digits (`hw.ramSize=2048`, `disk.dataPartition.size=4G`,
`sdcard.size=512 MB`, `vm.heapSize=256`).
