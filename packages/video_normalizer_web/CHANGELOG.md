## 0.1.2

* No change. Versioned together with `video_normalizer_android` 0.1.2, which
  fixes two failures on Android phones.

## 0.1.1

* Lower minimum SDK: Flutter 3.47.6 and Dart 3.13 (was Flutter 3.50 and
  Dart 3.14). No code change. The smoke suite passes in Chrome 158 as a debug
  and as a release build made with Flutter 3.47.6.

## 0.1.0

First development version.

* WebCodecs in a dedicated Web Worker, one worker per request; containers are
  read and written with mediabunny 1.66.5 (MPL-2.0, see
  `THIRD_PARTY_NOTICES.md`). No FFmpeg, no WebAssembly, no server.
* `Blob` and `File` inputs, read in slices; `Blob` output with `objectUrl()`,
  `download()` and `release()`.
* A capability check before any work: a browser without a required feature
  gets `BrowserCapabilityError` naming what is missing.
* The H.264 level a browser's encoder declares is verified, and corrected
  when the stream fits the requested level.
* Verified in Chrome 158 on Windows 11; smoke-tested in Edge 158; Firefox 161
  is refused for lack of an AAC encoder. Not tested elsewhere.
