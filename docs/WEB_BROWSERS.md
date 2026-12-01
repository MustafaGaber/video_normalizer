# Web: browsers

How the web implementation behaves, in which browser that was verified, and
what a browser must provide. Every statement has one of the status words of
this project: **Implemented, Built, Unit tested, Integration tested, Verified
on device/browser, Not tested, Unsupported, Blocked**.

## 1. Where it was verified

| | |
|---|---|
| Browser | Google Chrome 158.0.8127.37, 64-bit, headless (`--headless=new`, what `flutter drive --headless` starts) |
| Driver | ChromeDriver 158.0.8127.37 |
| Operating system | Windows 11 Pro 10.0.26200, x64 |
| Machine | 12 logical processors, 32 GB RAM; a GPU with a hardware H.264 encoder and a hardware HEVC decoder (Media Foundation) |
| Flutter / Dart | 3.50.1 / 3.14.0, debug build (DDC) unless a row says otherwise |

Two more browsers on the same machine were used for one check each: Edge
158.0.4370.45 and Firefox 161.0. Everything else is in
[`handoff/BROWSERS.md`](handoff/BROWSERS.md), **Not tested**.

| Browser | Status |
|---|---|
| Chrome 158.0.8127.37, Windows 11, headless | **Verified on device/browser**: every suite (section 6) |
| Edge 158.0.4370.45, Windows 11, headless | **Verified on device/browser**: the smoke suite only |
| Firefox 161.0, Windows 11, headless | **Verified on device/browser**: refused up front, because it has no AAC encoder. Nothing else was run in it |
| Chrome with a visible window | **Not tested** as a suite; the same binary and GPU process |
| Chrome on macOS, Linux, ChromeOS, Android; other Chromium distributions | **Not tested** |
| Safari | **Not tested** |

## 2. What a browser must provide

`normalize()` checks these before anything is read. If one is missing it
throws `BrowserCapabilityError` (`browser_capability_missing`); `error.missing`
and `VideoCapabilities.missingCapabilities` name what is missing with exactly
these strings.

| Requirement | Name reported |
|---|---|
| Secure context | `secure context (HTTPS or localhost)` |
| Dedicated workers | `Worker` |
| WebCodecs video decoder | `VideoDecoder` |
| WebCodecs video encoder | `VideoEncoder` |
| WebCodecs audio encoder | `AudioEncoder` |
| `VideoEncoder.isConfigSupported` accepts H.264 Main 3.1 at 1280x720 | `VideoEncoder support for H.264 Main 3.1 (avc1.4D001F)` |
| `AudioEncoder.isConfigSupported` accepts AAC-LC, 48 kHz stereo, 128 kbit/s | `AudioEncoder support for AAC-LC (mp4a.40.2)` |

The check is made on features, never on the browser's name (D-061).
`VideoCapabilities.isChromium` is informative.

Checked per file, in the worker, before any decoding:

| Check | Error when it fails |
|---|---|
| The source's video can be decoded (`canDecode()`, which asks `VideoDecoder.isConfigSupported` with the track's own configuration) | `unsupported_video_codec` |
| The source's audio can be decoded, when it has to be re-encoded | `unsupported_audio_codec` |
| The exact output configuration: `VideoEncoder.isConfigSupported` with the resolved size, bitrate and frame rate | `encoder_configuration_unsupported` |
| The exact audio configuration: `AudioEncoder.isConfigSupported` | `encoder_configuration_unsupported` |

Nothing is substituted when a check fails.

## 3. The encoder configuration

```js
{
  codec: 'avc1.4D001F',            // profile and level of the preset
  width, height,                   // resolved, even, upright
  bitrate,                         // resolved, bit/s
  bitrateMode: 'variable',
  framerate,                       // the expected output frame rate
  latencyMode: 'quality',
  hardwareAcceleration: 'no-preference',
  avc: { format: 'avc' },
}
```

A key frame is requested every two seconds of presentation time. Audio:
`{ codec: 'mp4a.40.2', sampleRate, numberOfChannels, bitrate, aac: { format: 'aac' } }`.
The configuration that was actually used is returned with every job
(`WebJobReport.statistics`) and asserted in the Chrome tests.

## 4. What Chrome 158 on this machine does

Measured with `VideoEncoder`, `VideoDecoder`, `AudioEncoder` and
`AudioDecoder` directly. **Verified on device/browser** for this machine
only; other machines differ, which is why every job checks for itself.

| | |
|---|---|
| H.264 encoding | Baseline, Main and High, with a hardware and with a software encoder, up to at least 1920x1080 |
| Level declared by the hardware encoder | 4.1 for Main and Baseline whatever was requested, down to 426x240. Corrected after verification (D-058); the result carries the warning `h264_level_declaration_corrected` |
| Level declared by the software encoder | the requested one, or lower |
| Colour description in the H.264 stream | none; players use the MP4 `colr` box, which is written as BT.709 (D-059) |
| RGB to Y'CbCr conversion of canvas frames | BT.709 matrix, limited range (measured with ffmpeg) |
| AAC-LC encoding | 44.1 and 48 kHz only; 1, 2 or 6 channels; 96, 128, 160 or 192 kbit/s only |
| Video decoding | H.264 (to at least 3840x2160), VP8, VP9 (8 and 10 bit), AV1 (8 and 10 bit); HEVC Main and Main10 with the hardware decoder only |
| Audio decoding | AAC-LC, HE-AAC, HE-AAC v2, AAC 5.1, Opus, Vorbis, MP3, FLAC, PCM. Not AC-3, E-AC-3, AMR, ALAC |
| A `VideoEncoder.isConfigSupported` query for 3840x2160 from inside a Flutter page | froze the page; never made by the package (D-061) |
| `performance.memory` in a worker | not exposed; only the page's heap can be read |

## 5. Limits

| Limit | Status |
|---|---|
| The largest output is 1920x1080: nothing larger is probed, so a custom preset above it is refused with `encoder_configuration_unsupported` | **Implemented**, **Unit tested** |
| Outputs above 4 GiB fail with `muxing_failed` (32-bit chunk offsets) | **Implemented**, **Unit tested**; no such file was produced |
| `destination` is refused with `invalid_input`: the output is a `Blob` | **Integration tested** |
| No descriptive metadata is written, whatever the `MetadataPolicy` (D-062). The muxer writes a creation time into the MP4 header | **Verified on device/browser** (ffprobe) |
| 3GP sources with AMR audio, and sources with AC-3, E-AC-3 or ALAC audio, fail with `unsupported_audio_codec` on this machine | **Not tested** (no such fixture ran); follows from section 4 |
| HEVC sources need a hardware HEVC decoder | **Verified on device/browser** where there is one; **Not tested** where there is none |
| HDR is converted by the browser's canvas; the conversion cannot be tuned (D-060) | 8-bit BT.709 output **Verified on device/browser**; how it looks **Not tested** |
| Long and large sources: the source is read in slices and the output is handed to the browser's blob storage in 4 MiB pieces, so neither sits in the JavaScript heap as a whole | **Implemented**; a 2-minute and an 8-minute source **Integration tested**; 30 minutes and 2 GB **Not tested** |
| A tab that is hidden or in the background while a job runs | **Not tested** |
| Chrome on Android: the same code path; what its encoders accept, and how much memory a tab may use, was not measured. The capability check and the per-job checks decide at run time | **Not tested** |

## 6. Results

All logs are in `docs/logs/M3/`.

### 6.1 Automated runs

| What | Command | Result | Status |
|---|---|---|---|
| Worker, pure modules (TypeScript): SPS parsing and level check, codec records, frame-rate rules, frame selection, track synchronizer, box scanner, fast start, blob sink | `npm run check`, `npm test` | type check clean; 11 passed, 0 failed | **Unit tested** |
| Worker bundle | `npm ci && npm run build` | 584 988 bytes; a rebuild from a clean install is byte-identical | **Built** |
| Dart, pure parts of the web package: capability detection with simulated browsers, output validation, worker messages, job queue | `flutter test` in `packages/video_normalizer_web` | 30 passed, 0 failed | **Unit tested** |
| Shared Dart code after this milestone's changes | `flutter test` in the platform interface and in `video_normalizer` | 256 and 70 passed, 0 failed | **Unit tested** |
| Example app, web, release | `flutter build web` | built; the worker in the build is byte-identical to the package asset | **Built** |
| Full suite, Chrome 158 headless, debug build | `run_web_integration.ps1` (`normalize_test.dart`) | All tests passed: 38 tests, of which 5 have nothing to check on the web (a missing file path, a destination equal to the source, a caller-supplied destination, temporary-file clean-up, `content://` URIs). ffprobe on the host: 28 of 28 outputs and errors passed | **Verified on device/browser** |
| Web-only suite, Chrome 158 headless | `web_test.dart` | 6 of 6 tests; ffprobe 4 of 4 | **Verified on device/browser** |
| Tests of the Dart package that need a browser | `web_unit_test.dart` | 9 of 9 tests | **Verified on device/browser** |
| HDR sources | `hdr_test.dart` | 2 of 2 tests; ffprobe 2 of 2 | **Verified on device/browser** |
| Smoke suite, Chrome 158 headless, **release** build (dart2js) | `run_web_integration.ps1 -Mode release -Target smoke_test.dart` | 5 of 5 tests; ffprobe 3 of 3 | **Verified on device/browser** |
| Capability gate, Chrome 158 | `browser_gate_test.dart` | supported; a 1080p source normalized; ffprobe 1 of 1 | **Verified on device/browser** |
| Capability gate, **Firefox 161.0** on the same machine (geckodriver 0.37.1, headless) | the same file, `--browser-name=firefox` | Firefox has `Worker`, the WebCodecs classes and an H.264 encoder, and no AAC encoder. `normalize()` failed with `browser_capability_missing`, `missing: [AudioEncoder support for AAC-LC (mp4a.40.2)]`, after the stages `initializing`, `failed` and nothing else | **Verified on device/browser** (the refusal; nothing else was run in Firefox) |
| Smoke suite, **Edge 158.0.4370.45** headless, profile build | the built test app opened in Edge through the DevTools protocol (Flutter's driver could not create an Edge session with either driver) | 5 of 5 tests; ffprobe 3 of 3 | **Verified on device/browser** (smoke only) |
| `flutter test --platform chrome` | – | the runner stalls before any test | **Blocked** (section 7) |

### 6.2 What the Chrome runs showed

| Property | Measured | Status |
|---|---|---|
| Every transcoded output | H.264 Main, Level 3.1 or lower, `yuv420p`, BT.709 primaries, transfer and matrix, AAC-LC or no audio, upright, no rotation metadata, layout exactly `[ftyp moov mdat]` | **Verified on device/browser** (ffprobe: 19 transcodes and 3 remuxes in the full suite) |
| Duration against the source | 0.0 ms for MP4 and MOV sources with copied audio; +5.3 ms where PCM or 5.1 audio was re-encoded; +18.7 to +23.7 ms for the WebM sources (AAC frames are 21.3 ms long) | **Verified on device/browser** |
| The capability gate with a simulated browser without WebCodecs | `browser_capability_missing`, naming `VideoDecoder`, `VideoEncoder`, `AudioEncoder`; stages `initializing`, `failed`; no worker created, no encoder queried | **Integration tested** |
| Worker lifetime | exactly one worker during a job; 0 afterwards; `workerTerminated` true in the job report | **Verified on device/browser** |
| Frames | 1080p, 10 s: 300 decoded, 300 encoded, 0 left open. 1080p, 2 min: 3 600 decoded, 3 600 encoded, 0 `VideoFrame` and 0 `AudioData` left open | **Verified on device/browser** |
| Encoder configuration actually used | `avc1.4D001F`, 1280x720, `latencyMode: quality`, `hardwareAcceleration: no-preference`, `avc.format: avc`, the resolved bitrate (2 211 840), `framerate` 29.99999874 (the source's measured rate); audio `mp4a.40.2`, 48 000 Hz, 2 channels, 128 000 bit/s | **Verified on device/browser** |
| 2-minute 1080p source to 720p | 18.4 s (about six times faster than real time, with the hardware encoder); the page's JavaScript heap grew by 0.3 MB against a ceiling of 96 MB | **Verified on device/browser** |
| Cancelling during a transcode | `cancel()` returned after 4 and 7 ms in the two tests; the worker count went to 0; the next job ran normally | **Verified on device/browser** |
| Two jobs at once | overlapped; each stream carried only its own events | **Verified on device/browser** |
| Three requests with one slot | started and ended in the order of submission | **Verified on device/browser** |
| 20 transcodes in a row | all succeeded, 3.1 to 3.4 s each | **Verified on device/browser** |
| Playback | every output was played to its end in a `<video>` element; the 8-minute ones at their start and, after a seek, at their end | **Verified on device/browser** |
| HEVC 3840x2160 at 60 fps (hardware decoder) to 720p30 | 600 frames decoded, 300 encoded, 23.1 s | **Verified on device/browser** |
| 8-minute source | remux 0.5 s; transcode 35.8 s; index of 157 kB in front in both | **Verified on device/browser** |
| HDR (HEVC Main10 HLG portrait; VP9 Profile 2 HLG) | output 8-bit, tagged BT.709, upright. For the VP9 source the output is closer to an ffmpeg tone-mapped reference (PSNR 27.3 dB) than to an unconverted 8-bit copy (24.9 dB); mean luma 117 against 114 and 126 | **Verified on device/browser** that a conversion takes place; how it looks: **Not tested** |

### 6.3 Memory

Decoded frames and encoded output live outside the JavaScript heap, so
`performance.memory` says little about them, and a worker does not expose it
at all. Two measurements from outside the browser were made instead.

* `tool/run_web_integration.ps1` samples the working set of all Chrome
  processes of the run every two seconds. Web-only suite (which contains the
  2-minute source twice): total median 1 128 MB, peak 1 198 MB. Full suite:
  median 1 260 MB, peak 1 604 MB, rising during the 20 consecutive transcodes.
  These totals include the debug build of the test app.
* `tool/web_soak.mjs` runs the worker alone, 40 transcodes in a row, and
  separates the processes (`docs/logs/M3/web_soak.txt`): the GPU process stayed
  at 143 to 151 MB and the renderers at 174 to 177 MB from job 10 to job 40;
  the browser process grew from 164 to 257 MB, about one output per job. After
  a garbage collection it was back at 154 MB, and the total (483 MB) was below
  the total before the first job (538 MB).

Reading: nothing accumulates in the pipeline. An output `Blob` that the app
has released is freed when the browser collects garbage, not at once; there
is no API to free a `Blob` explicitly. **Verified on device/browser** for
40 short jobs; long recordings and small devices: **Not tested**.

## 7. Running the tests

Development tools: Node.js 22 and npm (worker only), Python 3, ffmpeg and
ffprobe, and a chromedriver whose version matches the installed Chrome, from
<https://googlechromelabs.github.io/chrome-for-testing/>.

```
# the worker's pure modules
cd packages/video_normalizer_web/worker
npm ci && npm run check && npm test && npm run build

# the Dart package, pure parts
cd packages/video_normalizer_web
flutter test

# end to end, in Chrome
python tool/make_fixtures.py
python tool/fixture_server.py                 # own terminal
chromedriver --port=4444                      # own terminal
cd packages/video_normalizer/example
flutter drive -d chrome --headless --driver=test_driver/integration_test.dart --target=integration_test/normalize_test.dart
flutter drive -d chrome --headless --driver=test_driver/integration_test.dart --target=integration_test/web_test.dart
flutter drive -d chrome --headless --driver=test_driver/integration_test.dart --target=integration_test/web_unit_test.dart
flutter drive -d chrome --headless --driver=test_driver/integration_test.dart --target=integration_test/hdr_test.dart
python tool/validate_output.py test_outputs/web --manifest manifest.json
```

On Windows `tool\run_web_integration.ps1 -Target <file> -Manifest <file>`
runs a suite, samples Chrome's memory and validates the outputs.

`flutter test --platform chrome` is **Blocked** on the development machine:
the runner stalls before any test code runs, for every package of the
workspace, including tests that touch no browser API
(`docs/logs/M3/flutter_test_platform_chrome.blocked.txt`). The tests that need
a browser therefore live in the example's `integration_test/web_unit_test.dart`
and run under `flutter drive`.

## 8. Hosting an app that uses the plugin

| Topic | What to do | Status |
|---|---|---|
| Secure context | Serve over HTTPS; `http://localhost` works during development | **Verified on device/browser** for localhost |
| The worker script | A package asset; Flutter's build places it at `assets/packages/video_normalizer_web/assets/video_normalizer_worker.js` and the plugin resolves it through Flutter's asset manager, so a `--base-href` is honoured | **Built** and **Integration tested** with the default base |
| Assets on another origin | A worker must be same-origin with the page; set `VideoNormalizerWeb.workerScriptUrlOverride` to a same-origin copy | **Implemented**, **Not tested** |
| Content Security Policy | Allow the worker (`worker-src 'self'`), and `blob:` in `media-src` when playing an output through `objectUrl()` | **Not tested** |
| Cross-origin isolation | Not needed; no `SharedArrayBuffer` is used | **Verified on device/browser** (the test pages are not isolated) |
| A worker script that fails to load | `worker_init_failed` | **Integration tested** |
