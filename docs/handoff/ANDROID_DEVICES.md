# Handoff: Android physical devices

**Status of everything in this document: Not tested.** The Android
implementation was built and integration-tested on emulators only: API 34
(x86_64, 2 GB RAM, software codecs, 4 KB pages) for everything, and API 35
with 16 KB pages for the release build. This plan covers what an emulator
cannot show. It can be executed by someone who has not read the code.

Report results by filling in the tables and attaching the files named in
"What to send back".

## Why real devices matter here

| Emulator | Real device |
|---|---|
| Only software encoders (`c2.android.avc.encoder`), Baseline and Main profile, no High | A vendor hardware encoder, with its own limits on size, level, profile, bitrate control and portrait dimensions |
| No `GL_EXT_YUV_target` (neither with SwiftShader nor with the host GPU), so HDR tone mapping cannot run | Most GPUs from 2019 onward offer it; older ones do not |
| HEVC decoders are Main profile only: the iPhone HDR fixture cannot be decoded | Phones that record HEVC HDR decode it |
| 2 GB RAM, but a desktop CPU | Real low-end CPUs, thermal throttling, a low-memory killer |
| 4 KB memory pages | Some Android 15+ devices use 16 KB pages |
| API 34 only | The plugin's `minSdk` is 24 |

## Devices to cover

| # | Device class | Example | Purpose |
|---|---|---|---|
| D1 | Low-end, Android 8–9, 2 GB RAM, no hardware HEVC decoder | Any 2018 entry-level phone | The target *playback* device; also the worst case for processing |
| D2 | Mid-range, Android 11–13 | Galaxy A-series, Redmi Note | Typical teacher phone |
| D3 | Flagship that records HDR | Pixel 7+, Galaxy S22+ | HDR tone mapping, 4K60 input |
| D4 | Android 15+ with 16 KB pages | Pixel 8/9 with "Boot with 16KB page size" enabled in Developer options | 16 KB run-time check |
| D5 | The oldest supported: Android 7.0 (API 24) | Any | `minSdk` floor |

## Set-up (once per device)

Prerequisites on the development machine: Flutter 3.50+, the Android SDK, Python
3.9+, and ffmpeg/ffprobe (development tools only).

```
git clone https://github.com/MustafaGaber/video_normalizer.git
cd video_normalizer
flutter pub get
python tool/make_fixtures.py                # creates ./fixtures (about 200 MB)
```

Enable USB debugging on the device and confirm it is listed:

```
adb devices
```

The tests fetch fixtures from, and send outputs to, a small server on the
development machine. A physical device reaches it through a reverse port
forward:

```
adb reverse tcp:8765 tcp:8765
python tool/fixture_server.py --clean       # leave running in its own terminal
```

## T1 — The fixture suite

On Windows, one command does everything (it also starts the fixture server if
it is not running, checks for leaked codecs and runs the ffprobe validation):

```
.\tool\run_android_integration.ps1 -Device <device id> -Label android-<name> ^
    -FixtureServer http://127.0.0.1:8765 -LogDirectory docs/logs/devices
```

On macOS or Linux, the same by hand:

```
cd packages/video_normalizer/example
flutter drive --driver=test_driver/integration_test.dart \
    --target=integration_test/normalize_test.dart \
    --dart-define=FIXTURE_SERVER=http://127.0.0.1:8765 \
    --dart-define=OUTPUT_LABEL=android-<name> \
    -d <device id> --keep-app-running
cd ../../..
python tool/validate_output.py test_outputs/android-<name> --report device_report.json
```

The suite takes about a quarter of an hour on the emulator. It includes an
eight-minute recording (`h264_240p_8min`), whose index is larger than what
Media3's muxer can place at the front by itself; `validate_output.py` prints
the box layout of every output, which must be `[ftyp moov mdat]`.

**Expected.** `flutter drive` ends with `All tests passed!`, and
`validate_output.py` prints `PASS` for every entry and exits 0. Every
transcoded output must be: MP4 with `moov` before `mdat`; H.264 Main at Level
3.1 or lower; at most 1280×720; at most 30 fps; `yuv420p`; BT.709; AAC-LC or no
audio; duration within 40 ms of the source; rotation 0.

In the paths below, `test_outputs/android/` stands for the directory of the
label you chose (`test_outputs/android-<name>/`).

| Device | `flutter drive` result | `validate_output.py` result | Notes |
|---|---|---|---|
| D1 | | | |
| D2 | | | |
| D3 | | | |
| D5 | | | |

Things that are allowed to differ from the emulator, and how to recognise them
in `test_outputs/android/manifest.json`:

* `warnings: ["encoder_level_lowered"]` — the hardware encoder tops out below
  Level 3.1 for Main. Acceptable; note the device.
* `warnings: ["rotation_metadata_used"]` — the encoder rejected 720×1280. The
  `validate_output.py` rotation check will then fail for portrait fixtures;
  record it, and confirm by eye that the file plays upright.
* An `output_validation_failed` error naming `videoLevel` or `videoProfile` —
  the encoder wrote something other than what it was configured with. **This
  is a finding.** Send the manifest.
  Up to 0.1.1 every phone whose encoder offers High reported
  `videoProfile expected main, was high`: Media3 replaced the profile, not
  the phone (DECISIONS.md, D-073). Since 0.1.2 the plugin configures the
  encoder itself. That a hardware encoder then writes Main has not been seen
  on a phone yet, so this run is its first check.

## T2 — HDR tone mapping (D3, and any device where capabilities say it is supported)

**This is the one P0 acceptance item that could not be shown on this machine:**
no emulator configuration available here offers `GL_EXT_YUV_target`, so the
tone-mapping path has never run. Everything around it has (detection, the
typed failure, the explicit pass-through).

The HDR tests are part of the suite (T1) and can also be run on their own,
which takes about a minute:

```
.\tool\run_android_integration.ps1 -Device <device id> -Label android-<name> ^
    -FixtureServer http://127.0.0.1:8765 -Target hdr_test.dart -Manifest hdr_manifest.json
```

There are two HDR fixtures, both 10-bit HLG in BT.2020:
`iphone_hevc_hdr_portrait.mov` (HEVC Main10, what an iPhone records) and
`vp9_hlg_10bit.webm` (VP9 Profile 2). Each runs in one of two ways, depending
on what the device reports:

* `supportsHdrToSdrToneMapping: true` (see
  `test_outputs/android/capabilities.json`): the HLG source must come out as
  SDR. `validate_output.py` checks that the transfer is not HLG/PQ and that the
  stream is tagged BT.709. The device log says `tone-mapped to SDR`.
* `false`: the request must fail with `hdr_conversion_unsupported`, and the
  explicit `HdrFallback.passThrough` run must succeed with the warning
  `hdr_not_tone_mapped`.

If the device log contains `NOT VERIFIED on this device`, its decoder could
not decode that fixture at all, and the test recorded that instead of a
result. On a phone that records HDR this would be a finding.

Then check quality by eye, which no script can do:

1. `adb pull` is not needed: the output is at
   `test_outputs/android/iphone_hevc_hdr_portrait.out.mp4`.
2. Open it next to the fixture `fixtures/iphone_hevc_hdr_portrait.mov` on an
   SDR display.
3. Expected: natural contrast and saturation. **Not** expected: a grey,
   washed-out picture (that is what an untone-mapped HLG signal looks like) or
   clipped highlights.

Also record a real clip with the device's own camera in its HDR mode (HLG,
HDR10 or Dolby Vision), pick it in the example app (`flutter run`), normalize
it with the Compatibility preset, and repeat the visual check.

| Device | Capabilities say | Result | Visual check |
|---|---|---|---|
| D3 | | | |

## T3 — Real camera recordings through real pickers

The fixtures are synthetic. With the example app (`flutter run --release`):

1. Record with the device camera at its default settings, and again at the
   highest resolution and frame rate it offers.
2. In the app, tap "Pick a video" and choose each recording through the system
   picker (this yields a `content://` URI; nothing is copied).
3. Normalize with the Compatibility preset.

Expected: the source card shows the real properties (codec, size, frame rate,
HDR format, "Location metadata: true" if the camera stores location); the
result is `transcoded`; the output card shows H.264 main, at most 1280×720 and
30 fps, "Location metadata: false"; playback in the app is upright, in sync,
and complete.

Repeat with a file from Google Photos (cloud-backed, not downloaded) to
exercise a slow content provider.

| Device | Source (codec, size, fps, HDR) | Result | Time | Plays upright and in sync |
|---|---|---|---|---|
| | | | | |

## T4 — Low-end behaviour (D1)

1. Run T1 and note the time of each transcode from
   `test_outputs/android/device.log`.
2. Start a transcode of `h264_1080p_2min.mp4` in the example app, press Home,
   open two or three other apps, return. Expected: the transcode either
   finished or is still progressing; the app was not killed. If it was killed,
   reopen it: the temp directory must be cleaned at start-up
   (`cleanupTemporaryFiles`), which you can confirm with
   `adb shell run-as com.kidgenix.video_normalizer_example ls cache/video_normalizer`
   on a debug build.
3. Generate the large fixtures (`python tool/make_fixtures.py --large`) and
   normalize `long_30min_720p.mp4` and `large_2gb_1080p.mp4` once each, with
   `adb shell dumpsys meminfo com.kidgenix.video_normalizer_example` sampled a
   few times during the run. Expected: memory stays flat (the whole video is
   never loaded); no `insufficient_memory`; the stage `finalizing` appears
   with a rising percentage for a few seconds near the end (the index is
   being moved to the front of the file); the result plays from its first
   second and after seeking to its last minute.
4. Fill the device's storage until less free space remains than 1.5 × the
   estimated output and start a transcode. Expected: `insufficient_storage`
   immediately, before any processing.

| Check | Result | Notes |
|---|---|---|
| 2-minute 1080p transcode time | | |
| Survives backgrounding | | |
| 30-minute clip: peak PSS | | |
| 2 GB clip: peak PSS | | |
| Storage pre-check | | |

## T5 — Playback on the target device (D1)

This is the purpose of the whole package. Copy every `*.out.mp4` from
`test_outputs/android/` (produced on any device or the emulator) to D1 and play
each one with:

1. the stock gallery or video player (platform `MediaPlayer`);
2. an ExoPlayer/Media3-based app (the example app's player is one);
3. Chrome on the device, from a local HTTP server
   (`python -m http.server` in that directory, `adb reverse tcp:8000 tcp:8000`).

Expected: every file starts within about a second, plays to the end without
stutter or error, is upright, and has audio in sync with the frame counter (the
tone burst coincides with each second boundary).

| File | Stock player | ExoPlayer | Chrome |
|---|---|---|---|
| | | | |

## T6 — 16 KB page size (D4)

Done here on an emulator (API 35, 16 KB pages): the release build starts and
normalizes. A physical 16 KB device has not been tried.

```
adb -s <device id> shell getconf PAGE_SIZE          # must print 16384
adb reverse tcp:8765 tcp:8765
.\tool\run_android_release_check.ps1 -Device <device id> -Label android-release-16k-phone ^
    -FixtureServer http://127.0.0.1:8765 -LogDirectory docs/logs/devices
```

The script builds a release APK, checks it with `tool/check_16kb.py`, installs
it, lets it normalize six fixtures by itself and validates the results.

Expected: the summary ends with `11 steps passed, 0 failed`,
`logcat problems: 0`, `ffprobe validation: exit 0` and
`page size: 16384 bytes`. `video_normalizer` ships no native library, so a
load failure here would come from another dependency; `check_16kb.py` names
it.

Then install the ordinary example (`flutter build apk --release`,
`adb install -r build/app/outputs/flutter-apk/app-release.apk`), pick a video
and normalize it by hand.

## T7 — Cancellation and resources on hardware codecs

The integration suite (T1) already cancels mid-transcode, runs 20 transcodes in
a row, and runs two at once. On a hardware encoder these are the cases most
likely to differ. After T1, with the app still running:

```
adb shell dumpsys media.resource_manager
```

Expected: no entry for the app's process (`adb shell pidof
com.kidgenix.video_normalizer_example`) lists a codec. In
`test_outputs/android/device.log`, the line starting with `cancellation:` must
show a time below 2000 ms.

## T8 — Battery and temperature

Not measurable on an emulator. On D1 and D2, with the device unplugged at room
temperature and a known battery level:

1. Normalize `long_30min_720p.mp4` (or a real 30-minute lecture recording).
2. Record the battery level before and after, the processing time, and whether
   the device reported thermal throttling
   (`adb shell dumpsys thermalservice | grep -i status`).

| Device | Battery before → after | Time | Thermal status |
|---|---|---|---|
| | | | |

## T9 — The release build

The suite (T1) runs a debug build. What ships is a release build, in which R8
has shrunk and renamed the Kotlin and Java code. Run the release check on every
device, exactly as in T6 (the page size does not matter here):

```
.\tool\run_android_release_check.ps1 -Device <device id> -Label android-release-<name> ^
    -FixtureServer http://127.0.0.1:8765 -LogDirectory docs/logs/devices
```

| Device | Steps passed / failed | logcat problems | ffprobe validation |
|---|---|---|---|
| | | | |

## T10 — The extensions: target size, presets, metadata, batches

On the emulator the High Quality preset could not run (no High profile
encoder), and the software encoder missed every target size by about 30 %.
Both need a hardware encoder.

```
.\tool\run_android_integration.ps1 -Device <device id> -Label android-<name> ^
    -Target extensions_test.dart -Manifest extensions_manifest.json ^
    -FixtureServer http://127.0.0.1:8765 -LogDirectory docs/logs/devices
```

Then read `docs/logs/devices/extensions_test.device.log`:

| Device | Tests passed / failed | `high_quality_4k60`: transcoded to 1920x1080 High, or the typed error? | `target_2000k` and `target_1200k`: output as % of the target, and was `target_size_exceeded` reported when above 100 %? | ffprobe validation |
|---|---|---|---|---|
| | | | | |

A test in this suite never fails because an encoder cannot do something; it
then expects the documented error and writes "NOT VERIFIED here" into the
log. Report those lines.

## What to send back

* `test_outputs/android/manifest.json`, `capabilities.json`, `device.log`
* `device_report.json` from `validate_output.py`
* The console output of `flutter drive`
* `adb shell dumpsys media.resource_manager` taken after T1
* The `*.summary.txt` files written by the release check (T6, T9)
* The filled-in tables above, with the device model and Android version
