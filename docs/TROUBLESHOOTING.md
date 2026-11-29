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

**Symptom.** A debug or release build fails in a *third-party* plugin's
Kotlin compile task, for example `:android_file_picker:compileDebugKotlin` or
`:video_player_android:compileReleaseKotlin`:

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

or, without editing the project, on the command line:

```
flutter build apk --release --android-project-arg=kotlin.incremental=false
```

or keep the project and the pub cache (`PUB_CACHE`) on the same drive.
`video_normalizer_android` is not affected itself; any Kotlin plugin from the
pub cache is. The scripts in `tool/` pass the command-line form by themselves
when they detect two drives, which is how the unmodified template in
`example_agp9_kgp` is built here.

**Evidence.** `docs/logs/M1/smoke_drive_incremental_cache_failure.log` (debug,
built-in Kotlin) and `docs/logs/M1/build_agp9_kgp_incremental_cache_failure.log`
(release, Kotlin Gradle Plugin).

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

## A release build cannot reach a server on the development machine

**Symptom.** `SocketException: Connection failed (OS Error: Operation not
permitted, errno = 1), address = 10.0.2.2`. The same code works in a debug
build.

**Cause.** Flutter's Android template grants `android.permission.INTERNET`
only in `src/debug` and `src/profile`. A release build has no network access
unless the app's main manifest asks for it. `video_normalizer` needs none; an
app that uploads the normalized video obviously does.

**In this repository.** The release check
(`tool/run_android_release_check.ps1`) downloads fixtures from the development
machine. The example merges a manifest that adds the permission only when the
build is given `-PvnReleaseCheck=true`, so the ordinary example stays without
it (D-040).

## `flutter drive` ends with "getIsolate: (112) Service has disappeared"

**Symptom.** On a Google APIs emulator image with 2 GB of RAM the app is
installed and started, then the driver loses its connection. `logcat` is full
of `lowmemorykiller` lines.

**Cause.** The image's own apps fill the memory; the system is killing
processes while the test starts.

**Fix.** Give the AVD more memory (`emulator -avd <name> -memory 3072`), or use
a `default` (AOSP) image, which is what `vn_api34` is.

## The emulator refuses to start: "Your device does not have enough disk space to run avd"

**Cause.** The emulator checks free space on the drive that holds the AVD
before it boots. A Google APIs system image takes almost 4 GB and its AVD
another 4 GB after the first boot.

**Fix.** Free space, or move the AVD with `avdmanager create avd ... -p
<directory on another drive>`.

## A 30 fps WebM file is reported as 30.3 fps

Fixed in M1; recorded because the cause is general. WebM stores timestamps in
whole milliseconds, so a 30 fps track has frame intervals of 33 and 34 ms. A
frame rate derived from the median interval (33 ms) is 30.3 fps, which is
above a 30 fps limit. `FrameRateEstimator` uses the mean interval whenever all
intervals lie within 2 ms of each other (D-034).

## An output is larger than its source

The result then carries the warning `output_larger_than_source`. Three causes
were seen on the emulator:

* The source is already below what the preset would spend. The bitrate is
  capped at the source's (D-018, D-044), but an encoder's rate control is not
  exact, and software encoders in particular do not go below a certain
  bitrate for a given picture.
* The audio had to be re-encoded at a higher bitrate than the source's
  (Opus or HE-AAC to AAC-LC).
* `SkipPolicy.alwaysTranscode` was used on a file that was compliant already.

If size matters more than uniformity, compare `result.statistics.outputSize`
with `sourceSize` and upload the source instead.
