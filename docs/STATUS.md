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

---

## M2 — iOS (compile-ready) — 2026-11-29

```
Built:      Nothing was built for iOS. This machine has no macOS, no Xcode and no Swift compiler
            for Apple platforms; the Swift sources have never been compiled or linked.
            Dart side, with ios added to the app-facing package's platforms:
              flutter analyze (workspace, 8 packages)            -> "No issues found!"
              dart format --output=none --set-exit-if-changed .  -> 58 files, 0 changed
Tested:     flutter test (video_normalizer_platform_interface)  256 passed, 0 failed, 0 skipped
            flutter test (video_normalizer)                      67 passed, 0 failed, 0 skipped
              The Dart logic is shared and unchanged; this says nothing about iOS.
            Android regression after the test harness was made platform-aware:
              smoke_test.dart on the API 34 emulator             5 passed, 0 failed; ffprobe 3 of 3
            iOS: none of the 38 XCTests and none of the Dart integration tests was run.
Verified:   Syntax, grammar-level only: tool/swift_syntax_scan.py (tree-sitter-swift 0.7.4) parses
              all 20 Swift files, 4 123 lines, without a syntax error. Its three reports are the
              valid idiom `.success(())`. This is not a compiler: it sees no type error, no
              misspelt API, no availability problem.
            Review: every native behaviour was compared with the Android implementation that
              passed on the emulator; the table (29 rows) is in docs/handoff/IOS.md. Seven
              differences are deliberate and documented: WebM is unsupported_container; no
              lower-level fallback; HDR conversion is never reported as unsupported; the nominal
              frame rate is approximated; capabilities carry less detail; one queue per job;
              the partial file is named <id>.part.mp4.
            API facts that the code relies on were read from Apple's documentation on 2026-11-29
              (availability of load(_:), sourceTrackIDForFrameTiming, the colour properties,
              the profile-level constants, forSharing(), the deprecations in iOS 18 and 26).
Not tested: Everything iOS -> docs/handoff/IOS.md:
              the build with Swift Package Manager and with CocoaPods (steps 2 and 3)
              XCTest, 38 tests, 7 of them with the P0 fixtures (step 4)
              the Dart integration suite on a simulator, with ffprobe on the host (step 5)
              an iPhone: HDR recordings by eye, the Files picker, backgrounding (step 6)
            The handoff lists nine assumptions in the order in which they are most likely to fail.
Blocked:    Nothing new. That Swift for iOS cannot be compiled here is the environment the brief
            describes, so it is "Not tested", not "Blocked".
Decisions:  D-045 .. D-053. The ones a reviewer should read first:
              D-046  frame times come from the source track; frames are dropped, never resampled
              D-045  AVMutableVideoComposition although the iOS 26 SDK deprecates it (floor: iOS 15)
              D-048  no lower H.264 level to fall back to on iOS
              D-052  metadata: nothing written on transcode, forSharing() on remux, checked by
                     validation
Next:       M3 - Web (Chromium): capability detection, a dedicated worker with WebCodecs,
            demux and mux through a TypeScript library (mediabunny first), Blob output,
            Chrome integration tests with ffprobe on the host.
```

The status of the iOS implementation is **Implemented, Not tested**, and stays
that until someone has executed `docs/handoff/IOS.md` on a Mac.

### M2 addendum — Swift compiler front end — 2026-12-01

```
Verified:   swiftc -frontend -parse (Swift 6.4.3, Windows host) accepts all 21 Swift files:
              the plugin sources including the generated Messages.g.swift (19), Package.swift
              and RunnerTests.swift.
              0 diagnostics. Log: docs/logs/M2/swiftc_parse.txt
              This is the real Swift parser, so it supersedes the tree-sitter scan for syntax.
              It still checks no types, no API names and no availability.
Blocked:    swiftc -typecheck of the two standard-library-only files (Mp4BoxScanner.swift,
              CodecConfigParser.swift): the standard library module needs the C headers of
              Visual Studio / the Windows SDK, which are not installed here.
              Log: docs/logs/M2/swiftc_typecheck.txt
Not tested: Everything else iOS, unchanged -> docs/handoff/IOS.md
```

The toolchain was installed only for this check and removed again afterwards.
The iOS status stays **Implemented, Not tested**.

---

## M3 — Web (Chromium) — 2026-12-01

```
Built:      Worker (TypeScript -> one script), packages/video_normalizer_web/worker:
              npm run check (tsc --noEmit, TypeScript 7.0.2)      -> clean
              npm run build (esbuild 0.28.2)                      -> 584 988 bytes, mediabunny 1.66.5 inside
              npm ci && npm run build again                       -> byte-identical (same SHA-256)
            Example app for the web:
              flutter build web (release, dart2js)                -> built; worker asset identical to the package's
              flutter build web --profile -t integration_test/... -> built (used for the Edge run)
              flutter drive -d chrome (debug, DDC)                -> built, every suite
            Workspace:
              flutter analyze                                     -> "No issues found!"
              dart format --output=none --set-exit-if-changed .   -> 71 files, 0 changed
Tested:     Unit tests, no browser:
              worker, node --test                                 11 passed, 0 failed
              flutter test (video_normalizer_web)                 30 passed, 0 failed
              flutter test (video_normalizer_platform_interface) 256 passed, 0 failed
              flutter test (video_normalizer)                     70 passed, 0 failed   (3 new: submission order)
            Simulated browser without WebCodecs, in Chrome:
              browser_capability_missing naming VideoDecoder, VideoEncoder, AudioEncoder;
              stages initializing -> failed; no worker created; no encoder queried
            Android regression after the shared-code changes (API 34 emulator, debug, full suite):
              "+40: All tests passed!" in 11:58 min; ffprobe 33 of 33; codecs held afterwards: 0;
              three jobs with one slot again ran in submission order   (docs/logs/M3/android/)
Verified:   Chrome 158.0.8127.37, headless, Windows 11 x64 (hardware H.264 encoder, hardware HEVC decoder):
              normalize_test.dart   38 tests passed (5 have nothing to check on the web); ffprobe 28 of 28
              web_test.dart          6 tests passed; ffprobe 4 of 4
              web_unit_test.dart     9 tests passed
              hdr_test.dart          2 tests passed; ffprobe 2 of 2
              browser_gate_test.dart 1 test passed; ffprobe 1 of 1
              smoke_test.dart, release build: 5 tests passed; ffprobe 3 of 3
            What those runs showed:
              every transcode: H.264 Main <= L3.1, <= 1280x720, <= 30 fps, yuv420p, BT.709, AAC-LC or
                no audio, upright, [ftyp moov mdat]; duration +0.0 ms (copied audio) to +23.7 ms (WebM)
              one worker per job, terminated afterwards; worker count 0 after every job and after cancel
              frames: 300/300 (10 s) and 3 600/3 600 (2 min) decoded/encoded; 0 VideoFrame and
                0 AudioData left open
              encoder configured as specified: avc1.4D001F, latencyMode quality, hardwareAcceleration
                no-preference, avc.format avc, explicit bitrate and framerate; audio mp4a.40.2
              2-minute 1080p source: 18.4 s; page JS heap +0.3 MB (ceiling 96 MB)
              cancel() returned after 4 and 7 ms; two jobs overlapped with separate progress;
                three jobs with one slot ran in submission order; 20 transcodes in a row succeeded
              every output played to its end in a <video> element
              HEVC Main10 HLG and VP9 Profile 2 HLG sources come out 8-bit, BT.709
            Memory, 40 transcodes through the worker alone (tool/web_soak.mjs):
              GPU process 143-151 MB and renderers 174-177 MB from job 10 to job 40;
              browser process 164 -> 257 MB, back to 154 MB after a garbage collection;
              total after the collection (483 MB) below the total before the first job (538 MB)
            Edge 158.0.4370.45, headless, same machine: smoke suite 5 of 5; ffprobe 3 of 3
            Firefox 161.0, headless, same machine: has the WebCodecs classes and an H.264 encoder,
              no AAC encoder; refused with browser_capability_missing before any work, as designed
Not tested: Chrome on macOS, Linux, ChromeOS and Android; Safari; Firefox on other systems;
              machines without a hardware H.264 encoder or HEVC decoder; phones; a visible or
              background tab; sources of 30 minutes or 2 GB; AV1, HE-AAC, MP3, FLAC, AC-3 and AMR
              sources; the Balanced and High Quality presets on the web (M4); how the HDR
              conversion looks                                   -> docs/handoff/BROWSERS.md
            CSP, a non-default base href, assets on another origin (documented, not run)
Blocked:    flutter test --platform chrome: the runner stalls before any test code runs, for every
              package of the workspace, also with --wasm (docs/logs/M3/flutter_test_platform_chrome.blocked.txt).
              The tests that need a browser run under flutter drive instead (web_unit_test.dart).
            flutter drive with Edge: no session with msedgedriver or with chromedriver. The Edge
              run used the built test app and the DevTools protocol instead.
Decisions:  D-054 .. D-065. The ones a reviewer should read first:
              D-058  the hardware encoder declares Level 4.1; the declaration is corrected only
                     after the stream has been checked against the requested level's limits
              D-055  the package drives VideoEncoder itself, to get the exact configuration
              D-057  the output is a Blob assembled from pieces; the index is moved by recomposition
              D-059  colour: BT.709 on both paths; canvas output is tagged BT.709
              D-061  capabilities by feature, never by browser name; nothing above 1080p is probed
Next:       M4 - Extensions: target file size, metadata privacy, Balanced and High Quality presets,
            batch/sequential queue; each unit tested, with an Android emulator run (and a Chrome
            run) per feature.
```

Findings of this milestone that changed shared code or are worth knowing:

* **Submission order.** Requests are analyzed concurrently; on the web each
  analysis takes a different time, so jobs reached the engine's queue out of
  order. The shared layer now hands jobs over in the order `normalize()` was
  called, on every platform. Three unit tests cover it.
* **`1 << 32` is 0 in JavaScript.** The request-id generator used it and threw
  in the first browser run. Fixed with a literal.
* **Chrome's hardware H.264 encoder declares Level 4.1** for anything it is
  asked, and reports the requested codec string back all the same. Only
  parsing the SPS shows it. See D-058.
* **A 3840x2160 `isConfigSupported` query froze a Flutter page** in Chrome 158;
  the plugin never asks above 1920x1080.
* **Memory that looked like a leak was not one.** Chrome's total working set
  rose by about 300 MB over 20 back-to-back transcodes in the test app. The
  soak run separates the processes: nothing accumulates in the GPU process or
  the renderers, and the browser process returns to its starting level after
  a garbage collection. Released Blobs are freed on the collector's schedule.
* **The index on the web is smaller than Android's** for the same 8-minute
  source (157 kB against 445 kB), so the test's threshold for "a large index
  is at the front" is now per platform.

The status of the web implementation is **Verified on device/browser** for
Chrome 158 on Windows 11, and **Not tested** everywhere else.

---

## M4 — Extensions — 2026-12-01

```
Built:      flutter analyze (workspace)                           -> "No issues found!"
            dart format --output=none --set-exit-if-changed .     -> 74 files, 0 changed
            Android example, debug (Gradle, as part of flutter drive) -> built
            Web example, debug (as part of flutter drive)         -> built
            ktlint 1.8.0 on the Kotlin sources                    -> no findings
Tested:     Unit tests:
              flutter test (video_normalizer)                     83 passed, 0 failed   (13 new: batches)
              flutter test (video_normalizer_platform_interface) 256 passed, 0 failed   (target-size planner, presets: from M0)
              flutter test (video_normalizer_web)                 30 passed, 0 failed
              gradlew :video_normalizer_android:testDebugUnitTest 56 passed, 0 failed   (4 new: ErrorMapperTest)
            Android emulator (API 34, software codecs), extensions_test.dart, 16 tests:
              "All tests passed"; ffprobe on the host 15 of 15; codecs held afterwards 0;
              total PSS median 272 MB, peak 324 MB
              target size:  2 000 000 -> 1280x720, 2 632 796 bytes (132 %), target_size_exceeded reported
                            1 200 000 -> 852x480 (one tier down), 1 575 352 bytes (131 %), reported
                              300 000 -> target_size_unreachable, smallest achievable 677 587 bytes
                            compliant source below the target: skipped; above it: re-encoded
              Balanced:     1280x720 Main, 2 764 800 bit/s asked, 2 783 286 measured
              High Quality: compliant 1080p source skipped; 4K60 source -> encoder_configuration_unsupported
                            (no High profile encoder on the emulator); the same limits with the Main
                            profile -> 1920x1080 Main L4.0, 8.79 Mbit/s
              metadata:     device and location keys found; gone after a remux and after a transcode;
                            preserve -> the compliant source is skipped untouched
              batch:        [transcoded, skipped, invalid_input, remuxed] in order, one request at a
                            time; cancel() stopped the batch in 114 ms; the next job ran normally
Verified:   Chrome 158.0.8127.37, headless, Windows 11, extensions_test.dart, 16 tests:
              "All tests passed"; ffprobe on the host 15 of 15
              target size:  2 000 000 -> 1 901 479 bytes (95 %); 1 200 000 -> 852x480, 1 134 523 bytes (95 %);
                            300 000 -> target_size_unreachable, smallest achievable 676 153 bytes
              Balanced:     1280x720 Main, 2 764 800 bit/s asked, 2 691 476 measured
              High Quality: 4K60 HEVC -> 1920x1080 High L4.0 at 30 fps, 8 708 946 bit/s asked,
                            8 308 692 measured; compliant 1080p source skipped
              metadata:     as on Android
              batch:        as on Android; cancel() stopped the batch in 7 ms
Not tested: The High Quality preset (High profile) on Android; target-size accuracy with an Android
              hardware encoder; everything in this milestone on iOS; batches of long recordings on a
              phone                                   -> handoff/ANDROID_DEVICES.md T10, IOS.md, BROWSERS.md
            MetadataPolicy.preserve through a remux (only a skip and a transcode were run)
Blocked:    Nothing new.
Decisions:  D-066 .. D-071:
              D-066  a batch is strictly sequential, whatever the concurrency setting
              D-067  the progress of a batch never goes backwards
              D-068  preserve means "metadata is no reason to process a file", nothing more
              D-069  a non-MP4 container is transcoded, not remuxed (the brief's precedence)
              D-070  an I/O failure while the index is moved is muxing_failed
              D-071  the 480p tier is 852x480 for 16:9
Next:       M5 - Release preparation: CHANGELOGs, pub.dev metadata, dart pub publish --dry-run for
            every package, dependency and licence audit, final documentation pass, final report.
```

Findings of this milestone:

* **A software encoder does not hit a target size.** On the emulator the
  outputs were 31 % above both targets, because that encoder does not go
  below about 2 Mbit/s for this picture. The plugin reports it
  (`target_size_exceeded`) and returns a valid video. Chrome's hardware
  encoder landed at 95 % of the target. What a phone's hardware encoder does
  is the first thing to measure on a device.
* **The batch's progress went backwards** in the first emulator run, when a
  request entered a stage without a fraction. Fixed, with a unit test.
* **`preserve` does not carry metadata through a transcode** on Android or on
  the web. The documentation now says exactly what the option does.
* **Two expectations of the new tests were wrong, not the code:** a MOV with
  compliant streams is transcoded (the brief's precedence), and the tier
  below 720p is 852x480 for a 16:9 picture.

---

## M5 — Release preparation — 2026-12-01

```
Built:      dart pub publish --dry-run, clean tree, each of the five packages:
              video_normalizer_platform_interface   69 KB   1 warning
              video_normalizer_android              64 KB   1 warning
              video_normalizer_ios                  48 KB   1 warning
              video_normalizer_web                 218 KB   1 warning
              video_normalizer                     148 KB   1 warning
            The warning is the same everywhere: no "repository" or "homepage" in the pubspec.
            The address is the owner's to give and was not invented. On a throwaway branch with a
            placeholder URL all five ended with "Package has 0 warnings", exit code 0.
            dart doc --dry-run, each package                      -> "Found 0 warnings and 0 errors."
            flutter analyze                                       -> "No issues found!"
            dart format --output=none --set-exit-if-changed .     -> 74 files, 0 changed
Tested:     Android release build (R8) at the final code, API 34 emulator:
              11 of 11 steps; ffprobe 6 of 6; 0 load failures or crashes; 16 KB static check passes
            Unit tests unchanged since M4: 256 + 83 + 30 Dart, 56 Kotlin, 11 TypeScript
Verified:   Nothing new in a browser or on a device.
Not tested: The three Android consumer configurations (AGP 9 with built-in Kotlin, with the Kotlin
              Gradle Plugin, with built-in Kotlin switched off) were built at M1 and not rebuilt at
              the final commit: the project drive has 3.8 GB left. No Gradle script and no consumer
              project changed since; two Kotlin files did, and the release build above covers them.
            Everything listed as Not tested in M1 to M4.
Blocked:    Nothing new. Still blocked: AGP 8 with Flutter 3.50.1; HDR tone mapping on the Android
              emulator; flutter test --platform chrome on this machine.
Decisions:  None new. Open, for the owner:
              the repository URL for the five pubspecs;
              whether iOS (never built) and the web (verified on one machine) should be listed in
              "platforms:" of a first published version or go out as previews.
Next:       Outside this machine: the three handoff plans, in the order given in
            docs/FINAL_REPORT.md, section 15.
```

Written in this milestone: `CHANGELOG.md` and the five package changelogs,
pub.dev topics, [`DEPENDENCIES.md`](DEPENDENCIES.md) (every dependency with
its version and a licence read from its own files), and
[`FINAL_REPORT.md`](FINAL_REPORT.md).

The acceptance criterion "dart pub publish --dry-run passes for every package"
is **not met as the tree stands** (one warning each, exit code 65) and is met
as soon as the real repository URL is filled in.

### M5 addendum — repository URL supplied — 2026-12-01

```
Built:      The owner supplied https://github.com/MustafaGaber/video_normalizer. Every pubspec now has
              repository:    .../tree/main/packages/<package>
              issue_tracker: .../issues
            dart pub publish --dry-run, clean tree, each of the five packages:
              "Package has 0 warnings.", exit code 0      (docs/logs/M5/publish_dry_run_with_repository.txt)
            flutter analyze                               -> "No issues found!"
Not tested: That the links resolve: nothing has been pushed, and they assume the branch "main".
```

The acceptance criterion "dart pub publish --dry-run passes for every package"
is now **met**.

### Published — 2026-12-01

```
Built:      dart pub publish --force, from commit e704159 on main, signed in as the owner:
              video_normalizer_platform_interface 0.1.0   uploaded 18:48 UTC
              video_normalizer_android 0.1.0              uploaded 18:48 UTC
              video_normalizer_ios 0.1.0                  uploaded 18:49 UTC
              video_normalizer_web 0.1.0                  uploaded 18:49 UTC
              video_normalizer 0.1.0                      uploaded after pub.dev's rate limit on
                                                          new packages (four at a time) had cleared
            A normal release, not a pre-release: the owner's choice. pub.dev lists Android, iOS
            and the web; the iOS package has never been compiled.
Tested:     A fresh app outside this repository, depending on video_normalizer ^0.1.0 from pub.dev:
              flutter pub add          -> all five packages resolved at 0.1.0
              flutter build web        -> built; worker script byte-identical to the repository's
              flutter build apk --debug -> built
            The app was built, not run.
Not tested: The package pages' scores (pub.dev's own analysis runs after upload and was not read).
```

---

## 0.1.1 — lower SDK floor — 2026-12-02

```
Built:      With Flutter 3.47.6 / Dart 3.13.5 (a second SDK, fetched for this and removed afterwards):
              flutter pub get, sdk ^3.13.0 and flutter >=3.47.6   -> resolves, no dependency changed
              flutter analyze                                     -> "No issues found!"
              dart format --output=none --set-exit-if-changed .   -> 74 files, 0 changed
              flutter build web (release) of the example          -> built
            With Flutter 3.50.1: flutter analyze clean; dart format 0 changed
            dart pub publish --dry-run, 0.1.1, each of the five packages -> 0 warnings, exit code 0
Tested:     Unit tests with Flutter 3.47.6:  256 + 83 + 30 passed, 0 failed
            Unit tests with Flutter 3.50.1:  256 + 83 + 30 passed, 0 failed
            Android, API 34 emulator, a fresh app created by Flutter 3.47.6 (AGP 9.1.0, Gradle 9.3.1,
              Kotlin Gradle Plugin 2.4.0, built-in Kotlin off), debug build, smoke suite:
              5 of 5 tests; ffprobe 3 of 3
Verified:   Chrome 158, smoke suite built with Flutter 3.47.6:
              release build (dart2js)  5 of 5 tests; ffprobe 3 of 3
              debug build (DDC)        5 of 5 tests; ffprobe 3 of 3
            Published: version 0.1.1 of all five packages is on pub.dev (2026-12-02).
            Consumer check with Flutter 3.47.6: a fresh app, `flutter pub add video_normalizer`
              -> all five packages at 0.1.1; flutter analyze clean; flutter build web built, worker
              script byte-identical to the repository's
              flutter build apk --debug of that app -> built (it was built, not run)
Not tested: With Flutter 3.47.6: the full suite, the extensions suite, the HDR suite, the release (R8)
              check, the 16 KB check. Flutter 3.47.7 to 3.49.x: nothing. iOS: nothing, as before.
Blocked:    The repository's example app on Android with Flutter 3.47.6: its Gradle project (AGP 9.5.3,
              new DSL, made by Flutter 3.50.1) is rejected by that Flutter's Gradle plugin. The plugin
              was tested from an app made by Flutter 3.47.6 instead.
            flutter drive -d chrome of Flutter 3.47.6 with Chrome 158: builds, no test starts. The
              built apps were opened in Chrome through the DevTools protocol instead.
Decisions:  D-072 (supersedes D-004): the floor is the version that was run, Flutter 3.47.6 / Dart 3.13.
Next:       Unchanged: the three handoff plans.
```

Flutter 3.47.6 ships Dart 3.13.5, not 3.13.15; the Dart constraint is
`^3.13.0`. No source file changed between 0.1.0 and 0.1.1: only the SDK
constraints, the version numbers and the documentation.

---

## 0.1.2 — two failures from a phone — 2026-12-02

Reported by the owner from a phone with a MediaTek chipset, running an app
that uses 0.1.1 from pub.dev:

1. a Dolby Vision recording (`dvhe.08.02`, 720x1280, HLG, 60 fps):
   `transcoding_failed`, `ERROR_CODE_DECODING_FAILED` from `c2.mtk.hevc.decoder`;
2. an ordinary video: `output_validation_failed`, "videoProfile expected main, was high".

```
Implemented: VerifiedVideoEncoderFactory: the plugin builds the H.264 encoder's format itself.
              Media3 1.11.1 replaces the requested profile with High where the encoder offers
              High (read from its bytecode); cause of failure 2                       (D-073)
            SourceDecoderFactory: a Dolby Vision stream goes to an HEVC or H.264 decoder as
              plain HEVC or H.264, not with Dolby Vision profile numbers; the suspected cause
              of failure 1                                                            (D-074)
            DecoderSupport: a decoder failing on a source it never declared support for is
              unsupported_video_codec with a reason                                   (D-075)
            Fixture dolby_vision_p8_hevc.mp4 (tool/mp4_atoms.py inject_dolby_vision) and its test
Built:      flutter analyze -> "No issues found!"; dart format -> 74 files, 0 changed
Tested:     Kotlin unit tests: 65 passed, 0 failed (9 new)
            Dart unit tests: 256 + 83 + 30 passed, 0 failed
            API 34 emulator, debug build                               (docs/logs/0.1.2/)
              hdr_test.dart        all passed; ffprobe 6 of 6; 0 codecs held
                iphone_hevc_hdr_portrait pass-through now fails with unsupported_video_codec:
                "c2.goldfish.hevc.decoder does not declare support for 10-bit HEVC (Main 10)"
                dolby_vision_p8_hevc: decoded through the HEVC decoder, 1280x720 Main@3.1
              normalize_test.dart  all passed; ffprobe 35 of 35; 0 codecs held
            API 34 emulator, release build (R8): release check 11 of 11 steps; ffprobe 6 of 6;
              no load failure or crash; 16 KB static check passes
Not tested: Failure 2 on a phone. The emulator's encoder has no High profile: it never showed
              the failure and cannot show that it is gone. The fix removes the code that
              replaced the profile; that a hardware encoder then writes Main is expected,
              not seen.
            Failure 1 on a phone, and with the recording that failed (not available). If that
              phone's HEVC decoder cannot decode 10-bit video at all, the recording still
              fails, now with unsupported_video_codec and the reason.
            ktlint (the jar was not on this machine).
Verified:   dart pub publish --dry-run, each of the five packages -> 0 warnings
            Published: version 0.1.2 of all five packages is on pub.dev (2026-12-02), from commit c70e41b.
Decisions:  D-073, D-074, D-075.
Next:       The owner runs both videos again with 0.1.2. Then the three handoff plans.
```
