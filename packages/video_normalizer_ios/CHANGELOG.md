## 0.1.2

* No change. Versioned together with `video_normalizer_android` 0.1.2, which
  fixes two failures on Android phones. As before: never compiled or run.

## 0.1.1

* Lower minimum SDK: Flutter 3.47.6 and Dart 3.13 (was Flutter 3.50 and
  Dart 3.14). No code change. As before: never compiled or run.

## 0.1.0

First development version.

* AVFoundation: `AVAssetReader` and `AVAssetWriter` with a video composition
  for transcoding, `AVAssetExportSession` pass-through for remuxing.
* Swift Package Manager and CocoaPods; iOS 15 or later; a privacy manifest.
* **Never compiled or run.** The sources were written on Windows against
  Apple's documentation and parsed with the Swift 6.4.3 front end. Expect the
  first build to need fixes. The test plan is in the repository under
  `docs/handoff/IOS.md`.
