# Status

One block per milestone, appended as work proceeds. Every claim uses exactly
one of these words:

| Status | Meaning |
|---|---|
| **Implemented** | The code exists. It was not necessarily built. |
| **Built** | It compiled or packaged on this machine, with the command recorded. |
| **Unit tested** | Covered by tests that ran here without a device or browser. |
| **Integration tested** | Ran end to end on the emulator or in Chrome here. |
| **Verified on device/browser** | Ran on a physical device or a named real browser. |
| **Not tested** | Could not be run here; a handoff document says how to. |
| **Unsupported** | Deliberately not provided. |
| **Blocked** | Attempted and stopped by something outside this project; the exact error is recorded. |

Raw console output is under `docs/logs/M<n>/`.

---

## M0 — Environment and architecture — 2026-11-29

```
Built:      flutter analyze                      -> "No issues found!" (workspace, 8 packages)
            dart format --set-exit-if-changed .  -> 0 files changed
            flutter build apk --release, three Android consumer configurations, all with the
            skeleton plugin (Gradle script + Media3 dependencies, no media code yet):
              AGP 9.5.3 / Gradle 9.6.0 / built-in Kotlin / new DSL         PASS  (48 s)
              AGP 9.3.1 / Gradle 9.5.0 / KGP 2.4.20 (unmodified template)  PASS  (853 s, first download)
              AGP 9.5.3 / Gradle 9.6.0 / builtInKotlin=false / KGP 2.4.10  PASS  (1287 s, first download)
              AGP 8.13.2 / Gradle 8.13 / KGP 2.3.21                        FAIL  -> Blocked, see below
            Versions: Flutter 3.50.1, Dart 3.14.0, JDK = JetBrains Runtime 21.0.8, Pigeon 30.0.4,
            Media3 1.11.1.
Tested:     flutter test (video_normalizer_platform_interface)  249 passed, 0 failed, 0 skipped
            flutter test (video_normalizer)                      66 passed, 0 failed, 0 skipped
            These run against a fake platform. They prove the Dart logic (presets, bitrate table,
            resolution and frame-rate rules, decision engine, target-size planner, error mapping,
            channel mapping, progress isolation and rate limiting, cancellation state machine).
            They prove nothing about native transcoding.
Verified:   pub.dev: all five package names return HTTP 404 (free) on 2026-11-29.
            Media3 1.11.1 AARs: minSdk 23, minCompileSdk 36, no .so files in transformer, effect,
            common, muxer or exoplayer.
            Emulator vn_api34 boots: API 34, x86_64, MemTotal 2021096 kB, page size 4096;
            H.264/HEVC/VP8/VP9/AV1 decoders and AVC + AAC encoders present (all software).
            example_agp9_kgp/android is byte-identical to `flutter create` output after its build
            (git status clean).
Not tested: Everything native: no media code exists yet (M1).
            iOS: no macOS on this machine                  -> docs/handoff/IOS.md (M2)
            API 26 and physical devices                    -> docs/handoff/ANDROID_DEVICES.md (M1)
            16 KB page-size run-time check                 -> decided in M1 (disk space)
Blocked:    AGP 8.x consumer build. Flutter 3.50.1 cannot build an AGP 8 project:
              without bypass: "Error: Your project's Gradle version (8.13.0) is lower than Flutter's
                               minimum supported version of 9.3.1."
              with --android-skip-build-dependency-validation:
                java.lang.NoSuchMethodError: 'com.android.build.api.dsl.ApplicationDefaultConfig
                  com.android.build.api.dsl.ApplicationExtension.getDefaultConfig()'
                  at com.flutter.gradle.FlutterPlugin$Companion.configureAbiWithoutSplits(FlutterPlugin.kt:435)
            The failure is in Flutter's own Gradle plugin, before any plugin project is configured.
            Logs: docs/logs/M0/build_agp8.13.2_*.log. Decision D-006.
Decisions:  D-001 .. D-031 (docs/DECISIONS.md). The ones a reviewer should read first:
              D-006  AGP 8.x is Blocked; AGP 9 + KGP and AGP 9 + built-in Kotlin are built instead
              D-012  fast-start is part of "compliant"; non-fast-start sources are remuxed
              D-014  MetadataPolicy defaults to stripLocation
              D-017  frame-rate rule generalised to integer factors (50 -> 25, 120 -> 30)
              D-004  SDK floor is the only tested toolchain: Dart 3.14 / Flutter 3.50
Next:       M1 - Android native layer (MediaAnalyzer, JobRegistry, TransformerEngine,
            OutputValidator), fixture generator, emulator integration tests.
```

### Findings worth knowing outside this project

* **This machine's `ar-EG` regional format breaks JVM build tools.** The Kotlin
  compile daemon names its run file with a locale-formatted timestamp
  (`kotlin-daemon.٢٠٢٦-٠٩-٢٠T….run`), the client cannot find it, and every
  Kotlin compilation waits for "Failed connecting to the daemon in 4 retries"
  before falling back. Old run files in `%LOCALAPPDATA%\kotlin\daemon` show
  this has been happening on this machine since at least September 2026.
  Adding `kotlin.daemon.jvmargs=-Duser.language=en -Duser.country=US` (or
  setting `JAVA_TOOL_OPTIONS` to the same) took an Android release build from
  1287 s to 48 s. See `TROUBLESHOOTING.md`.
* **Flutter 3.50's migrator rewrites `gradle.properties`.** If
  `android.builtInKotlin` or `android.newDsl` is absent, `flutter build`
  appends `=false`. A project that wants AGP's built-in Kotlin must set both
  flags explicitly.
* **`sdkmanager` in cmdline-tools 23.0 is a shim** over the new Android CLI and
  exits 0 when it fails to parse a classic `a;b;c` package id.
