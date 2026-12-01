# Changelog

All packages of this repository are versioned together. Each package also has
its own `CHANGELOG.md`, which is what pub.dev shows.

What "works" means for each platform is in
[`docs/COMPATIBILITY.md`](docs/COMPATIBILITY.md); the short version is at the
end of each entry.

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

- Flutter older than 3.50 and AGP 8.x (Flutter 3.50.1 itself requires AGP 9).
- FFmpeg on any platform, and any upload to a transcoding service: by design.
- On the web: outputs above 1920x1080 or 4 GiB, a `destination` path,
  browsers without an H.264 and an AAC encoder.
