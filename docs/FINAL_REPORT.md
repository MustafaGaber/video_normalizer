# Final report — video_normalizer 0.1.0

2026-12-01. This report closes milestones M0 to M5. Every claim carries one of
the project's status words: **Implemented, Built, Unit tested, Integration
tested, Verified on device/browser, Not tested, Unsupported, Blocked**. The
evidence for each number is a log under `docs/logs/`, named in
[`STATUS.md`](STATUS.md).

## 1. Where the project stands

| Platform | Backend | Status |
|---|---|---|
| Dart core (decisions, encoder settings, target size, queue, batches, errors) | pure Dart, shared by all platforms | **Unit tested**: 369 tests |
| Android | Jetpack Media3 Transformer 1.11.1 | **Integration tested** on emulators: API 34 (debug and release builds), API 35 with 16 KB pages (release build). Physical devices: **Not tested** |
| iOS | AVFoundation | **Implemented**, **Not tested**: written on Windows, never compiled or run. All Swift files pass the Swift 6.4.3 parser |
| Web | WebCodecs in a Web Worker, mediabunny 1.66.5 | **Verified on device/browser**: Chrome 158 on Windows 11 (every suite), Edge 158 (smoke suite). Firefox 161 is refused up front, as designed. Elsewhere: **Not tested** |

Three things a reader must not miss:

1. **iOS has never been built.** It is source code reviewed against the
   Android behaviour, plus a test plan. Until someone runs
   [`handoff/IOS.md`](handoff/IOS.md) on a Mac, treat it as unverified.
2. **HDR to SDR on Android has never run.** The emulator offers neither the
   OpenGL extension Media3's tone mapper needs nor a 10-bit HEVC decoder. The
   brief's criterion "the HDR fixture comes out SDR" is **Blocked** on
   Android and **Verified on device/browser** on the web only.
3. **No physical device was used**, for any platform. Hardware encoders,
   real camera recordings, memory pressure, battery and heat are all in the
   handoff plans.

## 2. Architecture

A federated plugin in a pub workspace. One Dart core decides; each platform
executes and validates.

```
app
 └─ video_normalizer                      facade: VideoNormalizer, batches, progress hub,
     │                                    task registry, the pipeline
     └─ video_normalizer_platform_interface
         │                                models, errors, DecisionEngine,
         │                                EncoderSettingsResolver, TargetSizePlanner,
         │                                VideoNormalizerPlatform, Pigeon channel
         ├─ video_normalizer_android      Kotlin, Media3 Transformer
         ├─ video_normalizer_ios          Swift, AVAssetReader / AVAssetWriter
         └─ video_normalizer_web          Dart + a TypeScript worker, WebCodecs
```

The pipeline is the same everywhere:

```
analyze → decide (skip | remux | transcode) → resolve settings → confirm against the live encoder
        → process → move the index to the front → reopen and validate → report
```

Analysis, processing and validation are the platform's; the decision and the
settings are computed once, in Dart. A platform makes no policy decisions. A
file that fails validation is deleted and never returned. Details:
[`ARCHITECTURE.md`](ARCHITECTURE.md); every choice the brief left open:
[`DECISIONS.md`](DECISIONS.md) (D-001 to D-071).

## 3. Directory tree

488 tracked files.

```
README.md  CHANGELOG.md  LICENSE  pubspec.yaml (workspace)  analysis_options.yaml
packages/
  video_normalizer/                     app-facing package
    lib/        video_normalizer.dart, src/{video_normalizer,pipeline,batch,progress_hub,task_registry}.dart
    test/       83 unit tests against a fake platform
    example/    example app; integration_test/ (the suites); android/ ios/ web/
  video_normalizer_platform_interface/
    lib/src/    engine/ models/ platform/ pigeon/  errors.dart
    pigeons/    messages.dart (one definition for Dart, Kotlin, Swift)
    test/       256 unit tests
  video_normalizer_android/
    android/src/main/kotlin/...  19 Kotlin files (analyzer, box scanner, engine, relocator, validator, ...)
    android/src/test/kotlin/...  56 JVM unit tests
  video_normalizer_ios/
    ios/video_normalizer_ios/    Swift package (19 sources), podspec, privacy manifest
  video_normalizer_web/
    lib/        Dart: capability gate, worker session, queue, Blob output, validation
    worker/     TypeScript sources and 11 unit tests of the worker
    assets/     video_normalizer_worker.js (the bundle that ships)
    test/       30 unit tests
    THIRD_PARTY_NOTICES.md, third_party/mediabunny/LICENSE
example_agp9_kgp/  example_agp9/  example_agp8/    Android consumer configurations
tool/           make_fixtures.{py,ps1,sh}  fixture_server.py  validate_output.py  check_16kb.py
                mp4_atoms.py  run_android_integration.ps1  run_android_release_check.ps1
                run_android_launch_check.ps1  build_android_examples.ps1
                run_web_integration.ps1  web_soak.mjs  swift_syntax_scan.py
docs/           ARCHITECTURE  DECISIONS  ENVIRONMENT  COMPATIBILITY  STATUS  PRESETS  ERRORS
                ANDROID_BUILD  WEB_BROWSERS  TROUBLESHOOTING  DEPENDENCIES  FINAL_REPORT
                handoff/{IOS,ANDROID_DEVICES,BROWSERS}.md   logs/M0 … M5
```

## 4. Features

| Feature | Dart | Android | iOS | Web |
|---|---|---|---|---|
| `inspect()`: container, codecs, profile, level, size, rotation, frame rates, bitrates, bit depth, colour, HDR, audio, metadata flags | models **Unit tested** | **Integration tested** | **Implemented**, **Not tested** | **Verified on device/browser** |
| Smart Skip: skip, remux or transcode, with reasons | **Unit tested** | **Integration tested** | **Implemented**, **Not tested** | **Verified on device/browser** |
| Transcode to the standard output | settings **Unit tested** | **Integration tested** | **Implemented**, **Not tested** | **Verified on device/browser** |
| Settings confirmed against the live encoder before decoding | – | **Integration tested** | **Implemented**, **Not tested** | **Verified on device/browser** |
| Frame-rate reduction, rotation baked into pixels, aspect ratio kept, no upscaling | **Unit tested** | **Integration tested** | **Implemented**, **Not tested** | **Verified on device/browser** |
| Audio: copy when compliant, otherwise AAC-LC; 5.1 to stereo | **Unit tested** | **Integration tested** | **Implemented**, **Not tested** | **Verified on device/browser** |
| HDR to SDR | detection **Unit tested** | detection and typed failure **Integration tested**; tone mapping **Blocked** | **Implemented**, **Not tested** | **Verified on device/browser** (8-bit BT.709 out; look not judged) |
| Index at the front for any length | – | **Unit tested**, **Integration tested** (8 minutes) | **Implemented**, **Not tested** | **Unit tested**, **Verified on device/browser** (8 minutes) |
| Validation before returning | – | **Integration tested** | **Implemented**, **Not tested** | **Unit tested**, **Verified on device/browser** |
| Progress per request, real fractions, at most 4 per second | **Unit tested** | **Integration tested** | **Implemented**, **Not tested** | **Verified on device/browser** |
| Cancellation; nothing left behind | **Unit tested** | **Integration tested** (92 to 166 ms) | **Implemented**, **Not tested** | **Verified on device/browser** (4 to 7 ms) |
| Queue: one job by default, two on request, submission order | **Unit tested** | **Integration tested** | **Implemented**, **Not tested** | **Verified on device/browser** |
| Batches (`normalizeAll`) | **Unit tested** (13) | **Integration tested** | **Not tested** | **Verified on device/browser** |
| Target file size | **Unit tested** | **Integration tested** (the software encoder overshoots; reported) | **Not tested** | **Verified on device/browser** (95 % of the target) |
| Balanced preset | **Unit tested** | **Integration tested** | **Not tested** | **Verified on device/browser** |
| High Quality preset | **Unit tested** | 1080p limits with Main **Integration tested**; the High profile itself **Not tested** (no such encoder on the emulator) | **Not tested** | **Verified on device/browser** |
| Location and device metadata removed | decision **Unit tested** | **Integration tested** | **Implemented**, **Not tested** | **Verified on device/browser** |
| Typed errors (22 codes) and warnings | **Unit tested** | mapping **Unit tested**; 6 codes **Integration tested** | **Implemented**, **Not tested** | 5 codes **Verified on device/browser**: `invalid_input`, `cancelled`, `browser_capability_missing`, `worker_init_failed`, `target_size_unreachable` |
| `content://` (Android), security-scoped URLs (iOS), `Blob`/`File` (web) | – | **Integration tested** | **Implemented**, **Not tested** | **Verified on device/browser** |
| Timeout per request | **Unit tested** | – | – | – |

## 5. Backends

**Android.** Media3 Transformer does decode, effects, encode and mux.
`MediaAnalyzer` reads with `MediaExtractor` and a box scanner.
`EncoderSettingsVerifier` checks the settings against `MediaCodecList` and
picks the encoder; fallbacks inside Media3 are switched off. Media3's muxer
can keep the index in front only for about seven minutes of video, so the
plugin writes the index last and moves it itself, in place
(`FastStartRelocator`, D-039). `OutputValidator` reopens the file. No native
library, no permission. [`ANDROID_BUILD.md`](ANDROID_BUILD.md).

**iOS.** `AVAssetReader` with a video composition (scaling, rotation,
BT.709), `AVAssetWriter` with explicit H.264 and AAC settings,
`AVAssetExportSession` pass-through for remuxing. Same Pigeon contract, a
Swift port of the box scanner. **Implemented**, **Not tested**.
[`handoff/IOS.md`](handoff/IOS.md) lists nine assumptions in the order in
which they are most likely to fail.

**Web.** One dedicated worker per request, terminated afterwards. mediabunny
reads and writes containers; the worker drives `VideoEncoder` itself with
exactly `latencyMode: 'quality'`, `hardwareAcceleration: 'no-preference'`,
`avc: { format: 'avc' }` and an explicit bitrate and frame rate. The output
is a `Blob` assembled in 4 MiB pieces; the index is moved to the front by
recomposing the Blob. A capability gate refuses a browser that lacks a
required feature before anything is read. [`WEB_BROWSERS.md`](WEB_BROWSERS.md).

## 6. Output specification

| Property | Compatibility (default) | Balanced | High Quality |
|---|---|---|---|
| Container | MP4, `moov` before `mdat` | same | same |
| Video | H.264 Main, Level 3.1 | H.264 Main, Level 3.1 | H.264 High, Level 4.0 |
| Largest picture | 1280x720 | 1280x720 | 1920x1080 |
| Frame rate | at most 30 fps | same | same |
| Colour | SDR, BT.709, 8-bit 4:2:0 | same | same |
| Keyframes | every 2 s | same | same |
| B-frames | 0 | 0 | the encoder's default |
| Bits per pixel and frame | 0.08 (about 2.2 Mbit/s at 720p30) | 0.10 (2.8) | 0.14 (8.7 at 1080p30) |
| Audio | AAC-LC, 48 kHz (44.1 kept), mono 96 kbit/s or stereo 128 | same | stereo 160 |
| Orientation | upright pixels, no rotation metadata | same | same |
| Upscaling | never | never | never |

The bitrate is computed, never fixed: raised to a 300 kbit/s floor, limited
by the level, and never above what the source spent. Rules and measured
values: [`PRESETS.md`](PRESETS.md). Status: Compatibility and Balanced
**Integration tested** on Android and **Verified on device/browser** in
Chrome; High Quality **Verified on device/browser** in Chrome only.

## 7. API documentation

Every public member has a doc comment; the lint `public_member_api_docs` is
on and `flutter analyze` is clean. `dart doc --dry-run` reports "0 warnings
and 0 errors" for all five packages (`docs/logs/M5/dart_doc_dry_run.txt`).
**Built.** Since 0.1.0 was published, pub.dev hosts the API documentation at
<https://pub.dev/documentation/video_normalizer/latest/>.

## 8. Installing and using

```yaml
dependencies:
  video_normalizer: ^0.1.0
```

| Platform | What an app must do |
|---|---|
| Android | `minSdk` 24. Nothing else: no permission, no manifest entry, no ProGuard rule. Works with AGP 9's built-in Kotlin and with the Kotlin Gradle Plugin |
| iOS | iOS 15. Swift Package Manager or CocoaPods. `NSPhotoLibraryUsageDescription` if the app picks from the photo library (the picker's requirement, not the plugin's) |
| Web | Serve over HTTPS (or localhost). The worker script is a package asset and is found automatically. With assets on another origin, set `VideoNormalizerWeb.workerScriptUrlOverride` |

```dart
final normalizer = VideoNormalizer.instance;

// One video.
final request = VideoNormalizationRequest(
  input: VideoInput.file(path),            // .contentUri(uri) on Android, .fileUrl(url) on iOS,
);                                         // .webFile(file) or .blob(blob) on the web
final result = await normalizer.normalize(request);
print(result.action);                      // skipped, remuxed or transcoded
await upload(result.output!.path ?? result.output!.blob);
await result.output!.release();

// A preset, or a preset with changes.
VideoNormalizationRequest(input: input, preset: VideoPreset.balanced);
VideoNormalizationRequest(
  input: input,
  preset: VideoPreset.custom,
  configuration: VideoNormalizationConfiguration.balanced.copyWith(maxFrameRate: 25),
  targetSizeBytes: 20 * 1000 * 1000,
);

// Progress and cancellation.
normalizer.progress(request.id).listen((p) => print('${p.stage.name} ${p.fraction}'));
await normalizer.cancel(request.id);       // completes when the engine has stopped

// Capabilities.
final caps = await normalizer.capabilities();
if (!caps.isSupported) print('Missing: ${caps.missingCapabilities}');
print(caps.supportsHdrToSdrToneMapping);

// Errors are typed.
try {
  await normalizer.normalize(request);
} on NormalizationCancelled {
  // the user changed their mind
} on BrowserCapabilityError catch (e) {
  print(e.missing);
} on VideoNormalizationException catch (e) {
  report(e.code, e.message, e.details);
}

// Several videos, one after the other.
final batch = normalizer.normalizeAll(requests);
batch.progress.listen((p) => print('${p.finished}/${p.total} ${p.fraction}'));
for (final item in await batch.done) { /* item.result or item.error */ }
```

More: [`packages/video_normalizer/README.md`](../packages/video_normalizer/README.md).

## 9. Test results

### Unit tests

| Suite | Result |
|---|---|
| `video_normalizer_platform_interface` (Dart) | 256 passed, 0 failed |
| `video_normalizer` (Dart, fake platform) | 83 passed, 0 failed |
| `video_normalizer_web` (Dart, pure parts) | 30 passed, 0 failed |
| Android (Kotlin, JVM) | 56 passed, 0 failed |
| Web worker (TypeScript, Node) | 11 passed, 0 failed |
| iOS (XCTest, 38 tests written) | **Not tested** |

`flutter analyze`: no issues. `dart format`: 74 files, 0 changed. ktlint: no
findings.

### Android, emulator

| Run | Result | Status |
|---|---|---|
| Full suite, API 34, debug (last run at M3) | all tests passed in 11:58; ffprobe 33 of 33; 0 codecs held; total PSS median 307 MB, peak 351 MB (M1 measurement), flat across 20 transcodes | **Integration tested** |
| Extensions suite, API 34, debug (M4) | 16 tests passed; ffprobe 15 of 15; 0 codecs held; PSS median 272 MB, peak 324 MB | **Integration tested** |
| Release build (R8), API 34, at the final code (M5) | 11 of 11 steps; ffprobe 6 of 6; 0 load failures or crashes | **Integration tested** |
| Release build, API 35 with 16 KB pages (M1) | 11 of 11 steps; ffprobe 6 of 6 | **Integration tested** |
| App built from the unmodified Flutter template with KGP, smoke suite (M1) | 5 of 5; ffprobe 3 of 3 | **Integration tested** |
| Every transcoded output | H.264 Main at or below Level 3.1 (4.0 where asked), at most the preset's size and 30 fps, `yuv420p`, BT.709, AAC-LC, upright, `[ftyp moov mdat]`, duration within 8 ms | **Integration tested** (ffprobe) |

### Web

| Run | Result | Status |
|---|---|---|
| Chrome 158, full suite | 38 tests passed; ffprobe 28 of 28 | **Verified on device/browser** |
| Chrome 158, web-only suite | 6 tests; ffprobe 4 of 4 | **Verified on device/browser** |
| Chrome 158, browser unit tests | 9 tests | **Verified on device/browser** |
| Chrome 158, HDR suite | 2 tests; ffprobe 2 of 2 | **Verified on device/browser** |
| Chrome 158, extensions suite | 16 tests; ffprobe 15 of 15 | **Verified on device/browser** |
| Chrome 158, release build, smoke suite | 5 tests; ffprobe 3 of 3 | **Verified on device/browser** |
| Edge 158, smoke suite | 5 tests; ffprobe 3 of 3 | **Verified on device/browser** |
| Firefox 161, capability gate | refused with `browser_capability_missing` (no AAC encoder) before any work | **Verified on device/browser** |
| Worker lifetime and frames | one worker per job, 0 afterwards; 3 600 of 3 600 frames of a 2-minute source decoded and encoded, 0 left open | **Verified on device/browser** |
| Memory, 40 jobs | GPU and renderer processes flat; the browser process returns to its starting level after a garbage collection | **Verified on device/browser** |
| `flutter test --platform chrome` | the runner stalls before any test, for every package | **Blocked** |

### iOS

Nothing ran. `swiftc -frontend -parse` (Swift 6.4.3 on Windows) accepts all
21 Swift files; a type check was **Blocked** by the missing C headers of
Visual Studio. **Not tested.**

## 10. Android builds: AGP 8 and 9, Kotlin, 16 KB

| Configuration | AGP / Gradle / Kotlin | Release APK | Release AAB | 16 KB check |
|---|---|---|---|---|
| Built-in Kotlin, no KGP | 9.5.3 / 9.6.0 / 2.4.10 in AGP | **Built**, 45.7 MB | **Built**, 47.4 MB | pass |
| Unmodified Flutter template with KGP | 9.3.1 / 9.5.0 / KGP 2.4.20 | **Built** | **Built** | pass |
| Built-in Kotlin switched off, Flutter applies KGP | 9.5.3 / 9.6.0 / KGP 2.4.10 | **Built** | **Built** | pass |
| AGP 8 | 8.13.2 / 8.13 / KGP 2.3.21 | **Blocked** | **Blocked** | – |

* **AGP 8 is Blocked by Flutter, not by the plugin**: Flutter 3.50.1 refuses
  Gradle below 9.3.1, and its own Gradle plugin fails on AGP 8 before any
  plugin project is configured (D-006, logs in `docs/logs/M0`). The plugin's
  branch for AGP below 9 is **Implemented**, **Not tested**.
* **Kotlin**: the plugin's Gradle script applies only `com.android.library`,
  names no Kotlin version and never applies Kotlin twice; it detects at
  configuration time whether AGP brings Kotlin. All three AGP 9 variants
  build from the same script. **Built.**
* These three were built at M1. Since then no Gradle script and no consumer
  project changed, only two Kotlin files; the matrix was not rebuilt at the
  final commit for lack of disk space. The release build of the main example
  was rebuilt and run at the final code (section 9).
* **16 KB**: the plugin contributes no native library. The example's APK and
  AAB contain only `libflutter.so` and `libapp.so`; all are aligned to at
  least 16 KB, `zipalign -c -P 16` succeeds, and the release build starts and
  normalizes on an API 35 emulator with 16 KB pages. **Built** and
  **Integration tested**; a physical 16 KB device: **Not tested**.
  `tool/check_16kb.py` is there for checking an app's own artifacts.

## 11. Compatibility

The full matrix is [`COMPATIBILITY.md`](COMPATIBILITY.md). In brief:

| | Minimum | Toolchain used | Run on |
|---|---|---|---|
| Flutter / Dart | 3.47.6 / 3.13 since 0.1.1 (3.50.0 / 3.14.0 in 0.1.0) | 3.50.1 / 3.14.0 for everything; 3.47.6 / 3.13.5 for analysis, unit tests and smoke suites | – |
| Android | API 24 | AGP 9.3.1 to 9.5.3, Gradle 9.5.0 to 9.6.0, JDK 21, Media3 1.11.1, `compileSdk` 36 | emulators: API 34, API 35 (16 KB). API 24 to 33: **Not tested** |
| iOS | 15.0 | Swift tools 5.9; Xcode: none here | nothing |
| Web | a browser with the features of `WEB_BROWSERS.md` section 2 | Chrome 158, Edge 158, Firefox 161; mediabunny 1.66.5 | Chrome 158 and Edge 158 on Windows 11 |

Inputs that ran: MP4, MOV, WebM; H.264, HEVC (8-bit on Android; 8 and 10-bit
with a hardware decoder in Chrome), VP8, VP9; AAC, PCM, Opus, Vorbis, AAC 5.1.

## 12. Known limitations

* iOS has never been built or run.
* Android: HDR tone mapping **Blocked**; only software encoders exercised; the
  High profile and API 24 to 33 **Not tested**; no physical device.
* Web: one machine; no AAC encoder means no service (Firefox on Windows,
  probably Chrome on Linux); HEVC needs a hardware decoder; at most
  1920x1080 and 4 GiB; no `destination`; a released Blob is freed by the
  browser's garbage collector, not at once; the HDR conversion is the
  browser's and was not judged by eye.
* A target file size depends on the encoder's rate control: 95 % of the
  target in Chrome, 131 % with the emulator's software encoder (reported).
* Only one video and one audio track are kept.
* `MetadataPolicy.preserve` does not carry metadata through processing.
* The last one or two audio frames can be lost on Android when audio is
  re-encoded (up to 29 ms; within tolerance).
* Jobs live in the app's process: no foreground service, no wake lock.
* Sources of 30 minutes or 2 GB were never run, on any platform.
* AGP 8 and Flutter older than 3.47.6 are **Unsupported**. With Flutter 3.47.6 only the
  analysis, the unit tests and the smoke suites were run.

## 13. Dependencies and licences

[`DEPENDENCIES.md`](DEPENDENCIES.md). Shipped: `plugin_platform_interface`,
`meta`, `web` (BSD-3-Clause); Media3 1.11.1 with Guava and
kotlinx-coroutines (Apache-2.0); mediabunny 1.66.5 inside the web worker
(MPL-2.0, unmodified, with notice and licence text in the package). No
FFmpeg, no native library, no WebAssembly. ffmpeg and ffprobe were used on
the development machine only, for fixtures and for checking outputs.

## 14. Publishing

`dart pub publish --dry-run` on a clean tree
(`docs/logs/M5/publish_dry_run_with_repository.txt`):

| Package | Archive | Result |
|---|---|---|
| `video_normalizer_platform_interface` | 69 KB | 0 warnings, exit code 0 |
| `video_normalizer_android` | 65 KB | 0 warnings, exit code 0 |
| `video_normalizer_ios` | 48 KB | 0 warnings, exit code 0 |
| `video_normalizer_web` | 218 KB | 0 warnings, exit code 0 |
| `video_normalizer` | 148 KB | 0 warnings, exit code 0 |

Status: **Built**. The acceptance criterion "passes for every package" is
met. Every pubspec names
`https://github.com/MustafaGaber/video_normalizer/tree/main/packages/<package>`
as its repository, which assumes the code is on the `main` branch of that
repository when the packages are published. Before the owner supplied the
address, the dry run ended with one warning per package for the missing
field (`docs/logs/M5/publish_dry_run.txt`).

**Published on 2026-12-01**, at the owner's request and as a normal release
(not a pre-release), version 0.1.0 of all five packages, from commit
`e704159` on `main`:

* <https://pub.dev/packages/video_normalizer>
* <https://pub.dev/packages/video_normalizer_platform_interface>
* <https://pub.dev/packages/video_normalizer_android>
* <https://pub.dev/packages/video_normalizer_ios>
* <https://pub.dev/packages/video_normalizer_web>

pub.dev lists Android, iOS and the web as supported platforms. The iOS
package has never been compiled; its README and changelog say so. A published
version cannot be removed, only retracted.

Checked from the consumer's side on the same day: a fresh `flutter create` app outside this
repository, with `video_normalizer: ^0.1.0` from pub.dev, resolves all five packages at
0.1.0, builds for the web (the worker script in the build is byte-identical to the one in
this repository) and builds a debug APK for Android. **Built.** The app was not run.

## 15. What remains

In order of what it would change most:

1. **Run the iOS plan** on a Mac ([`handoff/IOS.md`](handoff/IOS.md)): build,
   38 XCTests, the integration suites, an iPhone.
2. **Run the Android device plan**
   ([`handoff/ANDROID_DEVICES.md`](handoff/ANDROID_DEVICES.md)), first T2 (HDR
   tone mapping) and T10 (High Quality, target size with a hardware
   encoder), on a low-end phone and on one that records HDR.
3. **Run the browser plan** ([`handoff/BROWSERS.md`](handoff/BROWSERS.md)):
   Chrome on macOS, Linux and Android; Safari.
4. Push the branch to `https://github.com/MustafaGaber/video_normalizer` and merge it
   to `main`, so that the repository links in the pubspecs resolve.
5. Long recordings: the 30-minute and 2 GB fixtures (`make_fixtures.py
   --large`) on every platform; they were never generated here for lack of
   disk space.
6. Decide whether iOS and the web should stay listed in `platforms:` of a
   first published version, or be published as previews: one is unverified,
   the other verified on one machine.

## 16. After the report: version 0.1.1

Added on 2026-12-02. Version 0.1.1 lowers the minimum SDK to Flutter 3.47.6
and Dart 3.13, at the owner's request, with no code change. Before it was
published, the packages were analyzed, unit-tested (256 + 83 + 30 passed) and
smoke-tested with Flutter 3.47.6 in Chrome (debug and release builds) and on
the Android emulator from an app created by that Flutter version. The table
is in [`COMPATIBILITY.md`](COMPATIBILITY.md), section 2.3; the decision is
D-072. Everything else in this report was measured with Flutter 3.50.1.
