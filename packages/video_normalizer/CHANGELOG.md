## 0.1.2

Android fixes, in `video_normalizer_android` 0.1.2:

* Fixed: `output_validation_failed` ("videoProfile expected main, was high")
  for every transcode on phones whose H.264 encoder offers the High profile.
* Changed: Dolby Vision recordings on devices without a Dolby Vision decoder
  are decoded as plain HEVC or H.264. Meant to fix `transcoding_failed` for
  such recordings on some phones; not confirmed on an affected phone.
* Changed: a source that the device's decoder does not support now fails
  with `unsupported_video_codec` and a reason, instead of
  `transcoding_failed`.

Tested on an emulator only; no phone was attached.

## 0.1.1

* Lower minimum SDK: Flutter 3.47.6 and Dart 3.13 (was Flutter 3.50 and
  Dart 3.14). No code change. Analysis, all unit tests and the smoke suite
  (Chrome, and an Android emulator from a fresh Flutter 3.47.6 app) were run
  with Flutter 3.47.6; the full suites were run with Flutter 3.50.1 only.

## 0.1.0

First development version.

* `VideoNormalizer.instance`: `normalize()`, `normalizeAll()`, `inspect()`,
  `capabilities()`, `progress()`, `cancel()`, `setMaxConcurrentJobs()`,
  `cleanupTemporaryFiles()`.
* Output: MP4 with the index first, H.264 Main Level 3.1 at up to 1280x720 and
  30 fps, 8-bit SDR BT.709, AAC-LC, upright; validated before it is returned.
  Presets `compatibility` (default), `balanced`, `highQuality`, and custom
  configurations.
* Smart Skip: compliant sources are left alone, sources that only need their
  container rewritten are remuxed, everything else is transcoded.
* Location and device metadata are removed by default.
* Target file size with a quality floor; batches; per-request progress with
  real fractions; cancellation; typed errors and warnings.
* Platforms: Android (integration tested on emulators), iOS (implemented,
  never compiled or run), web (verified in Chrome 158 on Windows). See the
  README for exactly what was tested.
