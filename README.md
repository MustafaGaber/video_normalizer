# video_normalizer

A Flutter plugin that takes a video a user picked and produces a standardized
MP4 — H.264 + AAC-LC, SDR 8-bit, at most 720p30 by default — that plays on
current and older Android and iOS devices, before the app uploads it. All
processing is local (on-device or in-browser); no FFmpeg is bundled.

This repository is a pub workspace with the federated plugin, its example apps,
the test tooling and the documentation.

**Start here:** [`packages/video_normalizer/README.md`](packages/video_normalizer/README.md)
for how to use the package, and [`docs/STATUS.md`](docs/STATUS.md) for what has
actually been built and tested.

**Where it stands:** the Dart core and the Android implementation are done and
integration-tested on emulators (milestone M1). The iOS implementation is
written but has never been compiled or run (M2): there is no Mac here. The
web implementation is done and verified in Chrome 158 on Windows (M3); other
browsers and machines are a handoff plan. The extensions (target size,
presets, metadata privacy, batches) ran on the Android emulator and in Chrome
(M4). [`docs/FINAL_REPORT.md`](docs/FINAL_REPORT.md) is the summary of all of
it.

## Layout

```
packages/
  video_normalizer/                     app-facing package (the one dependency apps add)
    example/                            example app; also the AGP 9 + built-in Kotlin consumer
  video_normalizer_platform_interface/  models, errors, decision engine, settings resolver, Pigeon contract
  video_normalizer_android/             Kotlin, Jetpack Media3 Transformer
  video_normalizer_ios/                 Swift, AVFoundation (SwiftPM + CocoaPods)
  video_normalizer_web/                 Dart interop + WebCodecs worker
example_agp9/                           pointer to packages/video_normalizer/example
example_agp9_kgp/                       consumer fixture: unmodified Flutter template (AGP 9 + Kotlin Gradle Plugin)
example_agp8/                           consumer fixture: AGP 8.x (kept as a reproducer; Blocked on Flutter 3.50)
tool/                                   fixtures, fixture server, ffprobe validation, 16 KB check, harness
docs/                                   documentation, handoff plans, logs
```

## Documentation

| Document | What it answers |
|---|---|
| [`docs/STATUS.md`](docs/STATUS.md) | What was built, tested, verified, not tested, blocked — per milestone |
| [`docs/COMPATIBILITY.md`](docs/COMPATIBILITY.md) | The compatibility matrix: platforms, toolchains, inputs, outputs, limits |
| [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) | How the pieces fit together |
| [`docs/DECISIONS.md`](docs/DECISIONS.md) | Every choice the brief left open, with the alternative rejected and why |
| [`docs/PRESETS.md`](docs/PRESETS.md) | The output specification and the rules behind it |
| [`docs/ERRORS.md`](docs/ERRORS.md) | Every error code and when it is raised |
| [`docs/ANDROID_BUILD.md`](docs/ANDROID_BUILD.md) | Gradle integration, AGP generations, 16 KB page sizes |
| [`docs/WEB_BROWSERS.md`](docs/WEB_BROWSERS.md) | The web implementation: what a browser must provide, what was verified where, limits, hosting |
| [`docs/TROUBLESHOOTING.md`](docs/TROUBLESHOOTING.md) | Problems that were actually hit, and their fixes |
| [`docs/DEPENDENCIES.md`](docs/DEPENDENCIES.md) | Every dependency, its version and its licence; what an app has to carry over |
| [`CHANGELOG.md`](CHANGELOG.md) | What each version contains |
| [`docs/ENVIRONMENT.md`](docs/ENVIRONMENT.md) | The machine everything was built and tested on |
| [`docs/handoff/`](docs/handoff/) | Step-by-step test plans for what could not be run here: iOS (everything), physical Android devices, other browsers and machines |

## Working on it

```
flutter pub get                                   # one resolution for the whole workspace
flutter analyze
dart format --output=none --set-exit-if-changed .
flutter test packages/video_normalizer_platform_interface
flutter test packages/video_normalizer
```

Regenerate the channel code after editing the Pigeon definition:

```
cd packages/video_normalizer_platform_interface
dart run pigeon --input pigeons/messages.dart
dart format lib/src/pigeon
```

Integration tests need fixtures and a device:

```
tool\make_fixtures.ps1                            # or tool/make_fixtures.sh
tool\run_android_integration.ps1                  # the full suite; emulator-5554 by default
tool\run_android_release_check.ps1                # the release (R8) build, on a device
tool\build_android_examples.ps1                   # release APK and AAB of every consumer configuration, 16 KB check
```

ffmpeg and ffprobe are **development tools only**: they generate test inputs
and check test outputs. They are never bundled, never a runtime dependency, and
never invoked by the package.

## License

BSD-3-Clause. See [LICENSE](LICENSE).
