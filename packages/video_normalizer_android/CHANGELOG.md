## 0.1.1

* Lower minimum SDK: Flutter 3.47.6 and Dart 3.13 (was Flutter 3.50 and
  Dart 3.14). No code change. Built and smoke-tested on an emulator from an
  app created with Flutter 3.47.6 (AGP 9.1.0, Gradle 9.3.1, Kotlin Gradle
  Plugin 2.4.0).

## 0.1.0

First development version.

* Jetpack Media3 Transformer 1.11.1; no native library, no FFmpeg, no
  permission.
* Analysis with `MediaExtractor` and an MP4 box scanner; settings confirmed
  against the device's encoders before decoding; scaling, frame-rate
  reduction, audio mix-down, metadata filtering; the index is moved to the
  front for recordings of any length; the output is validated before it is
  returned.
* `content://` URIs are read without copying.
* Builds with AGP 9's built-in Kotlin and with the Kotlin Gradle Plugin.
  Compatible with 16 KB page sizes.
* Integration tested on emulators only (API 34; release build also on API 35
  with 16 KB pages). HDR tone mapping and hardware encoders are not tested.
