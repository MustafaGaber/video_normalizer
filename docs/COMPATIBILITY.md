# Compatibility matrix

What `video_normalizer` 0.1.0 was built with, what it ran on, what it accepts,
what it produces, and what is known not to work. Every claim carries one of
the status words defined in [`STATUS.md`](STATUS.md):

**Implemented** (code exists) · **Built** (compiled or packaged here) ·
**Unit tested** (tests without a device) · **Integration tested** (ran end to
end on an emulator or in Chrome here) · **Verified on device/browser** (a
physical device or a named real browser) · **Not tested** (could not be run
here; a handoff document says how) · **Unsupported** (deliberately not
provided) · **Blocked** (attempted and stopped by something outside this
project).

This document is updated at the end of every milestone. It currently reflects
**M5: release preparation, on top of M4 (extensions), M3 (web), M2 (iOS
written) and M1 (Dart core + Android)**. Raw output of every
command is under `docs/logs/`.

## 1. Platforms

| Platform | Backend | OS minimum | Native libraries | Status |
|---|---|---|---|---|
| Android | Jetpack Media3 Transformer 1.11.1; the index is moved to the front of the file by the plugin itself (`FastStartRelocator`, D-039) | Android 7.0 (API 24) | none | **Integration tested** on emulators: API 34 (debug and release builds) and API 35 with 16 KB pages (release build). Physical devices: **Not tested**, see [`handoff/ANDROID_DEVICES.md`](handoff/ANDROID_DEVICES.md) |
| iOS | AVFoundation: `AVAssetReader` + `AVAssetWriter` with a video composition; `AVAssetExportSession` pass-through for remuxing | iOS 15.0 | none | **Implemented**, **Not tested**. Written on Windows; never compiled, linked or run. See section 8 and [`handoff/IOS.md`](handoff/IOS.md) |
| Web | The browser's WebCodecs in a dedicated Web Worker; containers read and written with mediabunny 1.66.5; the index is moved to the front by recomposing the output `Blob` (D-054 to D-057) | A browser with the features listed in [`WEB_BROWSERS.md`](WEB_BROWSERS.md), section 2 | none (no WebAssembly either) | **Verified on device/browser** in Chrome 158 on Windows 11: every suite. Edge 158: smoke suite. Firefox 161: refused up front, as designed. Everything else: **Not tested**, see [`handoff/BROWSERS.md`](handoff/BROWSERS.md) |

## 2. Toolchain

| Component | Version used | Status |
|---|---|---|
| Flutter | 3.50.1, channel stable: everything in this document unless it says otherwise. The floor since 0.1.1 is `flutter: ">=3.47.6"` | 3.50.1: **Built**, **Integration tested**. 3.47.6: **Unit tested** and smoke suites **Integration tested**, section 2.3. Versions in between: **Not tested** |
| Dart | 3.14.0; since 0.1.1 the floor is `sdk: ^3.13.0` | **Unit tested** (256 + 83 + 30 tests) with Dart 3.14.0 and with Dart 3.13.5 |
| Flutter older than 3.47.6, Dart older than 3.13 | – | **Unsupported** (D-072): nothing older was tried |
| JDK | JetBrains Runtime 21.0.8 runs Gradle; the plugin compiles at Java 17 source and target level | **Built** |
| Pigeon | 30.0.4, development dependency of the platform interface only | **Built** |
| Media3 | 1.11.1: `media3-transformer`, `media3-effect`, `media3-common` | **Integration tested** |
| Android `compileSdk` / `minSdk` | 36 / 24 | **Built**; run on API 34 and 35 only |
| ktlint | 1.8.0, defaults | clean (`docs/logs/M1/ktlint.log`) |
| Swift | tools version 5.9 (`Package.swift`), Swift 5 language mode | **Implemented**, **Not tested**: no Swift compiler for Apple platforms here |
| Xcode | the version Flutter 3.50 requires | **Not tested** |
| iOS integration | Swift Package Manager (primary), CocoaPods podspec | **Implemented**, **Not tested** |
| mediabunny | 1.66.5, MPL-2.0, bundled unmodified into the worker; pinned exactly | **Verified on device/browser** (Chrome 158) |
| Worker build | Node.js 22.20.0, npm 11.0.0, esbuild 0.28.2, TypeScript 7.0.2: development only. The bundle (584 988 bytes) is checked in; using the plugin needs none of them | **Built**; a clean rebuild is byte-identical |
| `package:web` | ^1.1.0, with `dart:js_interop`; no `dart:html`, no `dart:js` | **Built** (DDC, dart2js profile and release) |
| Browsers | Chrome 158.0.8127.37, Edge 158.0.4370.45, Firefox 161.0; ChromeDriver 158.0.8127.37, geckodriver 0.37.1 | section 3 |
| WebAssembly build of the app (`flutter build web --wasm`) | – | **Not tested**; Flutter's dry run reported no obstacle |
| Host | Windows 11 Pro 10.0.26200, x64 | see [`ENVIRONMENT.md`](ENVIRONMENT.md) |

### 2.1 Android consumer configurations

Each configuration is built on its own by `tool\build_android_examples.ps1`
(`flutter build apk --release`, then `flutter build appbundle --release`, then
`tool/check_16kb.py` on both artifacts). A passing build of one says nothing
about another.

| Configuration | AGP | Gradle | Kotlin | Release APK | Release AAB | Run on a device |
|---|---|---|---|---|---|---|
| `agp9`: `packages/video_normalizer/example`. AGP's built-in Kotlin, new DSL, no Kotlin Gradle Plugin | 9.5.3 | 9.6.0 | 2.4.10 (built into AGP) | **Built** | **Built** | **Integration tested**: debug build, full suite, API 34; release build, release check, API 34 and API 35 (16 KB) |
| `agp9_kgp`: `example_agp9_kgp`. The unmodified `flutter create` template: built-in Kotlin off, KGP on the classpath | 9.3.1 | 9.5.0 | KGP 2.4.20 | **Built** | **Built** | **Integration tested**: debug build, smoke test, API 34 |
| `agp9_kotlin_off`: the canonical example built with `-Pandroid.builtInKotlin=false -Pandroid.newDsl=false`; Flutter's Gradle plugin applies its own KGP | 9.5.3 | 9.6.0 | KGP 2.4.10 (Flutter's default) | **Built** | **Built** | **Not tested** |
| `agp8`: `example_agp8` | 8.13.2 | 8.13 | KGP 2.3.21 | **Blocked** | **Blocked** | – |

**AGP 8.x is Blocked by Flutter, not by this plugin.** Flutter 3.50.1 requires
Gradle 9.3.1, AGP 9.1.1 and Kotlin 2.4.10 at least. `flutter build apk` stops
with `Your project's Gradle version (8.13.0) is lower than Flutter's minimum
supported version of 9.3.1`, and with the check skipped Flutter's own Gradle
plugin fails with `NoSuchMethodError: ...ApplicationExtension.getDefaultConfig()`
before any plugin project is configured. Logs: `docs/logs/M0/build_agp8.13.2_*.log`;
decision D-006. The AGP < 9 branch of the plugin's Gradle script is therefore
**Implemented**, **Not tested**.

Build times, artifact sizes and the exact command of every build are in
`docs/logs/M1/build_matrix.txt` and `build_*_release.log`.

### 2.2 What the plugin adds to an app

| | |
|---|---|
| Declared dependencies | `androidx.media3:media3-transformer`, `media3-effect`, `media3-common`, all 1.11.1 (Apache-2.0). `media3-container` is compile-only (D-032) |
| Arriving transitively through Media3 | `media3-muxer`, `-extractor`, `-container`, `-exoplayer`, `-datasource`, `-decoder`, `-database` 1.11.1; Guava 33.3.1-android; kotlinx-coroutines 1.9.0. The plugin's own code uses neither Guava nor coroutines |
| Kotlin | The consumer's. The plugin never names a Kotlin version |
| Native libraries (`.so`) | **None.** Neither the plugin nor any Media3 1.11.1 artifact contains one |
| Permissions | None |
| R8 / ProGuard rules | None needed. **Integration tested**: the R8-shrunk release build passes the release check |

### 2.3 The lower floor: Flutter 3.47.6 / Dart 3.13.5

Version 0.1.1 lowers the minimum SDK without changing code. What was run with
Flutter 3.47.6 (a second SDK, next to the installed 3.50.1), on 2026-12-01
and 12-02; logs in `docs/logs/M5/flutter_3.47.6/`:

| Check | Result | Status |
|---|---|---|
| `flutter pub get` with `sdk: ^3.13.0`, `flutter: ">=3.47.6"` | resolves; no direct dependency had to change | **Built** |
| `flutter analyze`, `dart format --set-exit-if-changed` | no issues; 74 files, 0 changed | **Built** |
| Unit tests | 256 + 83 + 30 passed, 0 failed | **Unit tested** |
| Web, release build (dart2js), smoke suite in Chrome 158 | 5 of 5 tests; ffprobe 3 of 3 | **Verified on device/browser** |
| Web, debug build (DDC), smoke suite in Chrome 158 | 5 of 5 tests; ffprobe 3 of 3 | **Verified on device/browser** |
| Android, a fresh `flutter create` app of Flutter 3.47.6 (AGP 9.1.0, Gradle 9.3.1, Kotlin Gradle Plugin 2.4.0, built-in Kotlin off), debug, smoke suite on the API 34 emulator | 5 of 5 tests; ffprobe 3 of 3 | **Integration tested** |
| The repository's own example app on Android | does not build with Flutter 3.47.6: its Gradle project uses AGP 9.5.3 with the new DSL, which that Flutter's Gradle plugin rejects. A property of the example, not of the plugin | **Blocked** for this example; the fresh app above is the evidence |
| `flutter drive -d chrome` of Flutter 3.47.6 with Chrome 158 | builds, but no test starts in the browser; the built apps were opened in Chrome directly instead | **Blocked** (tooling) |
| Full suite, extensions suite, HDR suite, release (R8) check, 16 KB check | – | **Not tested** with Flutter 3.47.6 |
| iOS | – | **Not tested**, as with every version |
| Flutter 3.47.7 to 3.49.x | – | **Not tested** |

## 3. Devices the implementations ran on

| Device | What ran | Result | Status |
|---|---|---|---|
| Emulator `vn_api34`: Android 14 (API 34), x86_64, 2 GB RAM, 4 KB pages, software codecs only, SwiftShader | Debug build, full suite: 38 tests | All passed. 33 outputs and errors checked again with ffprobe on the host: 33 passed. 0 codecs held by the app afterwards. Total PSS of the (debug) app during the run: median 307 MB, peak 351 MB; Java heap 15 to 17 MB and native heap 40 to 42 MB from start to end; flat across 20 consecutive transcodes | **Integration tested** |
| same | Release build (R8), release check: capabilities, inspect, 3 transcodes, remux, skip, error, cancellation | 11 of 11 steps; 6 of 6 ffprobe entries; no load failure or crash in the app's log | **Integration tested** |
| same | Debug build of `example_agp9_kgp`, smoke test: the example app's screen, transcode, skip, remux | 5 of 5 tests; 3 of 3 ffprobe entries | **Integration tested** |
| Emulator `vn_api35_16k`: Android 15 (API 35, Google APIs), x86_64, 3 GB RAM, **16 KB pages** (`getconf PAGE_SIZE` = 16384), host GPU | Release build (R8), release check | 11 of 11 steps; 6 of 6 ffprobe entries; no load failure or crash | **Integration tested** |
| Android 7 to 13 (API 24 to 33) | – | No system image was kept: an API 26 image was downloaded and removed again unused, because the system drive ran out of space | **Not tested** |
| Physical devices; hardware encoders and decoders; real camera recordings | – | – | **Not tested** → [`handoff/ANDROID_DEVICES.md`](handoff/ANDROID_DEVICES.md) |
| Battery, temperature, low-memory killer | – | – | **Not tested** → same document, T4 and T8 |
| Any iOS simulator or device | – | – | **Not tested** → [`handoff/IOS.md`](handoff/IOS.md) |
| Chrome 158.0.8127.37, headless, Windows 11 x64; hardware H.264 encoder and hardware HEVC decoder | Debug build: full suite (38 tests), web-only suite (6), browser unit tests (9), HDR suite (2), capability gate (1). Release build: smoke suite (5) | All passed. ffprobe on the host: 28 of 28, 4 of 4, 2 of 2, 1 of 1 and 3 of 3. One worker per job, 0 afterwards; 0 frames left open; details in [`WEB_BROWSERS.md`](WEB_BROWSERS.md), section 6 | **Verified on device/browser** |
| Edge 158.0.4370.45, headless, same machine | Profile build, smoke suite | 5 of 5 tests; ffprobe 3 of 3 | **Verified on device/browser** (smoke only) |
| Firefox 161.0, headless, same machine | Capability gate | Refused with `browser_capability_missing` (no AAC encoder) before any work | **Verified on device/browser** (the refusal only) |
| Other browsers, operating systems and machines; phones | – | – | **Not tested** → [`handoff/BROWSERS.md`](handoff/BROWSERS.md) |

"Integration tested" on an emulator means software codecs on a desktop CPU.
It says nothing about a vendor's hardware encoder.

## 4. Inputs (Android)

Android, API 34 emulator, Compatibility preset. Fixtures are generated by
`tool/make_fixtures.py`; each is 10 seconds unless it says otherwise.

| Source | Fixture | Action | Output as ffprobe sees it | Status |
|---|---|---|---|---|
| H.264 High 4.0, 1920×1080, 30 fps, AAC, MP4 | `h264_1080p30_aac.mp4` | transcoded | 1280×720, Main 3.1, 30 fps, AAC-LC 48 kHz stereo (passed through) | **Integration tested** |
| HEVC, 3840×2160, 60 fps, AAC, MP4 | `android_hevc_4k60.mp4` | transcoded | 1280×720, Main 3.1, 30 fps (every second frame) | **Integration tested** |
| HEVC Main10, HLG BT.2020, 1080×1920 through rotation, MOV | `iphone_hevc_hdr_portrait.mov` | analysed: HEVC `main10`, 10-bit, `hlg`, rotation 90. Then `hdr_conversion_unsupported` | none on this emulator: it can neither tone-map nor decode Main10 | Analysis and typed failure **Integration tested**. Tone mapping **Blocked** (section 9) |
| VP9 Profile 2, 10-bit, HLG BT.2020, WebM | `vp9_hlg_10bit.webm` | `hdr_conversion_unsupported`; with `HdrFallback.passThrough`: transcoded, warning `hdr_not_tone_mapped` | 1280×720, Main 3.1, 8-bit, tagged BT.709 (not tone-mapped: washed out by design) | **Integration tested** |
| Compliant: H.264 Main 3.1, 720p30, AAC-LC, fast-start | `h264_720p30_aac_compliant.mp4` | skipped | the source itself | **Integration tested** |
| Compliant, with a location box | `h264_720p30_aac_gps.mp4` | remuxed | same streams, no location box. With `MetadataPolicy.preserve`: skipped | **Integration tested** |
| Compliant, index at the end | `h264_720p30_aac_nofaststart.mp4` | remuxed | `ftyp moov mdat` | **Integration tested** |
| VP9, 1080p, Opus, WebM | `vp9_1080p.webm` | transcoded | 1280×720, Main 3.1, AAC-LC 48 kHz stereo | **Integration tested** |
| VP8, 720p, Vorbis, WebM | `vp8_720p.webm` | transcoded | 1280×720, Main 3.1, AAC-LC | **Integration tested** |
| No audio track | `h264_720p_no_audio.mp4` | transcoded | no audio track | **Integration tested** |
| PCM audio in QuickTime | `h264_720p_pcm_audio.mov` | transcoded | AAC-LC 48 kHz stereo | **Integration tested** |
| Mono 44.1 kHz AAC | `h264_720p_mono_44k1.mp4` | transcoded | AAC-LC 44.1 kHz mono (kept) | **Integration tested** |
| 5.1 AAC | `h264_720p_aac51.mp4` | transcoded | AAC-LC 48 kHz stereo (mixed down) | **Integration tested** |
| Variable frame rate (30 fps nominal, 22.7 average) | `h264_vfr.mp4` | transcoded | 22.5 fps average: the timing is kept, no frame is invented | **Integration tested** |
| 4:3, 1440×1080 | `h264_4x3.mp4` | transcoded | 960×720 | **Integration tested** |
| 21:9, 2560×1080 | `h264_21x9.mp4` | transcoded | 1280×540 | **Integration tested** |
| Rotation 90° | `h264_1080p_rotate90.mp4` | transcoded | 720×1280, rotation 0, upright pixels | **Integration tested** |
| Rotation 180° | `h264_1080p_rotate180.mp4` | transcoded | 1280×720, rotation 0 | **Integration tested** |
| 8 minutes, 426×240, index at the end | `h264_240p_8min.mp4` | remuxed; and transcoded with `alwaysTranscode` | `ftyp moov mdat` with a 444 914 byte index, which is more than Media3's muxer can place at the front | **Integration tested** |
| `content://` URI (FileProvider) | `h264_1080p30_aac.mp4` | transcoded | as the first row; nothing is copied to obtain a path | **Integration tested** |
| Empty file | `empty.mp4` | `invalid_input` (`empty`) | – | **Integration tested** |
| Text renamed to `.mp4` | `notavideo.mp4` | `invalid_input` (`not_a_video`) | – | **Integration tested** |
| First 60 % of a file | `truncated.mp4`, `truncated_faststart.mp4` | `invalid_input` (`truncated`) | – | **Integration tested** |
| Missing file | – | `invalid_input` (`not_found`) | – | **Integration tested** |
| 30 minutes of 720p; a 2 GB file | `long_30min_720p.mp4`, `large_2gb_1080p.mp4` (generated on demand) | – | – | **Not tested**: no disk space for them here → handoff, T4 |
| Dolby Vision container, profile 8 (an 8-bit HEVC stream tagged `dvh1.08.02`; since 0.1.2) | `dolby_vision_p8_hevc.mp4` | detected as Dolby Vision; decoded by the HEVC decoder as plain HEVC; `hdr_conversion_unsupported` by default on the emulator, transcoded with `HdrFallback.passThrough` | 1280×720 Main | **Integration tested** (emulator). A real 10-bit Dolby Vision recording: **Not tested** |
| HDR10 (PQ), AV1, H.263, MPEG-4 Part 2, AC-3 | – | Detection of PQ is **Implemented**; no fixture | – | **Not tested** |
| Real recordings from phone cameras, through the system picker | – | – | – | **Not tested** → handoff, T3 |

What the device cannot decode fails with a typed error
(`unsupported_video_codec`, `unsupported_audio_codec`, `decoder_init_failed` or
`transcoding_failed`); it is never replaced by something else.

## 5. Output (Android)

Every output is checked twice: on the device by `OutputValidator`, which
reopens the file with `MediaExtractor` before `normalize()` returns, and on the
host with ffprobe (`tool/validate_output.py`). The integration tests also play
every output to its end with ExoPlayer (`video_player`).

| Property | Compatibility preset | Checked by | Status |
|---|---|---|---|
| Container | MP4, `ftyp moov mdat`, nothing else | validator, ffprobe, box scan on the host | **Integration tested** |
| Video codec, profile, level | H.264 Main, Level 3.1 or lower | validator, ffprobe | **Integration tested** |
| Dimensions | at most 1280×720 (720×1280 upright), even, aspect ratio kept, never scaled up | validator, ffprobe | **Integration tested** |
| Frame rate | at most 30 fps; 60 becomes 30 by dropping every second frame; variable timing is kept | validator (frame count), ffprobe | **Integration tested** |
| Pixel format, colour | `yuv420p`, BT.709 primaries, transfer and matrix, limited range | validator, ffprobe | **Integration tested** |
| Rotation | 0, upright pixels | validator, ffprobe | **Integration tested** |
| Audio | AAC-LC, mono or stereo, 44.1 or 48 kHz; passed through when compliant; none when the source has none | validator, ffprobe | **Integration tested** |
| Duration | within 40 ms of the source (observed: −7 to +8 ms) | validator, ffprobe | **Integration tested** |
| B-frames | none | encoder setting (`maxBFrames = 0`) | **Implemented**; not asserted by a test |
| Keyframe interval | 2 s | encoder setting | **Implemented**; not asserted by a test |
| Location and device metadata | absent | validator, box scan on the host | **Integration tested** |
| Playback | plays to the end in ExoPlayer on the emulator | integration tests | **Integration tested**. On an old phone's stock player: **Not tested** → handoff, T5 |
| Balanced and High Quality presets | see [`PRESETS.md`](PRESETS.md) | Dart unit tests | **Unit tested**; emulator runs are part of M4 |

## 6. Features (Android)

| Feature | Status | Evidence |
|---|---|---|
| `inspect()`: container, brand, codecs, profile, level, size, rotation, nominal and average frame rate, bitrates, bit depth, colour, HDR format, audio, metadata flags | **Integration tested** | suite, every fixture |
| Decision: skip, remux or transcode, with reasons | **Unit tested** (Dart), **Integration tested** | `decision_engine_test.dart`; suite |
| `SkipPolicy.analyzeOnly`, `alwaysTranscode` | **Integration tested** | suite |
| Encoder settings confirmed against the device's encoders before decoding starts; level lowered with a warning; no codec fallback | **Integration tested** for the supported case; the lowered-level and unsupported cases are **Implemented**, **Not tested** (the emulator supports everything the Compatibility preset asks for) | suite; handoff T1 |
| Progress: stages, fractions from the engine only, at most 4 events per second, separate per request | **Unit tested**, **Integration tested** | `progress_hub_test.dart`; suite |
| Cancellation: stops the export, deletes the partial file, completes `normalize()` with `cancelled` | **Unit tested**, **Integration tested**: 157 ms on the emulator (92 to 166 ms over all runs), nothing left on disk | suite, "cancellation"; release check |
| Queue: one job at a time by default, first in first out; two at once when configured | **Integration tested** | suite, "scheduling" |
| 20 transcodes in a row leave no codec allocated | **Integration tested** | suite, "resources"; `*.codec_leak_check.log` |
| `content://` input without copying | **Integration tested** | suite, "files" |
| Caller-supplied destination; the source is never the destination | **Integration tested** | suite, "files" |
| `cleanupTemporaryFiles()`, `VideoOutput.release()` | **Integration tested** | suite, "files" |
| Storage pre-check (1.5 × estimate) | **Implemented**, **Not tested** on a full disk | handoff T4 |
| HDR: detection; typed failure when the device cannot tone-map; explicit pass-through | **Integration tested** | suite, `hdr_test.dart` |
| HDR to SDR tone mapping | **Blocked** on this machine | section 10; handoff T2 |
| `MetadataPolicy.stripLocation` (default) and `preserve`: location boxes and keys, device keys | **Integration tested**: remux and transcode remove them; `preserve` skips a compliant source | suite; `extensions_test.dart`, "metadata privacy"; [`PRESETS.md`](PRESETS.md) |
| Fast-start for recordings of any length | **Unit tested**, **Integration tested** | `FastStartRelocatorTest`; suite, "long recordings" |
| Target file size: bitrate lowered, one tier down, unreachable, source already small enough | **Unit tested** (Dart planner), **Integration tested**. The emulator's software encoder overshoots (131 % of the target) and the result says so with `target_size_exceeded` | `target_size_planner_test.dart`; `extensions_test.dart`, "target file size" |
| Balanced preset | **Integration tested** | `extensions_test.dart`, "presets" |
| High Quality preset | 1920x1080 with the Main profile: **Integration tested**. The preset itself (High profile): **Not tested**, the emulator has no High profile encoder and answers `encoder_configuration_unsupported` | same; handoff T1 |
| Batch: `normalizeAll()`, in order, one at a time, a bad file does not stop it, cancellation | **Unit tested** (13 tests), **Integration tested**: cancelled in 114 ms | `batch_test.dart`; `extensions_test.dart`, "batch" |
| An I/O failure while the index is moved is `muxing_failed`, a full disk `insufficient_storage` | **Unit tested** (Kotlin) | `ErrorMapperTest` |
| Timeout per request | **Unit tested** (Dart) | `video_normalizer_test.dart` |
| Typed errors: 22 stable codes; every Media3 `ExportException` code mapped | **Unit tested** (Dart mapping), **Integration tested** for `invalid_input`, `hdr_conversion_unsupported`, `transcoding_failed`, `cancelled` | `errors_test.dart`; suite. The other codes are **Implemented**, **Not tested** |

The Dart unit tests run against a fake platform. They prove the Dart logic:
presets, bitrate and resolution rules, the decision engine, the target-size
planner, error mapping, progress isolation, the cancellation state machine.
They prove nothing about native transcoding.

## 7. 16 KB page sizes

| Check | Result | Status |
|---|---|---|
| Native libraries contributed by the plugin | None | **Built**: listed from the release artifacts |
| Native libraries in the example's release APK and AAB | `libflutter.so` (the Flutter engine) and `libapp.so` (the app's own compiled Dart code), for `arm64-v8a`, `armeabi-v7a` and `x86_64`. Nothing else: `file_picker` and `video_player` contribute none | **Built** |
| ELF `LOAD` alignment of each (`llvm-readelf -l`) | `0x10000` (64 KB) for all, except `armeabi-v7a/libapp.so` at `0x4000` (16 KB). All at least 16 KB | **Built**: `check_16kb_*.log` |
| Position inside the APK | stored uncompressed, 16 KB aligned; `zipalign -c -P 16 -v 4` succeeds | **Built** |
| Release build on a 16 KB device | Starts and normalizes on the API 35 16 KB emulator; no `dlopen` failure | **Integration tested**. Physical 16 KB device: **Not tested** → handoff, T6 |

`tool/check_16kb.py` runs on Windows, macOS and Linux and is meant to be run
against your own app's artifacts: in a real app the risk comes from other
plugins' libraries, not from this one.

## 8. iOS

Everything in this section has the status **Implemented**, **Not tested**
unless it says otherwise. "Implemented" means the Swift source exists and was
reviewed against the Android behaviour item by item (the table is in
[`handoff/IOS.md`](handoff/IOS.md)). It does not mean that it compiles.

| Area | What the code does | Status |
|---|---|---|
| Build | Swift package and podspec for iOS 15; no third-party dependency | **Implemented**, **Not tested** |
| Inputs | Path or `file://` URL, security-scoped URLs included. Everything AVFoundation reads: MP4, MOV, 3GP with H.264, HEVC (HDR included), and AAC, PCM, MP3 and other audio | **Implemented**, **Not tested** |
| WebM, Matroska | `unsupported_container`: AVFoundation does not read them | **Unsupported** on iOS (the error path itself: **Implemented**, **Not tested**) |
| `inspect()` | The same fields and tokens as Android; nominal frame rate approximated (D-047) | **Implemented**, **Not tested** |
| Transcode | H.264 Main 3.1 (or what the preset says), upright, scaled, BT.709, AAC-LC or pass-through, index first | **Implemented**, **Not tested** |
| Frame-rate reduction | Every n-th frame, or by timestamp; source timestamps kept | **Implemented**, **Not tested** (the selection rule has XCTests) |
| HDR to SDR | Through the composition's colour properties; reported as supported on every device | **Implemented**, **Not tested**. The brief asks for this to be verified on a device |
| Remux | `AVAssetExportSession` pass-through, location and device metadata filtered | **Implemented**, **Not tested** |
| Validation | The same comparison and tolerances as Android | **Implemented**, **Not tested** |
| Progress, cancellation, queue | As on Android | **Implemented**, **Not tested** |
| Lowered H.264 level | Not offered: a refused configuration is `encoder_configuration_unsupported` (D-048) | **Unsupported** by design |
| `capabilities()` | Encoder names; limits unknown (null) | **Implemented**, **Not tested** |
| Privacy manifest | No tracking, no collected data, one required-reason API (disk space, E174.1) | **Implemented**, **Not tested** |
| XCTest | 38 tests, 7 of them with the P0 fixtures | **Implemented**, **Not tested** |
| Dart integration suite on iOS | The Android suite with three platform differences (WebM, `content://`, HDR expected to succeed) | **Implemented**, **Not tested** |

## 9. Web

Verified in Chrome 158 on Windows 11 unless a row says otherwise. What a
browser's codecs accept differs from machine to machine; every job therefore
checks for itself and fails with a typed error where this machine succeeded.
The measurements behind this table are in [`WEB_BROWSERS.md`](WEB_BROWSERS.md).

| Area | Behaviour | Status |
|---|---|---|
| Inputs | `VideoInput.blob`, `VideoInput.webFile`; read in slices, never as a whole. Paths and URIs are refused with `invalid_input` | **Verified on device/browser** |
| Containers | MP4, MOV, WebM, Matroska | MP4, MOV, WebM: **Verified on device/browser**; Matroska other than WebM: **Not tested** |
| Video codecs in | H.264 up to 2560x1080; HEVC Main and Main10 up to 3840x2160 at 60 fps, with the hardware decoder; VP8; VP9 (8 and 10 bit) | **Verified on device/browser**. Larger H.264: **Not tested** |
| AV1 in | Chrome reports a decoder; no fixture | **Not tested** |
| Audio codecs in | AAC-LC (copied), PCM, AAC 5.1, Opus, Vorbis (re-encoded) | **Verified on device/browser** |
| HE-AAC, MP3, FLAC in | Chrome reports decoders; no fixture | **Not tested** |
| AC-3, E-AC-3, AMR, ALAC in | Chrome has no decoder: `unsupported_audio_codec` | **Not tested** (no fixture ran) |
| Rejected inputs | empty, not a video, cut short (two layouts): `invalid_input` with a reason | **Verified on device/browser** |
| `inspect()` | The same fields and tokens as Android, from a port of the Android box scanner and codec-record parser. Bit depth of VP9 is also reported | **Verified on device/browser** against the fixtures |
| Output | MP4 `[ftyp moov mdat]`; H.264 Main up to Level 3.1 at up to 1280x720 and 30 fps, 8-bit, BT.709; AAC-LC 44.1 or 48 kHz, mono or stereo, or no audio; upright without rotation metadata; duration within 24 ms of the source | **Verified on device/browser** (ffprobe) |
| Balanced preset | 1280x720 Main at 2.76 Mbit/s | **Verified on device/browser** |
| High Quality preset | 4K60 HEVC to 1920x1080 High Level 4.0 at 30 fps, 8.7 Mbit/s; a compliant 1080p source is skipped | **Verified on device/browser** |
| Target file size | 95 % of the target at 720p and, one tier down, at 480p; unreachable targets fail with the smallest achievable size | **Verified on device/browser** |
| Batch: `normalizeAll()` | in order, one at a time; a bad file does not stop it; cancelled in 7 ms | **Verified on device/browser** |
| Skip, remux, transcode, `analyzeOnly`, `alwaysTranscode` | As on Android | **Verified on device/browser** |
| Frame-rate reduction | 60 to 30 fps by decimation; variable frame rate kept | **Verified on device/browser**; capping by timestamp: **Unit tested** |
| HDR to SDR | Through the canvas; 8-bit BT.709 output | **Verified on device/browser**; how it looks: **Not tested** |
| Location and device metadata | Never written; sources with a location box or with device and location keys come out without them, remuxed or transcoded | **Verified on device/browser** |
| Progress | Real fractions from the worker, at most four events per second | **Verified on device/browser** |
| Cancellation | The worker is asked to stop and then terminated; 4 to 7 ms | **Verified on device/browser** |
| Queue | One job at a time by default, two on request; submission order kept | **Verified on device/browser** |
| Validation before returning | The worker reads the output back; a pure Dart comparison decides | **Verified on device/browser**; the comparison itself: **Unit tested** (10 tests) |
| Capability gate | `browser_capability_missing` naming what is missing, before any work | **Verified on device/browser** with Firefox 161; **Integration tested** with a simulated browser |
| `VideoOutput` | `blob`, lazy `objectUrl()`, `revokeObjectUrl()`, `download(fileName)` through a temporary anchor, `release()` | **Verified on device/browser** (a real save dialog was not driven; the click is intercepted in the test) |
| H.264 level | Chrome's hardware encoder declares 4.1; corrected after verification, with a warning (D-058) | **Verified on device/browser** |
| `destination` | Refused: `invalid_input` | **Verified on device/browser** |
| Largest output | 1920x1080 (nothing larger is probed, D-061); 4 GiB | **Unit tested**; not reached in any run |

## 10. Known limitations

* **HDR tone mapping has never run.** Media3's OpenGL tone mapper needs
  `GL_EXT_YUV_target`. The Android emulator's GLES translator does not offer
  it, with SwiftShader (API 34) or with the host GPU (`-gpu host`, NVIDIA
  Quadro T1000, API 35). The emulator images also decode HEVC with Main
  profile only, so the iPhone HDR fixture cannot be decoded there at all.
  What did run: detection of HLG in HEVC and VP9 sources, the typed
  `hdr_conversion_unsupported` failure, and `HdrFallback.passThrough` on the
  VP9 fixture. Status of the brief's criterion "the HDR fixture comes out
  SDR": **Blocked**. First item of the device handoff.
* **Only software encoders were exercised on Android.** The emulator offers
  `c2.android.avc.encoder` and `OMX.google.h264.encoder`, Baseline and Main
  profile. It has no High profile, so the High Quality preset fails there
  with `encoder_configuration_unsupported`, as it should (confirmed in M4).
  The preset's limits were run with the Main profile instead, and the preset
  itself in Chrome. On Android hardware it is **Not tested**.
* **A target file size is only as good as the encoder's rate control.** The
  emulator's software encoder produced 131 % of the target; Chrome's hardware
  encoder 95 %. An overshoot is reported, never hidden.
* **`MetadataPolicy.preserve` does not carry metadata through processing.**
  It only keeps a compliant file from being processed for its metadata.
* **Encoder rate control is the encoder's.** The emulator's software encoder
  does not go below roughly 2.1 Mbps for the 720p test pattern, or 0.3 Mbps
  for the 240p one, whatever bitrate it is given. Outputs of already small
  sources can therefore be larger than their sources; the result then carries
  `output_larger_than_source`.
* **The last one or two audio frames can be lost when audio is re-encoded.**
  Media3's AAC path ended up to 29 ms before the source's audio in the WebM
  fixtures. Video and the start of the audio are unaffected, and the total
  duration stays within the 40 ms tolerance.
* **Only one video and one audio track are kept.** Subtitles, timed metadata
  and additional audio tracks are dropped; the source is then never "compliant"
  and is transcoded or remuxed.
* **Jobs live in the app's process.** The plugin starts no foreground service
  and holds no wake lock. If the system kills a backgrounded app in the middle
  of a job, the job is lost; `cleanupTemporaryFiles()` removes its partial file
  at the next start. Whether a long job survives backgrounding on a real phone
  is **Not tested** (handoff, T4).
* **The web implementation was verified on one machine.** One GPU, one
  operating system, three browsers of which two ran only one check. What a
  browser's encoders accept, and what they write into the stream, differs
  between machines; this machine's hardware encoder, for one, declares the
  wrong level. The checks before and after every job are what makes that
  safe, not the test results. [`handoff/BROWSERS.md`](handoff/BROWSERS.md).
* **Web: no AAC encoder, no service.** Firefox on Windows has none and is
  refused. Chrome on Linux usually has none either (**Not tested**). There is
  no fallback, because the only ones available are FFmpeg builds.
* **Web: HEVC needs a hardware decoder.** Chrome has no software HEVC
  decoder. A machine without one gets `unsupported_video_codec` for iPhone
  and many Android recordings. **Not tested** on such a machine.
* **Web: a released output is freed by the browser's garbage collector**, not
  at once (section 6.3 of `WEB_BROWSERS.md`). An app that normalizes many
  videos in one page session sees the browser process grow by about one
  output per job until the next collection.
* **Web: the HDR conversion is the browser's.** It cannot be tuned and was
  not judged by eye.
* **API levels 24 to 33 were not run**, and no physical device was.
* **iOS has never been built.** See section 8. Until the handoff has been
  executed, an app that lists iOS should treat this package as untested there.
* **AGP 8.x cannot be built with Flutter 3.50** (section 2.1).
* **Fixtures are synthetic** (ffmpeg test patterns). Real camera footage has
  noise, motion and vendor-specific container quirks that they do not.
