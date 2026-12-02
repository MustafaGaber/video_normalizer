# Changelog

All packages of this repository are versioned together. Each package also has
its own `CHANGELOG.md`, which is what pub.dev shows.

What "works" means for each platform is in
[`docs/COMPATIBILITY.md`](docs/COMPATIBILITY.md); the short version is at the
end of each entry.

## 0.1.2 — 2026-12-02

Two failures reported from a phone with a MediaTek chipset. Both are in the
Android package; the other four packages are unchanged and versioned along.

### Fixed

- Android: every transcode failed with `output_validation_failed`
  ("videoProfile expected main, was high") on phones whose H.264 encoder
  offers the High profile. Media3's encoder factory replaced the requested
  profile with High. The plugin now configures the video encoder itself
  (D-073).

### Changed

- Android: a Dolby Vision recording on a device without a Dolby Vision
  decoder is handed to the HEVC or H.264 decoder as plain HEVC or H.264,
  without the Dolby Vision profile numbers Media3 passed along (D-074). This
  is meant to fix `transcoding_failed` (`ERROR_CODE_DECODING_FAILED`) for
  such recordings; it is not confirmed on an affected phone.
- Android: a video decoder that fails on a source outside its declared
  capabilities is reported as `unsupported_video_codec` with a reason,
  instead of `transcoding_failed` (D-075).

### Tested

- Kotlin unit tests: 65 passed (9 new). Dart: 256 + 83 + 30 passed.
- API 34 emulator, debug build: the full suite, with a new Dolby Vision
  fixture, all passed; ffprobe 35 of 35; no codec held afterwards. HDR suite:
  ffprobe 6 of 6. Release build (R8): release check 11 of 11 steps.
- Not tested: any phone. The emulator's encoder has no High profile, so it
  never showed the first failure and cannot show that it is gone; and the
  recording that failed to decode was not available. ktlint was not run.

## 0.1.1 — 2026-12-02

### Changed

- The minimum SDK is now Flutter 3.47.6 with Dart 3.13 (was Flutter 3.50 with
  Dart 3.14), in all five packages. No code changed.

### Verified with Flutter 3.47.6 / Dart 3.13.5

- `flutter analyze` and `dart format`: clean.
- Unit tests: 256 + 83 + 30, all passed.
- Web: the smoke suite in Chrome 158, as a debug and as a release build;
  ffprobe 3 of 3 each.
- Android: a fresh `flutter create` app of Flutter 3.47.6 (AGP 9.1.0, Gradle 9.3.1, Kotlin Gradle
  Plugin 2.4.0), debug build, smoke suite on the API 34 emulator: 5 of 5 tests, ffprobe 3 of 3.
  The repository's own example app does not build with Flutter 3.47.6, because its Gradle
  project uses AGP 9.5.3 with the new DSL; that is the example's set-up, not the plugin's.
- Not run with Flutter 3.47.6: the full suites, the extensions suite, the HDR
  suite, the release (R8) check, iOS. Flutter versions between 3.47.6 and
  3.50.1 were not run at all.

## 0.1.0 — 2026-12-01

First version. Published to pub.dev on 2026-12-01: all five packages.

### Added

- `video_normalizer`: `VideoNormalizer.instance` with `normalize()`,
  `normalizeAll()`, `inspect()`, `capabilities()`, `progress()`, `cancel()`,
  `setMaxConcurrentJobs()`, `cleanupTemporaryFiles()`.
- A standard output: MP4 with the index first, H.264 Main Level 3.1 at up to
  1280x720 and 30 fps, 8-bit SDR BT.709, AAC-LC, upright, validated before it
  is returned. Presets `compatibility` (default), `balanced`, `highQuality`,
  and custom configurations.
- Smart Skip: a source that already meets the specification is not touched;
  one that only needs its container rewritten is remuxed; everything else is
  transcoded. The result says which, and why.
- Location and device metadata are removed by default
  (`MetadataPolicy.stripLocation`).
- Target file size, with a quality floor: one resolution tier down at most,
  then `TargetSizeUnreachable` with the smallest achievable size.
- Batches: `normalizeAll()` processes a list of requests one after the other,
  with progress for the batch as a whole.
- Progress streams per request with real fractions from the engine, at most
  four events per second; cancellation that waits for the engine to stop.
- 22 stable error codes as a sealed exception hierarchy; warnings for every
  permitted deviation, so that nothing is substituted silently.
- Android: Jetpack Media3 Transformer 1.11.1; no native library; works with
  AGP 9's built-in Kotlin and with the Kotlin Gradle Plugin; 16 KB page sizes.
- iOS: AVFoundation (`AVAssetReader`, `AVAssetWriter`), Swift Package Manager
  and CocoaPods.
- Web: WebCodecs in a dedicated Web Worker, mediabunny 1.66.5 for containers;
  `Blob` in, `Blob` out.
- Tools: fixture generator, fixture server, ffprobe-based output validator,
  16 KB checker, run scripts for Android and Chrome.

### Status

| Platform | Status |
|---|---|
| Android | Integration tested on emulators (API 34; release build also on API 35 with 16 KB pages). Not tested on physical devices. HDR tone mapping could not run on the emulator |
| iOS | Implemented; never compiled or run (no Mac). Parsed with the Swift 6.4.3 front end only |
| Web | Verified in Chrome 158 on Windows 11 (all suites) and Edge 158 (smoke suite); Firefox 161 is refused up front, as designed. Not tested elsewhere |

### Not supported

- Flutter older than 3.47.6, and AGP 8.x (Flutter 3.50.1 itself requires AGP 9;
  Flutter 3.47.6's own template uses AGP 9.1.0).
- FFmpeg on any platform, and any upload to a transcoding service: by design.
- On the web: outputs above 1920x1080 or 4 GiB, a `destination` path,
  browsers without an H.264 and an AAC encoder.
