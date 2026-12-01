# Dependencies and licences

What an app gets when it depends on `video_normalizer` 0.1.0, what only the
development of the package needs, and under which licences. Versions are the
ones resolved on 2026-12-01 (`pubspec.lock`, Gradle, `package-lock.json`).
Licences were read from each dependency's own licence file or package
metadata, not from memory.

The packages of this repository are under the BSD 3-Clause licence
(`LICENSE`).

## Shipped with an app

| Dependency | Version | Where | Licence | Notes |
|---|---|---|---|---|
| `plugin_platform_interface` | 2.1.8 (`^2.1.8`) | all platforms, Dart | BSD-3-Clause | maintained by the Flutter team |
| `meta` | 1.19.0 (`^1.17.0`) | all platforms, Dart | BSD-3-Clause | Dart team |
| `web` | 1.1.2 (`^1.1.0`) | Dart; only code compiled for the web uses it | BSD-3-Clause | Dart team |
| `flutter_web_plugins` | Flutter SDK | web | BSD-3-Clause | part of Flutter |
| Jetpack Media3: `media3-transformer`, `media3-effect`, `media3-common` | 1.11.1 | Android | Apache-2.0 | Google; brings `media3-muxer`, `-extractor`, `-container`, `-exoplayer`, `-datasource`, `-decoder`, `-database` 1.11.1 |
| Guava | 33.3.1-android | Android, through Media3 | Apache-2.0 | |
| kotlinx-coroutines | 1.9.0 | Android, through Media3 | Apache-2.0 | not used by the plugin's own code |
| mediabunny | 1.66.5 (pinned exactly) | web, inside `video_normalizer_worker.js` | MPL-2.0 | included unmodified; notice and licence text in `packages/video_normalizer_web/THIRD_PARTY_NOTICES.md` and `third_party/mediabunny/LICENSE`; released 2026-11-26 |
| Apple frameworks: AVFoundation, CoreMedia, VideoToolbox | iOS SDK | iOS | Apple SDK terms | no third-party dependency on iOS |

Not shipped, on any platform: FFmpeg or any other native media library, any
`.so` of the plugin's own, any WebAssembly module.

Obligations these licences put on an app:

* **Apache-2.0** (Media3, Guava, coroutines): keep the licence and notice
  texts available to users. These are Maven dependencies, so Flutter's own
  licence page does not list them; an app that shows open-source notices
  adds them itself.
* **MPL-2.0** (mediabunny): the library's files stay under the MPL; an app may
  ship the bundle under its own terms, and must tell its users where the
  library's source is. `THIRD_PARTY_NOTICES.md` does that; an app should
  carry the notice over into its own list of open-source software.
* **BSD-3-Clause**: reproduce the copyright notice.

## Development only

| Tool | Version | Used for | Licence |
|---|---|---|---|
| `pigeon` | 30.0.4 | generating the Dart, Kotlin and Swift channel code | BSD-3-Clause |
| `flutter_lints` | 6.0.0 | static analysis | BSD-3-Clause |
| `fake_async` | 1.3.3 | unit tests | Apache-2.0 |
| `flutter_test`, `integration_test`, `flutter_driver` | Flutter SDK | tests | BSD-3-Clause |
| `video_player` | 2.14.1 | the example app and the playback check of the integration tests | BSD-3-Clause |
| `file_picker` | 13.4.1 | the example app | MIT |
| esbuild | 0.28.2 | bundling the web worker | MIT |
| TypeScript | 7.0.2 | type-checking the web worker | Apache-2.0 |
| `@types/dom-webcodecs` | 0.1.13 | types, through mediabunny | MIT |
| ktlint | 1.8.0 | Kotlin lint | MIT |
| ffmpeg, ffprobe | 9.0.1 | generating fixtures and checking outputs on the development machine. Never invoked by, linked into or shipped with the package | LGPL/GPL (the build used is a GPL build); irrelevant to the package because nothing of it is distributed |
| ChromeDriver, geckodriver | 158.0.8127.37, 0.37.1 | browser test runs | BSD-3-Clause, MPL-2.0 |

## Maintenance

Every shipped dependency is maintained by its platform owner (Flutter, Dart,
Android) except mediabunny, which is a single-maintainer project with
frequent releases (1.66.5 was three days old when it was adopted). It is
pinned to an exact version and bundled, so an upstream change cannot reach
an app unnoticed; updating it is a deliberate rebuild of the worker
(`packages/video_normalizer_web/README.md`), followed by the Chrome suites.
