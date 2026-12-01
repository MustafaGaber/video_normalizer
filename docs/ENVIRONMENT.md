# Environment

Audited on 2026-11-29 (Phase 0) and updated at the end of M1. Every value
below was read from a command run on this machine; nothing is assumed. Raw
command output is in `docs/logs/M0/`.

## Host

| Item | Value |
|---|---|
| OS | Windows 11 Pro 10.0.26200 (25H2), x64 |
| CPU | Intel Core i7-9850H, 6 cores / 12 threads |
| RAM | 31.8 GB |
| GPU | NVIDIA Quadro T1000, Intel UHD Graphics 630 |
| Hypervisor for the emulator | WHPX 10.0.26200, "installed and usable" (`emulator -accel-check`) |
| Regional format | `ar-EG` (reported by `flutter doctor`); UI culture `en-US` |
| Free disk at audit start | C: 12.0 GB, D: 11.8 GB |
| Free disk at the end of M1 | C: 11.6 GB (after the 16 KB image and its AVD were removed again), D: 3.6 GB (the API 34 AVD, fixtures, and about 3.7 GB of Gradle build output of the example projects, which `flutter clean` gives back) |
| macOS / Xcode | Not available. iOS code cannot be compiled or run here. |

## Toolchain

| Tool | Check | Result |
|---|---|---|
| Flutter | `flutter --version` | 3.50.1, channel stable, framework `ae9b586f34` (2026-11-18), engine `4d35714800` |
| Dart | `flutter --version` | 3.14.0 |
| JDK on `PATH` | `java -version` | Oracle Java 24.0.2 |
| JDK used for builds | `<Android Studio>\jbr\bin\java -version` | JetBrains Runtime 21.0.8 (Android Studio `AI-252.25557.131.2521.14344949`, installed at `D:\Program Files\Android\Android Studio`) |
| JRE 8 | `C:\Program Files\Java\jre1.8.0_481` | Present; used only to bootstrap `cmdline-tools` |
| Android SDK | `flutter doctor -v` | `C:\Users\HP\AppData\Local\Android\sdk` |
| Platforms | `sdkmanager --list` | android-28, 31, 33, 34, 35, 36 |
| Build-tools | `sdkmanager --list` | 30.0.3, 33.0.1, 33.0.3, 34.0.0, 35.0.0, 36.0.0, 36.1.0 |
| Platform-tools | `adb version` | 36.0.0-13206524 |
| NDK | `sdkmanager --list` | 25.1.8937393, 26.1.10909125, 27.0.12077973, 28.2.13676358, 29.0.13113456-rc1, 29.0.14206865 |
| `llvm-readelf` | file check | `ndk\29.0.14206865\toolchains\llvm\prebuilt\windows-x86_64\bin\llvm-readelf.exe` |
| `zipalign` | file check | `build-tools\36.1.0\zipalign.exe` |
| Emulator | `flutter doctor -v` | 36.2.12.0 (build 14214601) |
| Chrome | `flutter devices` | Google Chrome 158.0.8127.37 |
| Edge | `flutter devices` | Microsoft Edge 158.0.4370.45 |
| ffmpeg / ffprobe | `ffprobe -version` | 9.0.1 full build (gyan.dev). Development tool only. |
| Python | `python --version` | 3.12.1 |
| Node.js / npm | `node --version` | v22.20.0 / 11.0.0 (used only to bundle the web worker at development time) |
| git | `git --version` | 2.42.0.windows.2 |
| winget | `winget --version` | v1.29.380 |
| Network | `flutter doctor -v`, `curl` | pub.dev, Google Maven, Maven Central, npm registry and services.gradle.org reachable |

`flutter doctor -v` reported two issue categories at audit start: the missing
`cmdline-tools` (fixed below) and an incomplete Visual Studio workload, which is
irrelevant because Windows desktop is not a target.

## What was installed or created during the audit

| Change | How | Why |
|---|---|---|
| `cmdline-tools;latest` 23.0 | Legacy `tools\bin\sdkmanager.bat` run under JRE 8 | `flutter doctor` reported cmdline-tools missing; needed for `sdkmanager`/`avdmanager` |
| `system-images;android-34;default;x86_64` r2 (1.64 GB) | `android sdk install system-images/android-34/default/x86_64` | API 34 emulator required for M1 acceptance |
| AVD `vn_api34` | `avdmanager create avd -n vn_api34 -k "system-images;android-34;default;x86_64" -d pixel_5 -p D:\android_avd\vn_api34.avd` | See below |
| `system-images;android-35;google_apis_ps16k;x86_64` (3.77 GB) and AVD `vn_api35_16k` (M1) | `android sdk install system-images/android-35/google_apis_ps16k/x86_64`, `avdmanager create avd -n vn_api35_16k -k "system-images;android-35;google_apis_ps16k;x86_64" -d pixel_5` | The 16 KB run-time check. **Removed again** at the end of M1 to give the system drive its space back; the two commands recreate it |
| `system-images;android-26;default;x86_64` (3.14 GB) and AVD `vn_api26` (M1) | as above | Meant for a run on an old API level. **Removed unused**: with it the system drive had 0.36 GB left and the emulator refused to start |
| Gradle distributions 9.5.0 and 9.6.0 and their caches (about 5.4 GB under `%USERPROFILE%\.gradle`) | downloaded by the Gradle wrappers of the example projects | Needed to build |

Nothing else on the machine was modified: no global Flutter config, no
environment variables, no existing AVD, and no existing cache was touched.

### Notes on the tooling

* **`sdkmanager` is now a shim.** cmdline-tools 23.0 prints "sdkmanager is
  deprecated. Android CLI will be used instead" and forwards to `android.exe`
  (Android CLI 1.1.16919734). The shim splits the classic
  `system-images;android-34;default;x86_64` id on `;`, prints
  "Package system-images not found", and still **exits 0**. The working form is
  `android sdk install system-images/android-34/default/x86_64`.
  `avdmanager.bat` is still the classic Java tool.
* **Locale hazard.** With the `ar-EG` regional format, the JVM formats numbers
  with Arabic-Indic digits. `avdmanager` wrote `hw.ramSize=٢G` and
  `disk.dataPartition.size=١٠G` into the new AVD's `config.ini`, which the
  emulator cannot parse; the file was rewritten with ASCII digits. For the same
  reason the example apps pin the Gradle daemon locale in `gradle.properties`
  (`-Duser.language=en -Duser.country=US`), and all number formatting in the
  package's Kotlin and Swift code must name an explicit locale
  (see `DECISIONS.md`, D-030).
* **JDK selection.** Flutter did not detect Android Studio (it is installed
  outside the default location), so it would fall back to the JDK on `PATH`
  (Java 24). Every Gradle build recorded in this repository is run with
  `JAVA_HOME` pointing at the JBR 21 above, set per command, so that Gradle 8.13
  (which does not run on Java 24) and Gradle 9.x use the same JDK.

## Added for the web milestone (M3)

| Change | Where | Why |
|---|---|---|
| ChromeDriver 158.0.8127.37 | `.tools/chromedriver/` in the repository (ignored by git), from `storage.googleapis.com/chrome-for-testing-public` | `flutter drive -d chrome` needs a driver that matches the installed Chrome |
| geckodriver 0.37.1 | `.tools/geckodriver/`, from the project's GitHub releases | One run of the capability gate in the Firefox 161.0 that was already installed |
| Microsoft Edge WebDriver 158.0.4370.45 | `.tools/edgedriver/`, from `msedgedriver.microsoft.com` | Tried for Edge; Flutter's driver could not open a session with it, so it ended up unused |
| npm packages of the worker: mediabunny 1.66.5, esbuild 0.28.2, typescript 7.0.2 and their dependencies | `packages/video_normalizer_web/worker/node_modules` (ignored by git) | Building and testing the worker; development only |
| Swift 6.4.3 toolchain for Windows | installed with winget for the M2 addendum (`swiftc -parse`) and **uninstalled again** the same day | A real Swift parser for the iOS sources. Empty folders remain under `%LOCALAPPDATA%\Programs\Swift` |

For version 0.1.1 a second Flutter SDK, 3.47.6 (Dart 3.13.5), was fetched
with `git clone --branch 3.47.6` into `C:\Users\HP\.vn_tools\flutter_3.47.6`,
used for the checks of `COMPATIBILITY.md` section 2.3, and deleted again
together with the test app and the working copy next to it. The installed
Flutter 3.50.1 was not touched. Building with that SDK left Gradle 9.3.1 in
the Gradle wrapper cache.

Nothing else was installed, and no system setting was changed. Firefox 161.0
(`C:\Program Files\Mozilla Firefox`) was already on the machine.

## Emulators

| AVD | Image | Config | Status |
|---|---|---|---|
| `vn_api34` (created) | `system-images;android-34;default;x86_64` r2 | 2048 MB RAM, 4 cores, 720×1280 @ 320 dpi, 4 GB data partition, cold boot, stored in `D:\android_avd` | Boots; `ro.build.version.sdk=34`, `MemTotal: 2021096 kB`, page size 4096. Used for every integration test |
| `vn_api35_16k` (created in M1, removed after use) | `system-images;android-35;google_apis_ps16k;x86_64` | 3072 MB RAM (`-memory 3072`), 4 cores, 720×1280 @ 320 dpi, `-gpu host` | Booted; `ro.build.version.sdk=35`, `getconf PAGE_SIZE` = 16384. Used for the release check on 16 KB pages |
| `Pixel_3_API_35` (pre-existing) | `android-35;google_apis_playstore;x86_64` | not modified | not used |
| `Pixel_8_Pro_API_35` (pre-existing) | `android-35;google_apis_playstore;x86_64` | not modified | not used |

Codecs reported by the `vn_api34` image (`dumpsys media.player`):

* Decoders: `c2.android.{avc,hevc,vp8,vp9,av1,mpeg4,h263}.decoder`,
  `c2.goldfish.{h264,hevc,vp8,vp9}.decoder`, `c2.android.{aac,mp3,opus,vorbis,flac,amrnb,amrwb,raw}.decoder`
* Encoders: `c2.android.{avc,hevc,vp8,vp9,av1,mpeg4,h263}.encoder`,
  `c2.android.{aac,opus,flac,amrnb,amrwb}.encoder`

All encoders on the emulator are software codecs. Results obtained on it say
nothing about hardware-encoder behaviour on real phones; that is covered by
`docs/handoff/ANDROID_DEVICES.md`.

What the emulators cannot do, measured in M1:

* **H.264 encoding: Baseline and Main profile only**, up to Level 5, 2048×2048
  (`c2.android.avc.encoder`, `OMX.google.h264.encoder`). No High profile.
* **HEVC decoding: Main profile only** (`c2.android.hevc.decoder`), on the API
  34 and the API 35 image. `c2.goldfish.hevc.decoder` fails on a Main10 stream
  with `ERROR_CODE_DECODING_FAILED`. VP9 Profile 2 (10-bit) is decoded.
* **No `GL_EXT_YUV_target`**, which Media3's OpenGL tone mapping requires:
  absent from the extension list with SwiftShader (API 34: "OpenGL ES 3.0
  SwiftShader 4.0.0.1") and with the host GPU (API 35, `-gpu host`: "Android
  Emulator OpenGL ES Translator (Quadro T1000), OpenGL ES 3.1").

### Disk space decided what could run

The system drive had 12 GB free at the start. Two more system images and their
AVDs took it to 0.36 GB, at which point the emulator refused to start
("Your device does not have enough disk space to run avd").

* **API 26 AVD** — the brief asks for it "if disk allows". It did not allow
  both this and the 16 KB image, and the 16 KB check is a stated requirement.
  The API 26 image was removed before it was ever booted. Status: **Not
  tested** on any API level below 34; covered by
  `docs/handoff/ANDROID_DEVICES.md`.
* **16 KB page-size AVD** — created, used for the release check, and removed
  afterwards. (`system-images\android-36\google_apis_playstore_ps16k`, which
  was on the machine before, is an empty directory left by someone's
  interrupted download and was not touched.)
* **The large fixtures** (`long_30min_720p.mp4`, `large_2gb_1080p.mp4`) were
  not generated: the project drive had 4 to 6 GB free. An eight-minute
  low-resolution fixture stands in for "long" (`h264_240p_8min.mp4`); "large"
  is **Not tested**.

## Verification tiers on this machine

| Tier | Scope |
|---|---|
| A — verified here | Dart analysis/format/tests; Android Gradle builds; Android emulator runs; Chrome builds and integration tests (and, as it turned out, one check each in the installed Edge and Firefox); ffprobe validation; 16 KB ELF/zip alignment checks |
| B — cannot be verified here | Anything iOS; physical Android devices; Safari; browsers on other operating systems and machines; battery and thermal behaviour |

Tier B items are delivered as human-executable plans under `docs/handoff/` and
are marked **Not tested** everywhere they appear.
