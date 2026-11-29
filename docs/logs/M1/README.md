# Logs of M1 (Dart core + Android)

Console output of the commands behind `docs/STATUS.md`, trimmed to the lines
that matter. Device logs are reduced to the test runner's own lines; the raw
logs (about a megabyte of codec chatter per run) stay in `test_outputs/`, which
is not committed.

| Files | Command | What it shows |
|---|---|---|
| `dart_analyze_format.log`, `dart_unit_tests.log` | `flutter analyze`, `dart format`, `flutter test` | Static checks and Dart unit tests |
| `ktlint.log`, `kotlin_unit_tests.log` | ktlint 1.8.0, `gradlew :video_normalizer_android:testDebugUnitTest` | Kotlin lint and JVM unit tests |
| `build_matrix.txt`, `build_<configuration>_<apk or appbundle>_release.log` | `tool\build_android_examples.ps1` | Release APK and AAB of each consumer configuration |
| `check_16kb_<configuration>.log` and `.json` | `tool/check_16kb.py` | Every `.so` of every artifact, with its alignment |
| `normalize_test.*` | `tool\run_android_integration.ps1` | The full suite on the API 34 emulator, run 4 (the final one) |
| `hdr_test.*` | the same with `-Target hdr_test.dart -Manifest hdr_manifest.json` | The HDR cases on their own |
| `android-kgp.smoke_test.*` | the same with `-Project example_agp9_kgp -Label android-kgp -Target smoke_test.dart` | The app built with the Kotlin Gradle Plugin, running |
| `android-release.*` | `tool\run_android_release_check.ps1` | The R8-shrunk release build on the API 34 emulator |
| `android-release-16k.*` | the same with `-Device emulator-5556 -Label android-release-16k` | The release build on the API 35 emulator with 16 KB pages |
| `example-release-16k.summary.txt`, `.png` | `tool\run_android_launch_check.ps1 -Device emulator-5556 -Label example-release-16k` | The ordinary example app starting on 16 KB pages |
| `build_agp9_kgp_incremental_cache_failure.log`, `smoke_drive_incremental_cache_failure.log` | – | The Kotlin incremental-cache failure on a two-drive Windows machine (`TROUBLESHOOTING.md`) |
| `run1_before_fixes/`, `run2_before_faststart/`, `run3_before_final/` | – | The earlier runs of the suite. `STATUS.md` says what each one found |

Per run of the suite: `*.drive.log` (test names and results), `*.device.log`
(what the tests reported: actions, times, sizes, warnings), `*.ffprobe.log`
and `*.ffprobe_report.json` (the host-side validation of every output),
`*.manifest.json` (what each output was expected to be, and what the plugin's
own reader saw), `*.codec_leak_check.log` (`dumpsys media.resource_manager`
after the run), `*.meminfo.csv` (the app's memory, every five seconds),
`*.capabilities.json`.
