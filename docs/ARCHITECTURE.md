# Architecture

`video_normalizer` takes a video a user picked and produces a standardized MP4
(H.264 + AAC-LC, SDR 8-bit, at most 720p30 by default) that plays on current and
older Android and iOS devices, entirely on-device or in-browser.

This document describes the design. What has actually been built and tested is
tracked in [`STATUS.md`](STATUS.md) and [`COMPATIBILITY.md`](COMPATIBILITY.md);
every choice that the brief left open is justified in
[`DECISIONS.md`](DECISIONS.md) (referenced below as D-nnn).

## 1. Repository layout

```
/                                   pub workspace root (not published)
  packages/
    video_normalizer/               app-facing package: facade, pipeline, queueing
      example/                      example app; also the AGP 9 + built-in Kotlin consumer
    video_normalizer_platform_interface/
                                    models, errors, decision engine, settings resolver,
                                    platform contract, Pigeon definition + Dart channel code
    video_normalizer_android/       Kotlin + Media3 Transformer
    video_normalizer_ios/           Swift + AVFoundation (SwiftPM and CocoaPods)
    video_normalizer_web/           Dart interop + worker bundle (WebCodecs)
  example_agp8/                     consumer fixture: AGP 8.x + Kotlin Gradle Plugin
  example_agp9/                     pointer to packages/video_normalizer/example
  example_agp9_kgp/                 consumer fixture: unmodified Flutter template (AGP 9 + KGP)
  tool/                             fixture generation, output validation, 16 KB check, harness
  docs/                             this documentation, handoff plans, logs
```

It is a federated plugin with pub workspace resolution (one lockfile, no melos).
Apps add a single dependency, `video_normalizer`.

## 2. Layering

```
 app code
    │   VideoNormalizer.instance.normalize(request) / progress(id) / cancel(id) / inspect / capabilities
    ▼
 video_normalizer (Dart)
    ├─ VideoNormalizer            public facade (singleton)
    ├─ NormalizationPipeline      analyze → decide → resolve → process → validate → report
    ├─ TaskRegistry               per-request state machine, cancellation, timeouts
    └─ ProgressHub                per-id streams, 4 Hz throttling, ETA
    ▼
 video_normalizer_platform_interface (Dart, no dart:io / package:web in shared code)
    ├─ models                     VideoInput, VideoOutput, VideoInfo, VideoCapabilities,
    │                             configuration, presets, request, result, progress
    ├─ errors                     sealed VideoNormalizationException hierarchy + code mapping
    ├─ DecisionEngine             skip / remux / transcode, with reasons          (pure Dart)
    ├─ EncoderSettingsResolver    dimensions, frame rate, bitrate, profile, level (pure Dart)
    ├─ TargetSizePlanner          bitrate from target size, tier step-down        (pure Dart)
    ├─ VideoNormalizerPlatform    the contract platform packages implement
    └─ PigeonVideoNormalizer      contract → Pigeon host API (Android and iOS)
    ▼                                     ▼                                ▼
 video_normalizer_android         video_normalizer_ios             video_normalizer_web
 Kotlin, Media3 Transformer       Swift, AVAssetReader/Writer      Dart + Web Worker, WebCodecs
```

The **decision engine and the settings resolver exist once, in Dart**, so the
three platforms cannot drift apart and the rules are unit-testable without a
device (D-008). A platform implementation is deliberately dumb about policy: it
*analyzes* a source, *reports capabilities*, and *executes a fully specified
job* (remux or transcode, then validate).

### Why validation is native

The job a platform executes is "process, then validate, then publish".
Validation runs natively, inside the same job, before the file is renamed to its
final name. A partially written or non-conforming file is therefore never
exposed, even if the Flutter engine that started the job has gone away.

## 3. Responsibilities, one class each

| Responsibility | Dart | Android (Kotlin) | iOS (Swift) | Web |
|---|---|---|---|---|
| Public facade | `VideoNormalizer` | – | – | – |
| Batches | `VideoNormalizationBatch` | – | – | – |
| Configuration and presets | `VideoNormalizationConfiguration`, `VideoPreset` | – | – | – |
| Input / output abstraction | `VideoInput`, `VideoOutput` | `InputSource` | `InputSource` | `WebVideoOutput` |
| Platform contract | `VideoNormalizerPlatform` | `HostApiImpl` | `HostApiImpl` | `VideoNormalizerWeb` |
| Capability detection | `VideoCapabilities` | `CapabilityProbe` | `CapabilityProbe` | `CapabilityDetector`, `BrowserEnvironment` |
| Media analysis | `VideoInfo` | `MediaAnalyzer`, `Mp4BoxScanner`, `CodecConfigParser`, `FrameRateEstimator` | `MediaAnalyzer` | `analyze.ts`, `boxes.ts`, `codec_config.ts`, `frames.ts` (worker) |
| Decision engine | `DecisionEngine` | – | – | – |
| Encoder-settings resolver | `EncoderSettingsResolver`, `TargetSizePlanner` | `EncoderSettingsVerifier` (live encoder check) | `EncoderSettingsVerifier` | `isConfigSupported` checks in `pipeline.ts` (worker) |
| Transcoding engine | – | `TransformerEngine` | `AssetTranscoder`, `PassthroughRemuxer` | `pipeline.ts`, `sps.ts` (worker) |
| Progress events | `ProgressHub`, `VideoProcessingProgress` | `ProgressEmitter` | `ProgressEmitter` | worker messages |
| Task registry / cancellation | `TaskRegistry` | `JobRegistry` (process-wide), `NormalizationJob` | `JobRegistry`, `NormalizationJob` | `JobQueue`, `WorkerSession` |
| Fast-start | – | `FastStartRelocator` | `AVAssetWriter.shouldOptimizeForNetworkUse` | `faststart.ts`, `blob_sink.ts` (worker) |
| Output validation | – | `OutputValidator` | `OutputValidator` | re-read in the worker, compared by `OutputValidator` (Dart) |
| Temp-file management | – | `TempFileManager` | `TempFileManager` | none: `WebVideoOutput` owns a `Blob` |
| Error mapping | `VideoNormalizationException.fromCode` | `ErrorMapper` | `ErrorMapper` | `errors.ts` |

There is no single "plugin class that does everything": the plugin entry point
on each platform only wires the generated Pigeon API to these classes.

## 4. Pipeline

Every request runs the same stages on every platform.

```
initializing ─► analyzing ─► preparing ─► transcoding │ remuxing ─► finalizing ─► validating ─► completed
                                 │                                                    │
                                 └─► (skip: no processing) ───────────────────────────┘
                 any stage ─► cancelled │ failed
```

1. **Analyze** — the platform reads the real streams (never the file extension)
   and returns a `VideoInfo`. Unknown fields are `null`, never defaulted.
   Missing, unreadable, empty or zero-duration inputs fail here with
   `invalid_input`, before any codec exists.
2. **Decide** — `DecisionEngine` compares `VideoInfo` with the configuration:

   | Finding | Action |
   |---|---|
   | Stream-level violation (container, codec, profile, level, dimensions, frame rate, bit depth/HDR, audio codec or layout, extra tracks) or `SkipPolicy.alwaysTranscode` | **transcode** |
   | Streams compliant, container needs rewriting (metadata to strip, or `moov` after `mdat`) | **remux** |
   | Fully compliant | **skip** |

   The decision carries machine-readable reasons. `SkipPolicy.analyzeOnly`
   returns it without producing output.
3. **Resolve** — `EncoderSettingsResolver` computes output dimensions, frame
   rate, bitrate, profile and level (section 6), optionally constrained by a
   target file size. The platform then confirms the result against the *live*
   encoder before any decoding starts; an unsupported combination raises
   `encoder_configuration_unsupported`. The only automatic adjustment is a
   documented, reported one: the highest supported H.264 level at or below the
   target (D-022).
4. **Process** — skip, remux, or transcode. Audio is re-encoded only when it is
   not already compliant.
5. **Validate** — the platform reopens its own output with its own reader and
   compares it with the resolved settings. Any mismatch deletes the file and
   raises `output_validation_failed` listing the differing fields.
6. **Report** — `VideoNormalizationResult` with the action taken, source and
   output info, statistics and warnings.

## 5. Platform backends

### Android — Media3 Transformer 1.11.1

* `Transformer` on a dedicated `HandlerThread`; the main looper is used only
  for channel replies and event delivery.
* Input through `MediaItem.fromUri` for both `file://` and `content://`; a
  content URI is never copied to a temp file to obtain a path.
* Profile and level are checked against `MediaCodecList` first. The video
  encoder is then created by `VerifiedVideoEncoderFactory` with exactly those
  values (bitrate, profile, level, I-frame interval, `maxBFrames`): Media3's
  `DefaultEncoderFactory` replaces the profile with High where the encoder
  offers it (D-073). It still encodes the audio, with fallback **disabled**.
* Decoders through `SourceDecoderFactory`, which hands a Dolby Vision stream
  to an HEVC or H.264 decoder as plain HEVC or H.264 (D-074).
* Resolution through `Presentation`; frame-rate reduction through
  `FrameDropEffect`; HDR input through
  `Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_OPEN_GL`.
* Output through `InAppMp4Muxer`; its `MetadataProvider` hook is where
  location and device metadata are removed. The muxer writes the index
  (`moov`) last. `FastStartRelocator` then moves it in front of the media data
  in place and corrects the chunk offsets, for every output: Media3's own
  "streamable" mode only works while the index fits into 400 000 bytes, about
  seven minutes of video (D-039).
* Portrait output is encoded upright (`setPortraitEncodingEnabled(true)`), with
  rotation metadata as a reported fallback when the encoder rejects the
  portrait size (D-021).
* Progress from `Transformer.getProgress` polled at 4 Hz;
  `PROGRESS_STATE_UNAVAILABLE` maps to `fraction = null`.
* Dependencies: `media3-transformer`, `media3-effect`, `media3-common` only.
  Media3 1.11.1 ships **no native libraries** (verified by listing the AARs).

### iOS — AVFoundation (implemented, never compiled or run)

* `AVAssetReader` + `AVAssetWriter`, each job on its own serial
  `DispatchQueue` (D-049); `AVAssetReaderVideoCompositionOutput` with an
  `AVMutableVideoComposition` that applies `preferredTransform` and the
  resolved render size, so the output is upright with an identity transform.
* Frame times are taken from the source track
  (`sourceTrackIDForFrameTiming`); frame-rate reduction drops frames at the
  reader output and never resamples (D-046).
* Writer settings carry the resolved profile/level, average bitrate, 2 s
  keyframe interval, frame reordering off where the preset asks for zero
  B-frames, and BT.709 colour properties. The composition is given the same
  colour properties, which is what converts HDR to SDR.
* Settings are confirmed with `AVAssetWriter.canApply` before reading starts.
* Audio: `AVAssetReaderAudioMixOutput` to PCM and an AAC writer input, or
  compressed samples straight through (`nil` settings on both sides).
* Fast-start through `shouldOptimizeForNetworkUse`.
* Remux through `AVAssetExportSession` with
  `AVAssetExportPresetPassthrough`, after checking that MP4 is among the
  compatible file types.
* Analysis through `AVURLAsset` and a Swift port of the Android box scanner
  and codec-configuration parser, so both platforms describe a file alike.
* Same Pigeon contract as Android, generated from the same definition file.
* What could not be verified is listed in `handoff/IOS.md`, together with an
  item-by-item comparison with Android.

### Web — WebCodecs in a dedicated worker (Chromium only)

* One dedicated Web Worker per request does all media work; the Dart side
  posts messages and receives progress and results. The worker is terminated
  when its request is answered, fails or is cancelled (D-056).
* The worker is TypeScript (`packages/video_normalizer_web/worker`), bundled
  with esbuild into one package asset. Containers are read and written with
  mediabunny (D-054); the video encoder is driven directly, so that its
  configuration is exactly the documented one (D-055). No FFmpeg.wasm.
* The output is a `Blob`, assembled from 4 MiB pieces; the index is moved to
  the front by recomposing the Blob (D-057).
* A browser without the required features receives
  `browser_capability_missing` before any work starts. The check is made on
  features, not on the browser's name (D-061).
* What was verified, in which browser, is in `WEB_BROWSERS.md`.

## 6. Output specification

| Property | Compatibility (default) | Balanced | High Quality |
|---|---|---|---|
| Container | MP4, `moov` before `mdat` | same | same |
| Video | H.264 Main, Level 3.1 | H.264 Main, Level 3.1 | H.264 High, Level 4.0 |
| Max resolution | 1280×720 | 1280×720 | 1920×1080 |
| Max frame rate | 30 fps | 30 fps | 30 fps |
| Colour | SDR, BT.709, 8-bit 4:2:0 | same | same |
| Keyframe interval | 2 s | 2 s | 2 s |
| B-frames | 0 | 0 | encoder default |
| Audio | AAC-LC, mono/stereo as source | same | same |
| Audio bitrate | 96 kbps mono / 128 kbps stereo | same | 160 kbps stereo |
| Bits per pixel per frame | 0.08 | 0.10 | 0.14 |

Rules implemented by `EncoderSettingsResolver`:

* **Dimensions** — scale so the long edge and the short edge both fit the
  preset's limits, whichever binds first; never upscale; round down to even
  numbers. 1080×1920 becomes 720×1280.
* **Frame rate** — above 30 fps the source is decimated by the smallest integer
  that brings it to 30 fps or below while staying at 24 fps or above
  (60 → 30, 59.94 → 29.97, 50 → 25, 120 → 30); otherwise frames are dropped by
  timestamp towards 30 fps. Timestamps are never rewritten (D-017).
* **Bitrate** — `bpp × width × height × fps`, raised to the 300 kbps floor,
  then capped at the source video bitrate when that is known (D-018).
* **Audio** — passed through when already AAC-LC, mono or stereo, at most
  48 kHz; otherwise re-encoded at 48 kHz, or 44.1 kHz when the source is
  44.1 kHz (D-019).

Details and worked examples: [`PRESETS.md`](PRESETS.md).

## 7. Public API

```dart
final request = VideoNormalizationRequest(
  input: VideoInput.file(pickedPath),
  preset: VideoPreset.compatibility,
);

final sub = VideoNormalizer.instance
    .progress(request.id)
    .listen((p) => debugPrint('${p.stage} ${p.fraction}'));

final result = await VideoNormalizer.instance.normalize(request);
// result.action, result.output.path / result.output.blob, result.statistics

await VideoNormalizer.instance.cancel(request.id);
final info = await VideoNormalizer.instance.inspect(VideoInput.file(pickedPath));
final caps = await VideoNormalizer.instance.capabilities();
```

Types: `VideoNormalizer`, `VideoInput`, `VideoOutput`,
`VideoNormalizationRequest`, `VideoNormalizationConfiguration`, `VideoPreset`,
`SkipPolicy`, `MetadataPolicy`, `HdrFallback`, `VideoNormalizationResult`,
`VideoNormalizationDecision`, `VideoInfo`, `VideoCapabilities`,
`VideoProcessingProgress`, `VideoProcessingStage`, and the sealed
`VideoNormalizationException` hierarchy ([`ERRORS.md`](ERRORS.md)).

API rules:

* Null-safe, strongly typed, immutable models; no dependency on widgets or any
  state-management package.
* Every request has a unique id. Progress streams are per id and never
  interleave.
* Shared Dart code imports neither `dart:io` nor `package:web`; platform types
  (`Blob`, `File`) are reached through conditional imports.

## 8. Channel design

One Pigeon definition file
(`video_normalizer_platform_interface/pigeons/messages.dart`) generates the
Dart side, the Kotlin side and the Swift side, so Android and iOS share one
contract by construction (D-007).

```
@HostApi  VideoNormalizerHostApi
    inspect(input)                 → VideoInfo            (asyncCallback)
    getCapabilities()              → Capabilities         (asyncCallback)
    runJob(spec)                   → JobResult            (asyncCallback; completes when the job ends)
    cancelJob(requestId)           → bool                 (asyncCallback; completes after cleanup)
    setMaxConcurrentJobs(n)
    cleanupTemporaryFiles()        → int
    releaseOutput(path)
@EventChannelApi  VideoNormalizerEventApi
    progressEvents()               → stream of ProgressEvent (all request ids)
```

`@asyncCallback` is used instead of `@async` because Pigeon 30 turns `@async`
into Kotlin `suspend` functions, which would add a coroutines dependency the
plugin does not otherwise need.

Errors cross the channel as `FlutterError(code, message, details)` with one of
the stable codes in [`ERRORS.md`](ERRORS.md). The Dart side maps each code to
one sealed subclass; an unknown code becomes `InternalError` and is treated as
a bug.

## 9. Concurrency, cancellation and multiple engines

* **Process-wide registry.** Native job state lives in a singleton
  (`JobRegistry`) keyed by request id, not in the plugin instance. Several
  Flutter engines (add-to-app, background isolates) share it.
* **FIFO scheduling.** One job runs at a time by default; the maximum is
  configurable up to 2. Further jobs wait in arrival order. The limit is
  enforced natively because the reason for it — codec instances and memory on
  low-end devices — is per process, not per engine (D-009).
* **Engine detach** removes that engine's event sink and nothing else. Running
  jobs continue and clean up after themselves.
* **Cancellation** stops the native task, waits for it to terminate, deletes
  the partial output, releases codecs, and only then completes the pending
  `normalize()` future with `cancelled`. Cancelling an unknown or finished id
  returns `false`.
* **Progress** comes only from the engine itself (Transformer progress, writer
  sample timestamps, decoded-frame timestamps). No time-based estimates.
  Delivery is throttled to 4 events per second per request; terminal events are
  never dropped (D-023).

## 10. Files

| Platform | Inputs | Output |
|---|---|---|
| Android | absolute path; `content://` URI (opened through `ContentResolver`) | `cacheDir/video_normalizer/<id>.mp4` or caller destination |
| iOS | `file://` URL, including security-scoped URLs | `NSTemporaryDirectory()/video_normalizer/<id>.mp4` or caller destination |
| Web | `File`, `Blob` | `Blob`; `download(fileName)`; no fake path |

* The source is never modified or deleted. A destination equal to the source is
  rejected.
* Work is written to `<name>.part` and renamed only after validation.
* Free space is checked before starting (1.5 × estimated output size).
* `cleanupTemporaryFiles()` removes leftovers from earlier runs.
* When the decision is *skip*, the result's output is the source itself
  (`VideoOutput.isSourceFile == true`); nothing is copied (D-024).

## 11. Android build strategy

The plugin's `build.gradle.kts`:

* applies only `com.android.library` in its `plugins {}` block and has no
  `buildscript {}` block;
* reads the consumer's AGP version from `androidComponents.pluginVersion` and
  the `android.builtInKotlin` property, and applies the Kotlin Gradle Plugin
  only when AGP's built-in Kotlin is not in effect *and* nothing has applied it
  already (recent Flutter Gradle plugins do so themselves);
* never names a Kotlin version;
* compiles against SDK 36 with `minSdk` 24 and Java 17 source/target levels.

Consumer configurations built in this repository are listed in
[`ANDROID_BUILD.md`](ANDROID_BUILD.md). Flutter 3.50.1 itself rejects AGP below
9.1.1 unless `--android-skip-build-dependency-validation` is passed; how that
affects the AGP 8.x requirement is recorded there and in D-006.

16 KB page-size compliance is checked on built artifacts with
`tool/check_16kb.py` (zip alignment and ELF `LOAD` segment alignment).

## 12. Testing strategy

| Layer | What it proves | Where it runs |
|---|---|---|
| Dart unit tests with a fake platform | configuration, presets, resolver, decision engine, error mapping, progress isolation, cancellation state machine | `flutter test` |
| Kotlin unit tests | box scanner, codec configuration parsers, frame-rate estimator, fast-start relocator | Gradle `testDebugUnitTest` |
| Android integration tests | every fixture through the real Transformer pipeline, cancellation, leaks, concurrency, long recordings, playback of every output | `tool\run_android_integration.ps1` (`flutter drive`) on the API 34 emulator |
| Android release check | the R8-shrunk release build, driving itself: transcode, remux, skip, error, cancellation | `tool\run_android_release_check.ps1` on the API 34 and the 16 KB emulator (D-040) |
| Consumer builds | release APK and AAB per AGP/Kotlin configuration, 16 KB alignment of every `.so` | `tool\build_android_examples.ps1`, `tool/check_16kb.py` |
| Host-side validation | container, codec, profile, level, size, frame rate, audio, duration, rotation, box order, index size, metadata | `tool/validate_output.py` (ffprobe) |
| Web integration tests | capability detection, fixtures through WebCodecs, worker lifecycle | `flutter drive -d chrome` |
| iOS XCTest | same assertions as Android | **not runnable here**; `docs/handoff/IOS.md` |

Fixtures are generated by `tool/make_fixtures.ps1` / `.sh` with ffmpeg and are
not committed. The integration tests fetch fixtures from, and send outputs to,
a small local server (`tool/fixture_server.py`) so that the same harness serves
the emulator and the browser (D-026).

ffmpeg and ffprobe are development tools only. They are never bundled, never a
runtime dependency, and never invoked by the package.

## 13. Risks

| Risk | Impact | Mitigation |
|---|---|---|
| Emulator codecs are all software | Hardware-encoder quirks (level written to the SPS, portrait sizes, bitrate control) are invisible here | Live capability checks before encoding; native validation of every output; device handoff plan |
| HDR tone mapping needs a GL extension (`EXT_YUV_target`) that emulators lack | **Materialised in M1:** HDR → SDR is unverifiable on this machine, in both GPU modes | Typed `hdr_conversion_unsupported`; explicit opt-in fallback; both verified. Tone mapping itself: device handoff plan, T2 |
| Flutter 3.50.1 does not support AGP 8.x | **Materialised in M0:** not buildable even with the bypass flag | Recorded as Blocked with the exact errors; three AGP 9 configurations are built instead (D-006) |
| Media3's muxer cannot guarantee fast-start | **Found in M1:** the index ends up last for recordings over about seven minutes | The plugin moves the index itself for every output (D-039) |
| No macOS | iOS cannot be compiled | Swift written against documented APIs, reviewed against Android item by item, status never above *Implemented / Not tested* |
| WebCodecs differences between Chromium versions and devices | Encoder config may be rejected at run time | `isConfigSupported` before starting; typed capability error |
| Low disk space on the development machine | Limits emulator images and parallel builds | Sequential builds; one API level; recorded in `ENVIRONMENT.md` |
| Locale-dependent number formatting (`ar-EG` on this machine) | Corrupted config files or file names | Explicit locale in all native formatting; daemon locale pinned in the examples |
