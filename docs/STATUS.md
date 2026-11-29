# Status

One block per milestone, appended as work proceeds. Every claim uses exactly
one of these words:

| Status | Meaning |
|---|---|
| **Implemented** | The code exists. It was not necessarily built. |
| **Built** | It compiled or packaged on this machine, with the command recorded. |
| **Unit tested** | Covered by tests that ran here without a device or browser. |
| **Integration tested** | Ran end to end on the emulator or in Chrome here. |
| **Verified on device/browser** | Ran on a physical device or a named real browser. |
| **Not tested** | Could not be run here; a handoff document says how to. |
| **Unsupported** | Deliberately not provided. |
| **Blocked** | Attempted and stopped by something outside this project; the exact error is recorded. |

Raw console output is under `docs/logs/M<n>/`.

---

## M0 — Environment and architecture — 2026-11-29

```
Built:      flutter analyze                      -> "No issues found!" (workspace, 8 packages)
            dart format --set-exit-if-changed .  -> 0 files changed
            flutter build apk --release, three Android consumer configurations, all with the
            skeleton plugin (Gradle script + Media3 dependencies, no media code yet):
              AGP 9.5.3 / Gradle 9.6.0 / built-in Kotlin / new DSL         PASS  (48 s)
              AGP 9.3.1 / Gradle 9.5.0 / KGP 2.4.20 (unmodified template)  PASS  (853 s, first download)
              AGP 9.5.3 / Gradle 9.6.0 / builtInKotlin=false / KGP 2.4.10  PASS  (1287 s, first download)
              AGP 8.13.2 / Gradle 8.13 / KGP 2.3.21                        FAIL  -> Blocked, see below
            Versions: Flutter 3.50.1, Dart 3.14.0, JDK = JetBrains Runtime 21.0.8, Pigeon 30.0.4,
            Media3 1.11.1.
Tested:     flutter test (video_normalizer_platform_interface)  249 passed, 0 failed, 0 skipped
            flutter test (video_normalizer)                      66 passed, 0 failed, 0 skipped
            These run against a fake platform. They prove the Dart logic (presets, bitrate table,
            resolution and frame-rate rules, decision engine, target-size planner, error mapping,
            channel mapping, progress isolation and rate limiting, cancellation state machine).
            They prove nothing about native transcoding.
Verified:   pub.dev: all five package names return HTTP 404 (free) on 2026-11-29.
            Media3 1.11.1 AARs: minSdk 23, minCompileSdk 36, no .so files in transformer, effect,
            common, muxer or exoplayer.
            Emulator vn_api34 boots: API 34, x86_64, MemTotal 2021096 kB, page size 4096;
            H.264/HEVC/VP8/VP9/AV1 decoders and AVC + AAC encoders present (all software).
            example_agp9_kgp/android is byte-identical to `flutter create` output after its build
            (git status clean).
Not tested: Everything native: no media code exists yet (M1).
            iOS: no macOS on this machine                  -> docs/handoff/IOS.md (M2)
            API 26 and physical devices                    -> docs/handoff/ANDROID_DEVICES.md (M1)
            16 KB page-size run-time check                 -> decided in M1 (disk space)
Blocked:    AGP 8.x consumer build. Flutter 3.50.1 cannot build an AGP 8 project:
              without bypass: "Error: Your project's Gradle version (8.13.0) is lower than Flutter's
                               minimum supported version of 9.3.1."
              with --android-skip-build-dependency-validation:
                java.lang.NoSuchMethodError: 'com.android.build.api.dsl.ApplicationDefaultConfig
                  com.android.build.api.dsl.ApplicationExtension.getDefaultConfig()'
                  at com.flutter.gradle.FlutterPlugin$Companion.configureAbiWithoutSplits(FlutterPlugin.kt:435)
            The failure is in Flutter's own Gradle plugin, before any plugin project is configured.
            Logs: docs/logs/M0/build_agp8.13.2_*.log. Decision D-006.
Decisions:  D-001 .. D-031 (docs/DECISIONS.md). The ones a reviewer should read first:
              D-006  AGP 8.x is Blocked; AGP 9 + KGP and AGP 9 + built-in Kotlin are built instead
              D-012  fast-start is part of "compliant"; non-fast-start sources are remuxed
              D-014  MetadataPolicy defaults to stripLocation
              D-017  frame-rate rule generalised to integer factors (50 -> 25, 120 -> 30)
              D-004  SDK floor is the only tested toolchain: Dart 3.14 / Flutter 3.50
Next:       M1 - Android native layer (MediaAnalyzer, JobRegistry, TransformerEngine,
            OutputValidator), fixture generator, emulator integration tests.
```

### Findings worth knowing outside this project

* **This machine's `ar-EG` regional format breaks JVM build tools.** The Kotlin
  compile daemon names its run file with a locale-formatted timestamp
  (`kotlin-daemon.٢٠٢٦-٠٩-٢٠T….run`), the client cannot find it, and every
  Kotlin compilation waits for "Failed connecting to the daemon in 4 retries"
  before falling back. Old run files in `%LOCALAPPDATA%\kotlin\daemon` show
  this has been happening on this machine since at least September 2026.
  Adding `kotlin.daemon.jvmargs=-Duser.language=en -Duser.country=US` (or
  setting `JAVA_TOOL_OPTIONS` to the same) took an Android release build from
  1287 s to 48 s. See `TROUBLESHOOTING.md`.
* **Flutter 3.50's migrator rewrites `gradle.properties`.** If
  `android.builtInKotlin` or `android.newDsl` is absent, `flutter build`
  appends `=false`. A project that wants AGP's built-in Kotlin must set both
  flags explicitly.
* **`sdkmanager` in cmdline-tools 23.0 is a shim** over the new Android CLI and
  exits 0 when it fails to parse a classic `a;b;c` package id.

---

## M1 — Dart core + Android — 2026-11-29

```
Built:      flutter analyze (workspace, 8 packages)           -> "No issues found!"
            dart format --output=none --set-exit-if-changed .  -> 58 files, 0 changed
            ktlint 1.8.0 on the plugin's Kotlin and Gradle sources -> no findings
            Release APK and AAB, each consumer configuration on its own
            (tool\build_android_examples.ps1), with the complete plugin:
              agp9             AGP 9.5.3 / Gradle 9.6.0 / built-in Kotlin 2.4.10 / new DSL
                               APK PASS 45.7 MB    AAB PASS 47.4 MB
              agp9_kgp         AGP 9.3.1 / Gradle 9.5.0 / KGP 2.4.20 (unmodified flutter create template)
                               APK PASS 45.7 MB    AAB PASS 47.4 MB
              agp9_kotlin_off  AGP 9.5.3 / Gradle 9.6.0 / -Pandroid.builtInKotlin=false, KGP 2.4.10 applied by Flutter
                               APK PASS 45.7 MB    AAB PASS 47.4 MB
              agp8             AGP 8.13.2 / Gradle 8.13 / KGP 2.3.21      Blocked (see below)
            Debug APKs of agp9 and agp9_kgp were built by the integration runs.
            Versions: Flutter 3.50.1, Dart 3.14.0, JDK = JetBrains Runtime 21.0.8, Media3 1.11.1,
            Pigeon 30.0.4, compileSdk 36, minSdk 24.
Tested:     flutter test (video_normalizer_platform_interface)  256 passed, 0 failed, 0 skipped
            flutter test (video_normalizer)                      67 passed, 0 failed, 0 skipped
              Both against a fake platform: they prove the Dart logic, not native transcoding.
            Kotlin unit tests (testDebugUnitTest)                52 passed, 0 failed, 0 skipped
              CodecConfigParser 16, Mp4BoxScanner 22, FrameRateEstimator 6, FastStartRelocator 8
            Integration, API 34 emulator, debug build, normalize_test.dart
                                                                 38 passed, 0 failed  (16:26 min)
              This is run 4. Runs 1 to 3 and what each of them found are kept in docs/logs/M1/run*.
            Integration, API 34 emulator, debug build of example_agp9_kgp, smoke_test.dart
                                                                 5 passed, 0 failed
            Release check (R8-shrunk release build drives itself), API 34 emulator
                                                                 11 steps passed, 0 failed
            Release check, API 35 emulator with 16 KB pages      11 steps passed, 0 failed
            Release build of the ordinary example app, 16 KB emulator: starts, activity resumed, PASS
Verified:   ffprobe on the host (tool/validate_output.py), suite: 33 of 33 outputs and errors passed, 0 failed
              Every transcoded output: H.264 Main, Level 3.1, at most 1280x720 (720x1280 upright),
              at most 30 fps, yuv420p, bt709/bt709/bt709, AAC-LC or no audio, rotation 0,
              boxes exactly [ftyp moov mdat].
              Duration against the source: -7.0 to +7.8 ms (tolerance 40 ms).
            ffprobe, release check: API 34 6 of 6; API 35 16 KB 6 of 6. KGP smoke: 3 of 3.
            Every output was also played to its end by ExoPlayer in the tests.
            h264_720p30_aac_compliant: skipped, the output is the source.
            h264_720p30_aac_gps: remuxed; the location box is gone (box scan on the host);
              373 bytes larger than the source. With MetadataPolicy.preserve: skipped.
            android_hevc_4k60: 3840x2160 60 fps -> 1280x720 30 fps, every second frame.
            h264_240p_8min: index of 444 914 bytes at the front of the file after remux and after
              transcode. Media3's own streamable mode stops at 400 000 bytes (D-039).
            Cancellation in mid-transcode: cancel() returned after 157 ms; no file left;
              the next job ran normally.
            Error fixtures: empty, notavideo, truncated, truncated_faststart, missing file,
              destination == source -> invalid_input with the documented reason each.
            20 transcodes in a row; codecs held by the app afterwards: 0
              (dumpsys media.resource_manager).
            Memory of the app during the suite (debug build, 188 samples of dumpsys meminfo):
              total PSS median 307 MB, peak 351 MB; 296 MB early in the run, 318 MB at its end.
              Java heap 15 -> 17 MB and native heap 40 -> 42 MB, so the rest of the drift is in
              the debug Dart VM, which also keeps the test records. Flat at 320 MB across the
              20 consecutive transcodes. The sources are small (20 MB at most; 86 MB up to the
              cancellation), so this shows that nothing accumulates from job to job. It does not
              show how memory behaves with a very large file: that is handoff T4.
            16 KB: only libflutter.so and libapp.so (three ABIs) in every APK and AAB; all LOAD
              segments aligned to 16 KB or more; zipalign -c -P 16 succeeds; the plugin and its
              dependencies contribute no native library.
Not tested: Physical devices, hardware encoders and decoders, real camera recordings, battery,
              temperature                                   -> docs/handoff/ANDROID_DEVICES.md
            Android 7 to 13 (API 24 to 33): no system image could be kept (disk space)
            long_30min_720p.mp4, large_2gb_1080p.mp4: no disk space    -> handoff T4
            Lowered H.264 level, rotation-metadata fallback, encoder_configuration_unsupported:
              the emulator's encoder supports everything the Compatibility preset asks for
            Balanced and High Quality presets, target size on a device  -> M4
            iOS (M2), Web (M3): not implemented yet
Blocked:    "The HDR fixture comes out SDR" (acceptance criterion): HDR to SDR tone mapping cannot
              run on any emulator available here.
              - Media3 needs GL_EXT_YUV_target. The capability probe reports: "The GPU driver does
                not offer GL_EXT_YUV_target, which OpenGL tone mapping requires." Checked with
                SwiftShader (API 34) and with the host GPU (API 35, -gpu host, Quadro T1000).
              - The emulator images decode HEVC with Main profile only; the Main10 fixture fails in
                c2.goldfish.hevc.decoder with ERROR_CODE_DECODING_FAILED (3002).
              What did run: detection (hevc main10 10-bit hlg; vp9 hlg), the typed failure
              hdr_conversion_unsupported, and HdrFallback.passThrough on a VP9 HLG fixture
              (output H.264 Main 3.1, 8-bit, tagged BT.709, warning hdr_not_tone_mapped).
              First item of docs/handoff/ANDROID_DEVICES.md (T2).
            AGP 8.x consumer build: unchanged from M0. Flutter 3.50.1 requires Gradle 9.3.1 and
              AGP 9.1.1; its own Gradle plugin fails on AGP 8 with
              NoSuchMethodError ...ApplicationExtension.getDefaultConfig(). D-006.
Decisions:  D-032 .. D-044. The ones a reviewer should read first:
              D-039  the plugin moves the MP4 index to the front itself; Media3's streamable mode
                     stops working after about seven minutes of video
              D-040  release builds are checked by an app that drives itself
              D-041  a second HDR fixture (VP9) that software decoders can read
              D-044  the source bounds the output's total bitrate, not only its video bitrate
              D-034  the nominal frame rate is measured; WebM's millisecond timestamps
Next:       M2 - iOS: AVFoundation implementation of the same Pigeon contract, SwiftPM and
            CocoaPods packaging, XCTests, docs/handoff/IOS.md. Status will be Implemented, Not tested.
            Carried into M4: an IOException while the index is being moved is reported as
            `internal`; `muxing_failed` would be more precise.
```

### What the four emulator runs found

Each run of the full suite was kept, because the failures are the useful part.

| Run | Result | What it found |
|---|---|---|
| 1 | 4 of 28 ffprobe entries failed | The encoder was configured with the source's 60 fps, so the 30 fps output was labelled Level 3.2 instead of 3.1. Media3 added a silent audio track to a source without audio. WebM sources came out larger than they went in. |
| 2 | all passed | Reading the muxer's source because of an unexplained 390 kB of padding showed that fast-start would fail for recordings longer than about seven minutes (D-039). A 30 fps WebM file was measured as 30.3 fps (D-034). |
| 3 | all passed | With the index moved by the plugin, every output is exactly `ftyp moov mdat`, 390 kB smaller, and an eight-minute recording is fast-start. A remux that grew by 373 bytes still raised a warning (D-043); WebM outputs were still larger than their sources (D-044). |
| 4 | all passed | The record above. |

### Findings worth knowing outside this project

* **Media3 1.11.1's `InAppMp4Muxer` cannot guarantee fast-start.** Its
  "attempt streamable output" mode reserves a fixed 400 000 bytes for `moov`
  and silently writes it at the end when it does not fit, which happens after
  about seven minutes of 30 fps video with audio.
  `setFreeSpaceAfterFileTypeBoxBytes` does not change that reservation.
* **The Android emulator cannot test HDR tone mapping**: no `GL_EXT_YUV_target`
  in either GPU mode, and no HEVC Main10 decoder.
* **Flutter grants `INTERNET` only to debug and profile builds.** A release
  build that worked in debug fails with "Operation not permitted" on its first
  socket.
* **A Google APIs emulator image needs more than 2 GB of RAM** to run a debug
  Flutter app under `flutter drive`; with 2 GB the low-memory killer takes the
  debug connection down.
