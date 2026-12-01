# Handoff: browsers

**Status of everything in this document: Not tested.** The web implementation
was built and tested on one machine: Windows 11 x64 with a GPU that provides a
hardware H.264 encoder and a hardware HEVC decoder. Every suite ran in Chrome
158 (headless). On the same machine the smoke suite also ran in Edge 158, and
Firefox 161 was confirmed to be refused up front, because it has no AAC
encoder (`docs/WEB_BROWSERS.md`, section 6). This plan covers what that one
machine cannot show. It can be
executed by someone who has not read the code.

Report results by filling in the tables and attaching the files named in
"What to send back".

## Why other browsers and machines matter here

| Tested here | Elsewhere |
|---|---|
| Chrome 158 on Windows: Media Foundation codecs | macOS uses VideoToolbox and AudioToolbox; Linux has no platform H.264 or AAC encoder in most builds; Android uses MediaCodec |
| A hardware H.264 encoder that over-declares the level (corrected, see D-058) | Other encoders may declare correctly, or deviate in other ways (profile, B-frames, colour) |
| AAC-LC encoding at 44.1/48 kHz, 96–192 kbit/s | Other platforms accept other sets; Chrome on Linux usually has no AAC encoder at all |
| Hardware HEVC decoding | Machines without it cannot read iPhone and many Android recordings |
| A desktop with 32 GB of RAM | Phones and Chromebooks with 2–4 GB; a tab can be discarded under memory pressure |
| Headless | A visible tab that the user switches away from: timers are throttled in background tabs |
| Chromium only | Firefox and Safari have partial WebCodecs support |

## Browsers to cover

| # | Browser | Purpose |
|---|---|---|
| B1 | Chrome, current stable, on macOS (Apple silicon) | A second codec stack: VideoToolbox |
| B2 | Chrome, current stable, on Linux | Expected to be refused up front for lack of an AAC (and possibly H.264) encoder |
| B3 | Chrome on Android, mid-range phone | Mobile memory limits; MediaCodec encoders |
| B4 | Edge, current stable, on Windows | Another Chromium distribution, same codecs as tested. Only the smoke suite ran here; the full suites remain |
| B5 | Chrome on Windows, software rendering (`chrome://settings` → System → turn off graphics acceleration) | The software encoder path; no hardware HEVC decoder |
| B6 | Firefox, current stable, on macOS and Linux | Refused up front on Windows (no AAC encoder). Other systems may differ: if Firefox has every feature there, it runs untested code |
| B7 | Safari, current stable, on macOS and iOS | Expected to be refused up front, or untested territory if it has every feature |
| B8 | Chrome 107 or the oldest version you must support | The floor the bundle is compiled for |

## Set-up (once per machine)

Prerequisites: Flutter 3.50+, Python 3.9+, ffmpeg/ffprobe (development tools
only), and for B1–B5 a chromedriver whose version matches the browser
(<https://googlechromelabs.github.io/chrome-for-testing/>).

```
git clone https://github.com/MustafaGaber/video_normalizer.git
cd video_normalizer
flutter pub get
python tool/make_fixtures.py                # creates ./fixtures (about 200 MB)
python tool/fixture_server.py --clean       # leave running in its own terminal
chromedriver --port=4444                    # leave running in its own terminal
```

## T1 — The automated suites (B1, B4, B5, B8)

```
cd packages/video_normalizer/example
flutter drive -d chrome --headless --driver=test_driver/integration_test.dart --target=integration_test/normalize_test.dart
flutter drive -d chrome --headless --driver=test_driver/integration_test.dart --target=integration_test/web_test.dart
flutter drive -d chrome --headless --driver=test_driver/integration_test.dart --target=integration_test/hdr_test.dart
flutter drive -d chrome --headless --driver=test_driver/integration_test.dart --target=integration_test/extensions_test.dart
cd ../../..
python tool/validate_output.py test_outputs/web --manifest manifest.json
python tool/validate_output.py test_outputs/web --manifest web_manifest.json
python tool/validate_output.py test_outputs/web --manifest hdr_manifest.json
python tool/validate_output.py test_outputs/web --manifest extensions_manifest.json
```

On Windows, `tool\run_web_integration.ps1 -Target <file> -Manifest <file>`
does all of it and also samples Chrome's memory.

For Edge (B4), Flutter 3.50's driver could not start a session on the
development machine, neither with msedgedriver (`--browser-name=edge`: "No
matching capabilities found") nor with chromedriver and Edge's binary
("unrecognized Chrome version: Edg/158"). What worked instead: build the
suite as an app, serve it, open it in Edge, and read the test report from the
browser's console (F12):

```
cd packages/video_normalizer/example
flutter build web --profile -t integration_test/normalize_test.dart --dart-define=OUTPUT_LABEL=web-edge
python -m http.server 8790 --directory build/web
# open http://localhost:8790 in Edge; the console ends with "All tests passed!"
cd ../../..
python tool/validate_output.py test_outputs/web-edge --manifest manifest.json
```

| Check | Expected | Result |
|---|---|---|
| `normalize_test.dart` | "All tests passed" | |
| `web_test.dart` | "All tests passed" | |
| `hdr_test.dart` | "All tests passed", or skipped sources where the browser cannot decode HEVC | |
| `extensions_test.dart` (target size, Balanced and High Quality, metadata, batches) | "All tests passed" | |
| `device.log`: the lines `target_2000k` and `target_1200k` | Note the percentages of the target | |
| `device.log`: the line `high_quality_4k60` | Transcoded to 1920x1080 High, or "NOT VERIFIED here" with the typed error | |
| `validate_output.py`, four manifests | every entry PASS | |
| `test_outputs/web/device.log`: the line `web_worker_1080p statistics` | `openVideoFrames: 0`, `openAudioSamples: 0` | |
| Same line: is `h264_level_declaration_corrected` among the warnings of the transcodes? | Either is fine; note which | |
| The capabilities line at the top of `device.log` | Note it in full | |

A failure with `output_validation_failed` is a finding, not a broken test:
its `mismatches` name what this browser's encoder did differently. Send the
whole message.

## T2 — Browsers that should be refused (B2, B6, B7)

Firefox can be checked without touching the app, with geckodriver
(<https://github.com/mozilla/geckodriver/releases>):

```
geckodriver --port=4445                       # own terminal
cd packages/video_normalizer/example
flutter drive -d web-server --browser-name=firefox --driver-port=4445 \
    --driver=test_driver/integration_test.dart \
    --target=integration_test/browser_gate_test.dart --dart-define=OUTPUT_LABEL=web-firefox
```

The test passes in both cases: when the browser is refused before any work,
and when it has every feature and normalizes a video. Which of the two
happened, and what was missing, is in `test_outputs/web-firefox/device.log`.
Send that file. For Chrome on Linux (B2) run the same file with
`-d chrome --headless`.

By hand, for any browser:

No driver is needed. Build and serve the example, then use it by hand:

```
cd packages/video_normalizer/example
flutter build web
python -m http.server 8080 --directory build/web
```

Open `http://localhost:8080`, press the capabilities button (the "i" in the
app bar) and note what it shows. Pick `fixtures/h264_1080p30_aac.mp4` and
press Normalize.

| Check | Expected | Result |
|---|---|---|
| Capabilities dialog | "Missing:" lists what the browser lacks | |
| Normalize | An error `browser_capability_missing` naming the same items, at once, before any progress | |
| The page stays usable | Yes | |
| If the browser has everything (possible in Safari): Normalize runs | Note the outcome; play the result; send the output file | |

## T3 — A phone (B3)

Serve the example as in T2, on the development machine. A phone needs a
secure context, so either use `adb reverse tcp:8080 tcp:8080` and open
`http://localhost:8080` in Chrome on the phone, or serve over HTTPS.

| Step | Expected | Result |
|---|---|---|
| Record 30 s with the phone's camera at its default setting, pick it, Normalize | Completes; the result plays upright | |
| Record 30 s in 4K60 if the phone can, pick it, Normalize | Completes, or fails with a typed error; the tab does not crash | |
| Pick a 10-minute recording | Completes, or `insufficient_memory`; the tab is not discarded silently | |
| During a long job, switch to another app for 30 s and come back | The job continues or fails with a typed error; note which | |
| During a long job, press Cancel | Stops within about 2 s | |

## T4 — By eye (any browser that passed T1)

| Step | Expected | Result |
|---|---|---|
| Play `test_outputs/web/iphone_hevc_hdr_portrait.out.mp4` next to the fixture on an SDR screen | Upright; colours plausible, not washed out, highlights not blown beyond the source's look | |
| Play `test_outputs/web/vp9_hlg_10bit.out.mp4` likewise | Same | |
| Play `h264_1080p_rotate90.out.mp4` | Upright portrait, not stretched | |
| Play any output with speech recorded by you | Lips and sound in sync from start to end | |
| Copy three outputs to the oldest Android phone and the oldest iPhone at hand and play them in the gallery app | They play | |

## T5 — A long recording (B1 or the tested configuration)

```
python tool/make_fixtures.py --large        # adds a 30-minute and a 2 GB fixture
```

Pick it in the example app (T2 set-up) with the browser's task manager open
(Shift+Esc in Chrome).

| Check | Expected | Result |
|---|---|---|
| The job completes | Yes | |
| Memory of the tab and of the "Dedicated Worker" entry during the job | Stays flat after the first minute; note the peak | |
| GPU process memory | Stays flat; note the peak | |
| The output plays, including after seeking to the last minute | Yes | |

## What to send back

- `test_outputs/web/device.log` and the three `*.drive.log` files;
- the output of the three `validate_output.py` runs;
- for T2: screenshots of the capabilities dialog and of the error;
- for every failure: the complete error text (code, message, details) and the
  browser's version string from `chrome://version` or the equivalent;
- for T4: a sentence per file, and a photograph of the screen if something
  looks wrong.
