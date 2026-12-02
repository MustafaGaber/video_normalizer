# Decisions

Every choice made where the project brief left room, or where reality on
2026-11-29 differs from what the brief assumed. Each entry names the
alternative that was rejected and why. Entries are never rewritten; a changed
decision gets a new entry that supersedes the old one.

Format: **Decision** / **Rejected** / **Why**. Evidence, where there is any, is
a file under `docs/logs/`.

---

## Project set-up

### D-001 — The existing `clipshrink` template was replaced; nothing was lost

**Decision.** The working directory already contained an untouched
`flutter create --template=plugin` skeleton named `clipshrink`. It was committed
as-is (git tag `baseline-template`) and then replaced by the federated layout.
The repository root is the working directory; the brief's `video_normalizer/`
root is this directory.

**Rejected.** Building in a `video_normalizer/` subdirectory next to the
template (two unrelated plugin roots in one folder), or adapting the
single-package template (the brief fixes a federated layout).

**Why.** The skeleton contained no user code (every file was template output
created minutes earlier), and the baseline commit makes the replacement fully
reversible: `git checkout baseline-template`.

### D-002 — Package name `video_normalizer`

**Decision.** `video_normalizer`, `video_normalizer_platform_interface`,
`video_normalizer_android`, `video_normalizer_ios`, `video_normalizer_web`.

**Why.** All five names returned HTTP 404 from `https://pub.dev/api/packages/<name>`
on 2026-11-29, i.e. they are free. No alternatives were needed.

### D-003 — Android namespace `com.kidgenix.video_normalizer`

**Decision.** The organisation `com.kidgenix` is carried over from the
pre-existing template (`flutter create --org com.kidgenix`).

**Rejected.** Inventing an organisation such as `dev.video_normalizer`.

**Why.** It is the only organisation identifier the project owner has
expressed.

### D-004 — Minimum SDK: Dart 3.14, Flutter 3.50 (superseded by D-072 in 0.1.1)

**Decision.** Every package declares `sdk: ^3.14.0` and `flutter: ">=3.50.0"`.

**Rejected.** A lower floor (for example Flutter 3.38) to reach more apps.

**Why.** Flutter 3.50.1 / Dart 3.14.0 is the only toolchain on this machine, so
it is the only one anything has been built or tested with. Declaring support
for versions that were never run would be a claim without evidence. Lowering
the floor is a deliberate future step that needs a second SDK in CI; see D-006
for what that would also unlock.

### D-005 — Where the example apps live

**Decision.**

| Directory | Role |
|---|---|
| `packages/video_normalizer/example` | Canonical example (pub.dev shows it) **and** the AGP 9 + built-in Kotlin consumer |
| `example_agp9/` | A README pointing at the directory above |
| `example_agp9_kgp/` | The unmodified `flutter create` Android project (AGP 9 + KGP) |
| `example_agp8/` | AGP 8.13.2 + KGP; kept as a reproducer (see D-006) |

The fixture apps contain no Dart code of their own: `lib/main.dart` re-exports
the canonical example, so there is one example to maintain.

**Rejected.** Two full copies of the example (duplicated Dart code), or one app
whose Gradle files are swapped by a script (a dirty working tree after every
switch, and no way to diff the two configurations).

**Why.** The brief allows "one example with switchable Gradle variants"; thin
shells sharing one Dart package give the same coverage with every
configuration visible in the tree at once.

### D-006 — AGP 8.x cannot be built with Flutter 3.50.1: status Blocked

**Decision.** The AGP 8.x consumer build that the brief requires is recorded as
**Blocked**, with evidence, and is not counted as passing. In its place the two
consumer configurations that exist on current-stable Flutter are both built:
AGP 9 + Kotlin Gradle Plugin (the Flutter template's default) and AGP 9 +
built-in Kotlin. The AGP < 9 branch of the plugin's Gradle script is kept; its
status is *Implemented, Not tested*.

**Evidence.**

* `docs/logs/M0/build_agp8.13.2_without_bypass_validation_error.log` —
  Flutter's Gradle plugin refuses the configuration:
  `Error: Your project's Gradle version (8.13.0) is lower than Flutter's
  minimum supported version of 9.3.1.` The thresholds are in Flutter's own
  source (`DependencyVersionChecker.kt`): Gradle 9.3.1, AGP 9.1.1, KGP 2.4.10.
* `docs/logs/M0/build_agp8.13.2_with_bypass_stacktrace.log` — with the
  documented bypass (`--android-skip-build-dependency-validation`, i.e.
  `-PskipDependencyChecks=true`) the build fails while applying
  `dev.flutter.flutter-gradle-plugin`, before any plugin project is configured:

  ```
  java.lang.NoSuchMethodError: 'com.android.build.api.dsl.ApplicationDefaultConfig
      com.android.build.api.dsl.ApplicationExtension.getDefaultConfig()'
      at com.flutter.gradle.FlutterPlugin$Companion.configureAbiWithoutSplits(FlutterPlugin.kt:435)
  ```

**Rejected.**

1. *Reporting an AGP 8 pass on the strength of the AGP 9 + KGP build.* The
   brief says a passing AGP 9 build is not evidence for AGP 8, and that is
   correct: the AGP API generation differs.
2. *Installing an older Flutter SDK to build AGP 8.* It would need about 3 GB
   on a machine with roughly 10 GB free per drive, a lower SDK floor (D-004),
   and an example that avoids Flutter 3.50-only APIs (`package:material_ui`).
   That is a second supported-toolchain matrix, not a build flag.
3. *Deleting `example_agp8/`.* It is the reproducer for this finding and the
   starting point if the floor is ever lowered.

**Why.** The failure is inside Flutter, not inside this package, and it is not
something a plugin can work around. A consumer of `video_normalizer` 0.1.0 runs
Flutter >= 3.50 (D-004), and Flutter 3.50 cannot build an AGP 8.x project at
all, so an "AGP 8.x consumer of this package" cannot currently exist. What the
requirement protects — that the plugin works whether Kotlin comes from the
Kotlin Gradle Plugin or from AGP itself — is verified by the two AGP 9
configurations.

**To lift the block:** lower the SDK floor, add an older Flutter SDK to CI, and
run `example_agp8` there. It is listed under remaining work in `STATUS.md`.

---

## Architecture

### D-007 — One Pigeon definition for Android and iOS, callback-style async

**Decision.** `video_normalizer_platform_interface/pigeons/messages.dart`
generates the Dart side (into the platform interface), the Kotlin side (into
`video_normalizer_android`) and the Swift side (into `video_normalizer_ios`).
Asynchronous host methods use `@asyncCallback`.

**Rejected.** A separate Pigeon file per platform package (the flutter/packages
convention); `@async`.

**Why.** The brief asks for "the same Pigeon contract" on iOS. Generating both
from one file makes that true by construction rather than by review.
Pigeon 30 turns `@async` into Kotlin `suspend` functions, which need
`kotlinx-coroutines`; the brief forbids coroutines "unless used", and callbacks
keep the dependency list at Media3 only.

### D-008 — The decision engine and the settings resolver live in Dart

**Decision.** Skip/remux/transcode, dimensions, frame rate, bitrate, the audio
plan and the target-size plan are computed once, in pure Dart. A platform
receives a fully specified job and executes it.

**Rejected.** Implementing the rules natively on each platform.

**Why.** Three implementations of the same rules would drift, and none of them
could be covered by `flutter test`. The brief's own unit-test list (bitrate
table, resolution and frame-rate rules, decision engine on synthetic
`VideoInfo`) presupposes Dart. What must be native stays native: analysis, the
live-encoder check, processing and validation.

### D-009 — FIFO scheduling is native on Android and iOS

**Decision.** The "one job at a time, at most two" limit and the FIFO queue are
enforced by the process-wide native `JobRegistry`. On the web, which has a
single engine, the web package enforces it in Dart.

**Rejected.** One queue in the Dart facade for all platforms.

**Why.** The limit exists because codec instances and memory are scarce on
low-end devices, and those are per process. A Dart-side queue is per isolate,
so two Flutter engines (add-to-app, background isolates) could each start a
transcode. The brief also places native task state in a process-wide registry.

### D-010 — Validation runs natively, inside the job

**Decision.** A job is "process, validate, then rename to the final name". The
platform reopens its own output with its own reader before reporting success.

**Rejected.** Validating from Dart after the job returned.

**Why.** If the Flutter engine that started a job has gone away, nobody would
validate, and an unvalidated file would sit under its final name. Doing it in
the job means a non-conforming file never exists under a name a caller sees.

### D-011 — Error class names

**Decision.** The classes the brief names are kept exactly (`InvalidInput`,
`HdrConversionUnsupported`, `EncoderConfigurationUnsupported`,
`InsufficientStorage`, `TargetSizeUnreachable`, `OutputValidationFailed`,
`BrowserCapabilityError`). The rest follow the same style, one class per code.
Three names are prefixed because the bare word would be unhelpful or clash:
`NormalizationCancelled` (`cancelled`), `NormalizationTimeout` (`timeout`),
`InternalError` (`internal`).

**Why.** One sealed class per stable code makes an exhaustive `switch`
possible. The codes themselves are exactly the brief's 22.

---

## Output specification

### D-012 — "Compliant" includes fast-start; non-fast-start sources are remuxed

**Decision.** A source that meets every stream criterion but has its `moov` box
after the media data is **remuxed**, not skipped. This is controlled by
`VideoNormalizationConfiguration.ensureFastStart`, default `true`.

**Rejected.** (a) Skipping such sources, because the brief's compliance list
does not mention atom order. (b) Transcoding them, because the brief says
"otherwise → transcode".

**Why.** The output specification says every output is fast-start. Skipping
would return a file that violates it; transcoding would re-encode a perfectly
good stream, lose quality and take minutes, to move an index. Remux is exactly
the operation that fixes a container-level deficiency and nothing else. The
result reports `action: remuxed` with the reason `notFastStart`, and the option
can be switched off. The acceptance fixture `h264_720p30_aac_compliant.mp4` is
generated fast-start and is skipped.

### D-013 — Container-level and stream-level reasons

**Decision.** `NormalizationReason` marks each reason as stream-level (forces a
transcode) or container-level (a remux is enough). Only two reasons are
container-level: metadata to strip, and atom order (D-012). A QuickTime
container or an extra track is stream-level: such sources are **transcoded**,
as the brief's precedence says, even though a remux could technically fix some
of them.

**Rejected.** Remuxing every source whose only problem is the container (for
example H.264 + AAC in `.mov`).

**Why.** The precedence is a fixed decision of the brief ("compliant + metadata
to strip → remux; otherwise → transcode"), and no technical blocker forces a
deviation. Widening the remux path is a possible later optimisation; it is
listed under remaining work.

### D-014 — Default `MetadataPolicy` is `stripLocation`

**Decision.** Location and recording-device metadata are removed by default.

**Rejected.** `preserve` as the default.

**Why.** The use case is teachers uploading phone recordings for students. GPS
coordinates of a teacher's home serve no playback purpose and should not be
distributed by default. The cost is small: a compliant source that carries such
metadata is remuxed instead of skipped. "Device metadata" means make, model and
OS/software version keys; the muxer tag written by ffmpeg and others (`©too`)
is not a device identifier and is ignored, so ordinary compliant files are
still skipped.

### D-015 — Unknown metadata presence counts as present

**Decision.** When a platform cannot tell whether location metadata is present,
the decision engine assumes it may be, and remuxes.

**Why.** A privacy feature should fail closed. Every other "unknown" also
prevents a skip (D-016).

### D-016 — A source is skipped only when every criterion was positively confirmed

**Decision.** Each property that analysis could not read produces its own
`…Unknown` reason and forces a transcode.

**Rejected.** Treating unknown as "probably fine".

**Why.** The brief requires that unreported fields are never guessed. Skipping
on the strength of a guess would hand back an unverified file.

### D-017 — Frame-rate rule generalised to integer factors

**Decision.** Above the maximum frame rate, a constant-frame-rate source is
decimated by the smallest integer factor that brings it to the maximum or
below, provided the result is at least 80 % of the maximum (24 fps for a 30 fps
limit): 60 → 30, 59.94 → 29.97, 50 → 25, 48 → 24, 90 → 30, 120 → 30. Otherwise
(for example 40 fps, or any variable-frame-rate source) frames are dropped by
timestamp so the rate does not exceed the maximum. Timestamps of kept frames
are never changed.

**Rejected.** The literal rule "reduce to 30, or to exactly half when the
source is 60/59.94", which sends 50 fps to an uneven 30 fps and leaves 120 fps
undefined.

**Why.** The brief's stated reason for halving is "to keep motion even". An
integer factor does that for every source rate, and the two cases the brief
names behave exactly as written.

### D-018 — Bitrate clamp order: floor first, source cap last

**Decision.** `bitrate = bpp × w × h × fps`, raised to the 300 kbps floor,
limited to what the H.264 level allows, then capped at the source video bitrate
when known.

**Rejected.** Applying the floor last, which would encode a 150 kbps source at
300 kbps.

**Why.** The brief says "never above source bitrate". With the cap applied
last, "never" holds without exception; the floor only prevents the formula from
choosing too little for small pictures.

### D-019 — What "compliant audio" means, and the re-encode target

**Decision.** Audio is passed through when it is AAC-LC, mono or stereo, at
most 48 kHz. Anything else is re-encoded to AAC-LC at 48 kHz — or 44.1 kHz when
the source is 44.1 kHz — mono for mono sources, stereo otherwise (more than two
channels are mixed down). High Quality uses 96 kbps for mono, which the brief
does not specify.

**Rejected.** Re-encoding AAC-LC at 22.05 or 32 kHz to reach 48 kHz.

**Why.** The brief says audio is re-encoded "only when it is not already
compliant" and defines compliant as "AAC-LC audio or no audio". AAC-LC at
standard rates from 8 to 48 kHz is in Android's mandatory decoder set and plays
on iOS; re-encoding it would only lose quality. The 48/44.1 kHz rule is applied
where audio is re-encoded anyway.

### D-020 — `HdrFallback.passThrough` means "encode without tone mapping"

**Decision.** `HdrFallback.fail` (default) raises `HdrConversionUnsupported`
when no tone-mapping path exists. `HdrFallback.passThrough` continues by
interpreting the HDR samples as SDR; the picture looks washed out and the
result carries the warning `hdr_not_tone_mapped`.

**Rejected.** Interpreting pass-through as "keep HDR in the output".

**Why.** The output is 8-bit H.264 Main or High, which cannot carry HDR. The
only meaningful fallback is to skip the conversion, and that must be an
explicit, visible choice.

### D-021 — Portrait video is encoded upright; rotation metadata is a reported fallback

**Decision.** On Android, `Transformer.Builder.setPortraitEncodingEnabled(true)`
makes a 720×1280 output 720×1280 in pixels with rotation 0. If the encoder
rejects the portrait size but accepts the swapped one, the video is encoded in
landscape with rotation metadata and the result carries
`rotation_metadata_used`.

**Rejected.** Media3's default (encode portrait as landscape + rotation
metadata) as the only path.

**Why.** The brief asks for "rotation = 0 with upright pixels", and the output
table also accepts the `tkhd` matrix. Upright pixels are the most compatible
with naive players; the fallback keeps devices with landscape-only encoders
working instead of failing, and says so.

### D-022 — Media3's encoder fallback is disabled; the only adjustment is a reported level change

**Decision.** `DefaultEncoderFactory.setEnableFallback(false)`. Before
encoding, the requested profile and level are checked against `MediaCodecList`;
if the level is not supported, the highest supported level below it is used and
`encoder_level_lowered` is reported. Anything else that does not fit raises
`encoder_configuration_unsupported`.

**Rejected.** Media3's built-in fallback, which may change resolution, bitrate,
profile or even the codec and only notifies a listener.

**Why.** The brief forbids silently substituting a different output
configuration.

### D-023 — Progress rate limiting by coalescing; terminal events exempt

**Decision.** At most four events per second per request. Updates that arrive
faster are coalesced: the newest is delivered when the next 250 ms slot opens.
`completed`, `cancelled` and `failed` are delivered immediately and replace any
pending update.

**Rejected.** Dropping throttled updates (the last value could be lost) or
exempting every stage change (several per 100 ms at start-up).

**Why.** Listeners always end up with the newest state, the limit holds for
intermediate stages, and the one event that must never be lost is never
delayed.

---

## Files

### D-024 — A skipped source is its own output

**Decision.** For `action: skipped`, `result.output` refers to the source
(`isSourceFile == true`), nothing is copied, and `release()` deletes nothing.
For a content URI there is no path; `FileVideoOutput.sourceInput` carries the
original input.

**Rejected.** Copying the source into the temp directory to have a uniform
"output file".

**Why.** Copying a compliant multi-hundred-megabyte file to tell the caller it
needs no work wastes storage and time, both scarce on the target devices.

### D-025 — Destination semantics

**Decision.** A destination equal to the source is rejected with
`invalid_input`. Work is written to `<destination>.part`; an existing file at
the destination is replaced only by an atomic rename after validation.
`release()` never deletes a file at a caller-supplied destination.

**Why.** "Never overwrite the user's source file" is absolute. Replacing an
existing destination only after success means a failed run leaves the previous
file intact.

---

## Tooling and testing

### D-026 — Test harness: a local fixture server instead of `adb push`

**Decision.** Integration tests download fixtures from, and upload outputs to,
`tool/fixture_server.py` on the development machine (`10.0.2.2` from the
emulator, `localhost` from Chrome). `flutter drive` runs the tests; the
host-side driver validates every returned file with ffprobe.

**Rejected.** `adb push` into app storage (scoped-storage rules differ per API
level and do not exist on the web), or bundling fixtures as app assets (they
would bloat the release APK used for the size and 16 KB checks, and loading an
asset reads it into memory).

**Why.** One harness serves Android and the web, needs no storage permission,
and puts the outputs on the host where ffprobe is.

### D-027 — "Java 17 toolchain" means Java 17 source and target levels

**Decision.** `compileOptions` and the Kotlin `jvmTarget` are set to 17. No
Gradle toolchain is declared.

**Rejected.** `kotlin { jvmToolchain(17) }`.

**Why.** A Gradle toolchain makes the *consumer's* build require an installed
JDK 17 or toolchain auto-provisioning, which needs a settings plugin — and the
brief forbids requiring edits to the consumer's `settings.gradle`. Bytecode
level 17 gives the same guarantee without that.

### D-028 — Kotlin compiler options are set by task type

**Decision.** `tasks.withType<KotlinJvmCompile>().configureEach { … }` instead
of the `kotlin { }` accessor.

**Why.** The `kotlin` extension accessor only exists in the script if Kotlin
support was registered before the script was compiled. That is true under
built-in Kotlin, and under KGP only when something applied it earlier. The task
type is on the classpath in every supported configuration.

### D-029 — `compileSdk` 36, `minSdk` 24

**Decision.** `compileSdk = 36`, `minSdk = 24`.

**Rejected.** `compileSdk = 37` (platforms 37.0–37.2 are published).

**Why.** `minSdk` 24 is Flutter 3.50.1's default (`FlutterExtension.kt`) and is
above Media3 1.11.1's minimum of 23 (read from the AAR manifests).
`compileSdk` 36 is Flutter 3.50.1's default and Media3 1.11.1's
`minCompileSdk`; a library that compiles against a newer SDK than the consuming
app makes that app's build fail Flutter's compile-SDK check. "Latest stable"
is therefore read as the latest that every supported consumer has.

### D-030 — Locale-independent formatting everywhere

**Decision.** All number and date formatting in Kotlin and Swift names an
explicit locale (`Locale.ROOT` / `en_US_POSIX`). The example apps pin the
Gradle and Kotlin daemon locales in `gradle.properties`.

**Why.** This machine's regional format is `ar-EG`. During the audit that
produced an unparseable AVD config (`hw.ramSize=٢G`) and a Kotlin daemon that
could never be reached because its run file is named with Arabic-Indic digits
(`docs/logs/M0/`, `ENVIRONMENT.md`); the first Android build took 1287 s
instead of 48 s because of it. The same class of bug in the plugin would
corrupt file names or channel data on users' phones.

### D-031 — AVD location and API levels

**Decision.** One AVD, `vn_api34` (API 34, x86_64, 2 GB RAM), stored in
`D:\android_avd`. No API 26 AVD.

**Why.** Disk: about 10 GB free on C: and 12 GB on D: at the start. The brief
makes the API 26 AVD conditional on disk space. 2 GB RAM mirrors the low-end
target device.

**Update, M1.** A second AVD with 16 KB pages (`vn_api35_16k`, API 35) was
created for the 16 KB run-time check, which the brief asks for whenever such
an image can be created, and removed again afterwards. An API 26 image was
also downloaded; with both on disk the system drive had 0.36 GB left and the
emulator refused to start, so the API 26 image was removed unused. Given the
choice, the stated requirement (16 KB) won over the conditional one (API 26).
See `ENVIRONMENT.md`.

---

## Android implementation (M1)

### D-032 — `media3-container` as a compile-only dependency

**Decision.** Besides `media3-transformer`, `media3-effect` and `media3-common`,
the plugin declares `compileOnly("androidx.media3:media3-container")`.

**Rejected.** Identifying metadata entries by class name
(`entry.javaClass.simpleName == "Mp4LocationData"`), which needs no fourth
artifact.

**Why.** The metadata filter must recognise `Mp4LocationData`,
`MdtaMetadataEntry` and `XmpData`. Matching by name breaks silently when the
consumer's release build renames classes with R8 — and a privacy filter that
silently stops working is the worst kind of failure. Referring to the types
keeps the check correct under any shrinker. `media3-container` is already a
runtime dependency of `media3-transformer`, so `compileOnly` adds nothing to
the app; it only makes the types visible to the compiler.

### D-033 — Truncated files are rejected during analysis

**Decision.** If a top-level box declares more bytes than the file contains,
analysis fails with `invalid_input` (`reason: truncated`), before any codec is
created. This also covers files that kept their index but lost part of their
media data.

**Rejected.** Processing what is there.

**Why.** Salvaging would produce a shorter video than the one the user picked
without saying so, and the duration check would then fail anyway, after minutes
of work. An interrupted copy or download is something the user must fix by
picking the file again.

### D-034 — The nominal frame rate is measured, the average is counted

**Decision.** On Android, `VideoInfo.frameRate` is measured from the
presentation times of the first 240 video samples, read from the sample index
without touching media data:

* when all intervals lie within 2 ms of each other the track has a constant
  frame rate, and the rate is `10^6 / mean(Δt)`;
* otherwise it is `10^6 / median(Δt)`, the rate the recording runs at when it
  does not skip frames.

`averageFrameRate` is the exact frame count divided by the track duration.

**Rejected.** `MediaFormat.KEY_FRAME_RATE` alone.

**Why.** For MP4 the platform extractor derives that key from frame count and
duration and rounds it to an integer: 29.97 becomes 30, and a variable-frame-rate
recording is indistinguishable from a constant one. The frame-rate rule needs
both numbers: 59.94 must be recognised to be halved to 29.97, and a clip that
is nominally 30 fps but averages 22.5 fps must be recognised as variable.
`KEY_FRAME_RATE` remains the fallback.

The mean is used for constant rates because single timestamps can be rounded:
WebM stores milliseconds, so a 30 fps track has intervals of 33 and 34 ms. Its
median interval, 33 ms, reads as 30.3 fps, which is above a 30 fps limit. The
first emulator runs showed exactly that: both WebM fixtures were given the
reason `frameRateTooHigh`. `FrameRateEstimatorTest` covers the cases.

### D-035 — Bitrates come from the sample tables

**Decision.** Video and audio bitrates are computed from the sum of the sample
sizes in `stsz`/`stz2` divided by the track duration. `MediaFormat.KEY_BIT_RATE`
is the fallback for containers the box scanner does not read.

**Rejected.** `KEY_BIT_RATE` alone (absent in most camera recordings), or
file size divided by duration (an estimate that includes the other tracks).

**Why.** "Never above the source bitrate" needs the source bitrate. The sample
table gives the exact figure for the cost of reading a few kilobytes, and an
exact figure is not a guess.

### D-036 — Frame counts, not frame rates, are validated

**Decision.** After a transcode, validation compares the number of frames in
the output with the number expected from the source (all of them, or every
n-th), with a tolerance of two frames or 1 %. Only when frames are dropped by
timestamp, or when the source's count is unknown, is the average rate checked
against a bound instead.

**Why.** A count is exact and independent of how durations are rounded; a rate
comparison needs tolerances that would also hide a real problem, and it is
meaningless for variable-frame-rate sources.

### D-037 — The verified encoder is the encoder that is used

**Decision.** `EncoderSettingsVerifier` picks one concrete H.264 encoder that
supports the resolved size, bitrate, profile and level (hardware encoders are
tried first), and that encoder is handed to Media3 through a custom
`EncoderSelector`. An encoder that needs no adjustment is preferred over one
that needs a lowered level or landscape encoding, even if the latter is a
hardware encoder.

**Why.** If verification and encoding could pick different encoders, the check
would prove nothing. Preferring an exact match keeps adjustments to the cases
where no encoder on the device can do what was asked.

### D-038 — Media3's 400 kB index reservation is accepted (superseded by D-039)

*Superseded during M1 by D-039, before any release. Kept for the reasoning that
turned out to be wrong: the padding was the visible half of a larger problem.*

**Decision.** Outputs written through Media3's `InAppMp4Muxer` in streamable
mode start with `ftyp`, `moov`, a `free` box, then `mdat`. The writer reserves
a fixed 400 000 bytes for the index (`Mp4Writer.DEFAULT_MOOV_BOX_SIZE_BYTES`,
read from the 1.11.1 bytecode) and pads whatever the index does not need. The
padding is left in place.

**Rejected.** A second pass that removes the `free` box, which means rewriting
every chunk offset and copying the whole file once more; or the platform
`MediaMuxer`, which cannot write the index first at all.

**Why.** Fast-start is part of the output specification and only the in-app
muxer provides it. The padding is at most 400 kB: about 12 % of a 10-second
test clip, but under 1 % of a five-minute lesson. A second full-file copy on a
low-end phone costs more (time, flash wear, and temporarily twice the storage)
than it saves. The consequence is visible and reported honestly: remuxing a
short compliant file makes it slightly larger, and the result then carries the
warning `output_larger_than_source`.

### D-039 — The plugin moves the index to the front itself

**Decision.** Media3's `InAppMp4Muxer` runs with streamable output switched
off, so it writes `ftyp`, `mdat`, `moov`. When the export has finished,
`FastStartRelocator` moves `moov` in front of `mdat` in place and adds the
distance to every chunk offset (`stco`, `co64`); only then is the file
validated. Every output takes this path, whatever its length.

**Rejected.**

* *Streamable mode (D-038).* The reservation is a constant:
  `Mp4Writer.DEFAULT_MOOV_BOX_SIZE_BYTES = 400_000`. `maybeWriteMoovAtStart()`
  writes the index there only if it fits and otherwise writes it at the end of
  the file; the Javadoc of `setAttemptStreamableOutputEnabled` says so:
  "Setting to true does not guarantee a streamable MP4 output." Media3's index
  costs about 12 bytes per sample (measured: 444 914 bytes for 14 400 video
  and 22 501 audio samples), so 400 000 bytes last for roughly seven minutes
  of 30 fps video with 48 kHz AAC. A 30-minute lesson, the main use of this
  package,
  would have come out with the index at the end, failed validation and been
  reported as `output_validation_failed`. No 10-second fixture can show that;
  it was found by reading the muxer's source because of the padding.
* *`InAppMp4Muxer.Factory.setFreeSpaceAfterFileTypeBoxBytes`.* It adds a
  separate `free` box. The index is never written into it.
* *Relocating only when the index did not fit.* Two code paths, and the rare
  one would be the one no short fixture exercises.
* *Copying into a second file*, as `qt-faststart` does. That needs the output's
  size in free storage a second time; moving in place needs none.
* *The platform `MediaMuxer`.* It always writes the index last, so nothing
  would be gained.

**Why.** Fast-start is part of the output specification and validation
enforces it. A mechanism that holds for six minutes but not for sixty is a
trap. Doing the move always means the same code runs in every test: each
output of every suite run is re-read by `MediaExtractor`, played by ExoPlayer
and probed by ffprobe. It also removes the padding, so a remuxed short clip is
no longer larger than its source.

**Cost and safety.** One more sequential pass over the output (1 MiB blocks,
16 MiB per looper turn so that a cancellation is served in between), reported
as the stage `finalizing` with a real fraction, and no extra storage. It only
ever touches the `.part` file. The relocator accepts exactly one layout
(`ftyp`, padding boxes, one `mdat`, one `moov`), checks that every chunk
offset points into the media data before it writes anything, and widens
32-bit offset tables that would overflow. Anything else it refuses without
changing a byte; validation then fails with the fast-start mismatch and the
reason. `FastStartRelocatorTest` covers it on the JVM; the emulator suite runs
an eight-minute fixture, whose index is 444 914 bytes, through both the remux
and the transcode path.

### D-040 — Release builds are checked by an app that drives itself

**Decision.** `integration_test/release_check.dart` is a plain `main()` that
downloads fixtures, normalizes them, uploads the outputs and reports each step
to logcat and to the fixture server. `tool/run_android_release_check.ps1`
builds it with `flutter build apk --release`, installs it, waits for its
`DONE` line, scans logcat for load failures and crashes, and validates the
outputs with ffprobe. The INTERNET permission it needs is merged into the
release manifest only when the build is given `-PvnReleaseCheck=true`.

**Rejected.** Treating a successful `flutter build apk --release` as proof;
`flutter drive` in release mode (there is no VM service to drive); adding the
INTERNET permission to the example's main manifest (the example shows that the
plugin needs no permission).

**Why.** Release builds are what ships, and R8 has shrunk and renamed the
Kotlin and Java code in them. Media3, Pigeon and the plugin's own classes all
have to survive that. The same script, pointed at a 16 KB emulator, is the
run-time half of the 16 KB check.

### D-041 — A second HDR fixture that software decoders can read

**Decision.** `vp9_hlg_10bit.webm` (VP9 Profile 2, 10-bit, HLG, BT.2020) is
generated next to the brief's `iphone_hevc_hdr_portrait.mov`, and both run
through the same HDR test.

**Why.** The emulator images decode HEVC with Main profile only
(`c2.android.hevc.decoder`: `ProfileMain`; `c2.goldfish.hevc.decoder` fails on
the Main10 stream with `ERROR_CODE_DECODING_FAILED`), so the iPhone fixture
can be analysed there but never decoded. Android's software VP9 decoder does
handle 10-bit. With it, three of the four HDR behaviours are exercised on the
emulator: detection, the typed `hdr_conversion_unsupported` failure, and the
explicit `HdrFallback.passThrough`. The fourth, tone mapping itself, needs
`GL_EXT_YUV_target`, which the emulator's GLES translator offers neither with
SwiftShader nor with the host GPU (`-gpu host`, NVIDIA Quadro T1000); it stays
**Blocked** here and is the first item of `handoff/ANDROID_DEVICES.md`.

### D-042 — The bit depth of VP9 Profile 2 and 3 is reported as unknown

**Decision.** When only `MediaFormat.KEY_PROFILE` is available for a VP9
track, Profile 0 and 1 are reported as 8-bit and Profile 2 and 3 with
`bitDepth = null`.

**Why.** Those profiles mean "10 or 12 bit". A field that cannot be read is
null, never a likely value. The decision engine treats an unknown depth like a
high one: the file is transcoded.

### D-043 — "Larger than the source" means more than one percent larger

**Decision.** The warning `output_larger_than_source` is reported when the
output exceeds the source by more than 1 %
(`VideoNormalizationWarning.sizeGrowthTolerance`).

**Rejected.** Any growth at all.

**Why.** A remux copies the streams and writes a new index, and two muxers
never produce the same index: the remuxed GPS fixture is 373 bytes (0.01 %)
larger than its source although a metadata box was removed. A warning on that
teaches callers to ignore the warning. One percent is far above index noise
and far below any growth a caller would care about.

### D-044 — The source bounds the output as a whole, not only its video

**Decision.** The video bitrate is capped twice: at the source's video bitrate
when the platform can read it, and at the source's overall bitrate (size
divided by duration) minus the bitrate the output audio will have. The lower
bound applies (`EncoderSettingsResolver.sourceVideoBitrateBound`). This
extends D-018; the clamp order is unchanged.

**Rejected.** The video bitrate alone (D-018 as first written). The overall
bitrate alone as a substitute when the video's is unknown, which was the first
fix for WebM.

**Why.** Found on the emulator. WebM carries no per-track bitrates, so the
first runs encoded a 2.08 Mbps VP9 file at the preset's 2.21 Mbps and made it
larger. Capping the video at the overall 2.08 Mbps still produced a larger
file, because 128 kbps of AAC came on top. "Never above the source" is a
statement about the file the user gets back, so the budget has to include the
audio. For MP4 sources with pass-through audio nothing changes: the overall
bitrate minus the audio is never below the video's own.

**Limit, observed.** A bound on the target is not a bound on the result. The
emulator's software encoder does not go below about 2.1 Mbps for the 720p test
pattern whatever it is asked for, so those two outputs are still larger than
their sources and carry `output_larger_than_source`.

---

## iOS implementation (M2)

None of what follows has been compiled or run. Each entry says what was
chosen and why; `handoff/IOS.md` says how to find out whether it holds.

### D-045 — `AVMutableVideoComposition`, although the iOS 26 SDK deprecates it

**Decision.** The reader's video composition is an `AVMutableVideoComposition`
with one instruction and one layer instruction, built by hand.

**Rejected.** `AVVideoComposition.Configuration`, the replacement the iOS 26
SDK names; `AVMutableVideoComposition(propertiesOf:)` (deprecated in iOS 18)
and its async successor (iOS 16).

**Why.** The package's floor is iOS 15, and the replacement exists on iOS 26
only. Building the composition by hand uses nothing newer than iOS 11. The
price is deprecation warnings when building with a current Xcode. The same
reasoning selects `exportAsynchronously(completionHandler:)` for the remux
(deprecated in iOS 18; its successor entered the SDK with Xcode 16).

### D-046 — Frame times come from the source track; frames are dropped, never resampled

**Decision.** `sourceTrackIDForFrameTiming` is set to the video track, so the
composition renders every source frame once, at its own presentation time.
Frame-rate reduction happens after that, in `FrameSelector`: keep every n-th
frame, or drop a frame that comes sooner than one frame interval of the cap
after the last one kept.

**Rejected.** Setting the composition's `frameDuration` to the target rate and
letting AVFoundation resample.

**Why.** The brief asks for dropping at the reader output while preserving
presentation times. Resampling would give a variable-frame-rate recording a
constant rate, duplicate or drop frames at its discretion, and make the frame
count unpredictable, which is the one exact thing validation can check
(D-036). The two rules are the ones Android applies, so a 60 fps recording
loses the same frames on both platforms.

### D-047 — The nominal frame rate on iOS is approximated

**Decision.** `frameRate` is one over the track's `minFrameDuration`, unless
that is within 5 % of the average frame rate, in which case the average is
reported. `averageFrameRate` is exact: the sample count from `stsz` divided by
the track duration, as on Android.

**Rejected.** Reading the first 240 sample times as Android does (D-034).
`AVSampleCursor` would allow it, but only from iOS 16; reading the samples
with an `AVAssetReader` would read megabytes of media data in `inspect()`.

**Why.** For a constant frame rate the shortest frame duration differs from
the average only by timestamp jitter, and the average is the better number.
When frames were skipped, the shortest duration is the rate the recording runs
at otherwise, which is what "nominal" means. The 5 % line is a judgement, not
a measurement; `h264_vfr` (30 fps nominal, 22.7 average) and the 60 fps
fixture are on either side of it.

### D-048 — No lower level to fall back to on iOS

**Decision.** The writer's settings are confirmed with
`AVAssetWriter.canApply(outputSettings:forMediaType:)` before reading starts.
If they are refused, the job fails with `encoder_configuration_unsupported`.

**Rejected.** Trying the next lower H.264 level, as Android does with a
warning.

**Why.** On Android the encoder publishes the highest level it supports, so
"the highest supported level below the target" is a fact that can be read. On
iOS `AVVideoProfileLevelKey` takes one of a fixed set of strings and the
writer answers yes or no; walking down the levels would be guessing at a
configuration nobody asked for. Every iPhone that runs iOS 15 encodes Main 3.1
and High 4.0, so the case is theoretical; when it happens, it is reported.

### D-049 — One serial queue per job, partial files named `<id>.part.mp4`

**Decision.** Each job owns a serial `DispatchQueue` on which its state
machine and the reader and writer callbacks run. The registry is guarded by a
lock. The partial file keeps the `.mp4` extension.

**Why.** Android binds every job to one looper thread because Media3 requires
a looper. AVFoundation requires nothing of the sort, and with two jobs allowed
at once a shared serial queue would make one job's sample pump wait for the
other's. The guarantee that matters is unchanged: per job, nothing runs
concurrently, so a cancellation cannot interleave with a sample being
appended. The extension stays because `AVAssetExportSession` checks it against
the output file type.

### D-050 — What iOS reports about its encoders

**Decision.** `capabilities()` reports whether an MP4 writer accepts H.264 and
AAC settings (asked of `AVAssetWriter`), and the names of the H.264 encoders
(from `VTCopyVideoEncoderList`). The largest picture size and the highest
level per profile are reported as unknown. HDR to SDR conversion is reported
as supported.

**Why.** AVFoundation offers no query for the limits, and a value that cannot
be read is null (the Dart side then skips its early check and leaves the
decision to the writer). VideoToolbox is used for the names only, which is the
"hardware-encoder probing" the brief allows it for. "Supported" for HDR is the
documented behaviour of a video composition with explicit colour properties;
it is the first thing to verify on a device.

### D-051 — WebM is `unsupported_container` on iOS

**Decision.** When AVFoundation cannot open a file and the box scanner
recognises it as WebM or Matroska, the error is `unsupported_container`, not
`invalid_input`.

**Why.** "Not a video" would be untrue, and the difference matters to an app:
the same file works on Android. This is the one input class where the two
mobile platforms differ; the integration suite expects the typed error on iOS.

### D-052 — Metadata on iOS

**Decision.** A transcode writes no metadata (`AVAssetWriter.metadata` is
empty) when location is to be stripped, and the source's metadata otherwise.
A remux applies `AVMetadataItemFilter.forSharing()` when location is to be
stripped. In both cases validation requires the result to contain neither
location nor device entries.

**Why.** `forSharing()` is the only filter the export session offers. Apple
documents it as removing user-identifying items "such as location"; whether it
also removes make, model and software is not stated. If it does not, the job
fails with `output_validation_failed` naming `hasDeviceMetadata`, which is the
honest outcome and is listed in the handoff as something to watch for.

### D-053 — The XCTests live in the example's existing test file

**Decision.** All iOS unit tests are in
`packages/video_normalizer/example/ios/RunnerTests/RunnerTests.swift`. Fixture
tests find their files through the environment variable `VN_FIXTURES`.

**Rejected.** Several test files; a test target inside the Swift package;
fixtures as bundle resources.

**Why.** Adding files or resources to an Xcode target means editing
`project.pbxproj`, which cannot be done reliably without Xcode. The one file
that is already in the target needs no project change. The package itself
depends on the Flutter framework, so `swift test` cannot build it alone. On a
simulator a test can read the Mac's disk, so a path is enough.

## Web implementation (M3)

### D-054 — mediabunny reads and writes the containers

**Decision.** The worker uses mediabunny 1.66.5 (MPL-2.0) to demux MP4, MOV,
WebM and Matroska and to mux MP4. The version is pinned exactly in
`worker/package.json` and `package-lock.json`; the bundle is checked in.

**Rejected.** mp4box.js with mp4-muxer: mp4box.js reads ISO files only, so
WebM sources would need a third library, and mp4-muxer's own README points to
mediabunny as its successor. Writing a demuxer and a muxer by hand.

**Why.** One maintained library (last release 2026-11-26, three days before
this evaluation) covers every container the fixtures use, reads a `Blob` in
slices, and writes through a stream target. MPL-2.0 is a file-level copyleft:
shipping the unmodified library inside a bundle is allowed, with a notice and
a pointer to its source (`THIRD_PARTY_NOTICES.md`). The bundle is 584 988
bytes, of which the package's own code is a small part; rebuilding it from a
clean `npm ci` gave the identical file (same SHA-256).

### D-055 — The package drives `VideoEncoder` itself

**Decision.** Decoding goes through mediabunny's `VideoSampleSink`; encoding
uses a `VideoEncoder` that the worker creates and configures, whose chunks
are handed to mediabunny's `EncodedVideoPacketSource`. Audio encoding uses
mediabunny's `AudioSampleSource`.

**Rejected.** mediabunny's `Conversion` and its `VideoSampleSource`.

**Why.** The brief fixes the encoder configuration, including an explicit
`framerate`. `VideoSampleSource` takes the frame rate only from the output
track's `frameRate` metadata, and that field also snaps every timestamp to a
grid, which would change the timing of variable-frame-rate sources. Owning
the encoder gives the exact configuration (it is reported back and asserted
in the Chrome tests), the same object for `isConfigSupported()` and
`configure()`, and exact counts of frames created and closed. Exact
timestamps survive the encoder's microsecond rounding through a table keyed
by the rounded value.

### D-056 — One worker per request, terminated afterwards

**Decision.** `inspect()` and every job start their own worker and terminate
it when the answer has arrived, on failure, and on cancellation. Cancelling
first asks the worker to stop (at most two seconds) and then terminates it.

**Rejected.** One long-lived worker for all requests.

**Why.** Termination is the one operation that is certain to release every
decoder, encoder, frame and buffer, whatever state the job was in. It makes
"no leak across jobs" true by construction, and a second concurrent job needs
no shared state. The cost is loading the script again, which the browser
serves from its cache. The output is a `Blob`; it lives in the browser's blob
storage and stays valid after its worker is gone.

### D-057 — The output is assembled as a Blob; the index is moved by recomposition

**Decision.** The muxer writes with `fastStart: false` (media first, index
last) into a stream target in chunks of 4 MiB. Each chunk becomes a `Blob`
at once. When the muxer has finished, the index is read, its chunk offsets
are shifted, and the output is composed as `[ftyp][moov][mdat]` from slices.

**Rejected.** mediabunny's `fastStart: 'in-memory'`, which keeps all encoded
media in the worker's heap until the end; `'reserve'`, which needs the packet
counts in advance and leaves padding; a fragmented MP4, which older players
handle less well.

**Why.** Slicing and concatenating Blobs copies nothing, so moving the index
costs only the index. The media never sits in the JavaScript heap as a whole.
The layout is the one Android produces. Limit: chunk offsets stay 32-bit, so
an output above 4 GiB fails with `muxing_failed` rather than being written
wrongly.

### D-058 — A level the encoder over-declares is corrected after verification

**Finding.** On this machine Chrome 158's hardware H.264 encoder declares
Level 4.1 in the SPS whatever was requested (asked for `avc1.4D001F`, also at
426x240), while `decoderConfig.codec` repeats the requested string. Chrome's
software encoder declares the requested level.

**Decision.** The worker parses the SPS of the first encoded chunk. When the
declared level is higher than the requested one, it checks the stream against
the requested level's limits from Table A-1: frame size, macroblocks per
second at the configured frame rate, bitrate, and the decoded picture buffer
(`max_num_ref_frames`, and `max_dec_frame_buffering` when the VUI has it).
If all hold, `level_idc` is set to the requested level in the `avcC` record
and in any in-band SPS, and the result carries the warning
`h264_level_declaration_corrected`. If one does not hold, the job fails with
`encoder_configuration_unsupported`.

**Rejected.** Failing validation on such machines, which would make the web
implementation unusable on common hardware. Forcing the software encoder,
which contradicts the configuration the brief fixes and is slower. Leaving
4.1 in the stream, which breaks the output specification and makes decoders
that trust the declaration refuse a stream they could play.

**Why.** `level_idc` is a statement about limits, one byte at a fixed
position, not part of the coded pictures. Correcting it to a level whose
limits the stream demonstrably meets makes the statement true. Nothing is
substituted silently: the check is explicit and the result says so.

### D-059 — Colour on the web

**Findings.** The H.264 streams Chrome's encoders produce carry no colour
description in the SPS; players read the MP4 `colr` box, which the muxer
writes from the encoder's metadata. A frame made from a canvas is tagged
sRGB there (`iec61966-2-1`). Measured against the source with ffmpeg, the
encoder converts RGB to Y'CbCr with the BT.709 matrix in limited range
(RGB PSNR 30.1 dB assuming BT.709, 22.5 dB assuming BT.601, for a 2.5 Mbit/s
encode of a test pattern).

**Decision.** A decoded frame goes to the encoder untouched only when it is
upright, of the output size, and tagged BT.709 limited range. Every other
frame is drawn to an `OffscreenCanvas`, where the browser converts it to
sRGB. The output's colour description is always written as BT.709 primaries,
transfer and matrix, limited range.

**Why.** Both paths deliver BT.709 pixels, so one description is true for
both. sRGB and BT.709 share primaries; their transfer curves differ slightly,
and tagging canvas output as BT.709 is the common practice (it is what
players assume for untagged HD video). Sending SD BT.601 or full-range
sources through the canvas costs speed and keeps the colours right.

### D-060 — HDR on the web goes through the canvas

**Decision.** HDR sources are always drawn to the sRGB canvas, and
`supportsHdrToSdrToneMapping` is true wherever `OffscreenCanvas` exists.

**Why.** Chrome converts HDR video frames when it draws them to an SDR
canvas. This is the only conversion a browser offers without a hand-written
shader. Verified here: the outputs of an HEVC Main10 HLG and a VP9 Profile 2
HLG source are 8-bit, tagged BT.709, and validate. Not verified: how the
picture looks. The conversion cannot be tuned, and a browser may clip rather
than tone-map highlights.

### D-061 — Capabilities are detected by feature; nothing above 1080p is probed

**Decision.** A browser is refused for what it lacks, never for its name.
`isChromium` is reported for information. Encoder limits are probed at
1920x1080 (Level 4) and 1280x720 (Level 3.1) per profile.

**Finding.** Asking Chrome 158 on Windows `VideoEncoder.isConfigSupported()`
for 3840x2160 from inside a Flutter page froze the page for minutes
(chromedriver: "Timed out receiving message from renderer"); the same query
from a plain page answers in 0.2 s.

**Why.** User-agent sniffing breaks with every browser release, and the
brief's own list of requirements is a list of features. A browser that has
all of them but was never tested still has its output validated before it is
returned. The 4K query is not needed by any preset, so it is not made; the
reported maximum of the web implementation is therefore 1920x1080.

### D-062 — Metadata on the web

**Decision.** The web implementation writes no descriptive metadata at all,
for transcodes and remuxes alike, whatever the `MetadataPolicy`.

**Why.** The muxer starts from an empty file; nothing is carried over unless
it is copied on purpose. Location and device entries are therefore absent by
construction, and validation still checks. With `MetadataPolicy.preserve`
"whatever the engine carries over" is nothing on this platform, which is
documented.

### D-063 — What the web implementation does about audio

**Findings.** Chrome 158 on Windows encodes AAC-LC at 44.1 and 48 kHz only,
with 1, 2 or 6 channels, at 96, 128, 160 or 192 kbit/s. It decodes AAC (LC,
HE, HE v2), Opus, Vorbis, MP3, FLAC and PCM, and not AC-3, E-AC-3, AMR or
ALAC.

**Decision.** The audio plan of the shared resolver (44.1 or 48 kHz, mono at
96 kbit/s or stereo at 128 or 160) is used unchanged; all its combinations
are among those the encoder accepts. The worker confirms the exact
configuration with `AudioEncoder.isConfigSupported()` before decoding; a
custom configuration outside the encoder's set fails with
`encoder_configuration_unsupported`. A source whose audio the browser cannot
decode fails with `unsupported_audio_codec`. A browser without an AAC encoder
is refused up front with `browser_capability_missing`.

**Rejected.** mediabunny's optional AAC encoder package: it is FFmpeg's
encoder compiled to WebAssembly, which the brief excludes.

### D-064 — Time on the web

**Decision.** The output starts at the earliest presented sample of the
tracks that are used; samples with negative timestamps are not presented and
are left out. The reported duration is the end of the last sample minus that
start. Kept frames keep their exact timestamps. A frame kept by decimation
gets the duration of the frames it stands for. Capping admits frames on a
grid of 1/cap with two milliseconds of slack for rounded container
timestamps, so the long-run rate never exceeds the cap.

### D-065 — How the web implementation is tested

**Decision.** Three layers. The worker's pure modules: `node --test`
(TypeScript, no browser). The Dart package: `flutter test` on the VM for the
pure parts and `flutter test --platform chrome` for the parts that need a
browser. End to end: the example app's integration suite under
`flutter drive -d chrome --headless` with chromedriver, the same fixture
server and the same ffprobe validation on the host as for Android.

**Why headless.** It is `flutter drive`'s default for browsers, needs no
desktop session, and headless Chrome 158 uses the same GPU process: the
hardware encoder and the hardware HEVC decoder were both available in it. A
visible window was not tested.

## Extensions (M4)

### D-066 — A batch is strictly sequential

**Decision.** `VideoNormalizer.normalizeAll(requests)` processes one request
at a time, in the order given, and starts analyzing the next source only when
the previous request has finished, whatever `setMaxConcurrentJobs` says. It
returns a `VideoNormalizationBatch` whose `done` future never fails: every
request ends as an item with a result or an error. A failing request does not
stop the batch unless `stopOnError` is set. `cancel()` stops the running
request and ends the others with `NormalizationCancelled`.

**Rejected.** Submitting all requests to the engine's queue at once, which
`normalize()` already allows: every source is then analyzed up front (on the
web each analysis is a worker), and one bad file needs handling in the
caller's own loop. A concurrency parameter for batches: two encoders at once
are already available through `normalize()` for those who measured that
their devices can take it.

**Why.** The brief's use case is a teacher picking several recordings on a
phone. Sequential work keeps memory, storage and heat at the level of a
single job, and the order of the results is the order of the list.

### D-067 — The progress of a batch never goes backwards

**Finding.** The first emulator run of the batch test failed: when a request
left the transcoding stage for one that reports no fraction, the batch's
fraction fell from 0.215 to 0.

**Decision.** `VideoBatchProgress.currentFraction` is the highest fraction
the running request has reported; `fraction` is built from it. The request's
own stream is unchanged and still restarts per stage.

### D-068 — What `MetadataPolicy.preserve` promises

**Finding.** With `preserve` and a forced transcode, neither Media3 nor the
web muxer carried the fixture's device and location keys into the output.

**Decision.** `preserve` is documented as what it reliably is: metadata is
no reason to process a file. A compliant source is skipped and stays
untouched. Nothing is promised about metadata when a file is processed for
other reasons; no code was added to copy metadata across.

**Why.** Copying metadata would mean a third behaviour per platform to
implement and verify, for a case the brief does not ask for. The privacy
default is the one that matters, and it is verified.

### D-069 — A non-MP4 container is transcoded, not remuxed

**Decision.** Unchanged from the brief's precedence (compliant and nothing
to strip: skip; compliant and metadata to strip: remux; otherwise:
transcode), and recorded here because a test of mine assumed otherwise: a
MOV file with compliant streams is transcoded. The metadata fixture was
therefore rebuilt as an MP4, so that the remux path is the one under test.

### D-070 — An I/O failure while the index is moved is `muxing_failed`

**Decision.** On Android an `IOException` from `FastStartRelocator` is
reported as `muxing_failed` (the container could not be completed), or as
`insufficient_storage` when the cause is a full disk. Before, it was
`internal`.

### D-071 — The 480p tier is 852x480 for 16:9 sources

**Decision.** Unchanged behaviour, recorded because it surprised a test: the
tier below 720p is "at most 854x480"; aspect ratio is preserved and
dimensions are rounded down to even numbers, so a 16:9 picture becomes
852x480, not 854x480.

## After the first release

### D-072 — Minimum SDK lowered to Flutter 3.47.6 / Dart 3.13 (0.1.1)

**Decision.** At the owner's request the five packages declare
`sdk: ^3.13.0` and `flutter: ">=3.47.6"` from version 0.1.1 on. No code
changed. Supersedes D-004.

**How it was decided.** D-004 refused a lower floor because no older SDK had
been run. So Flutter 3.47.6 (which ships Dart 3.13.5) was fetched next to the
installed 3.50.1, and the packages were analyzed, unit-tested and
smoke-tested with it on the web and on Android before anything was
published (`COMPATIBILITY.md`, section 2.3). The floor is the version that
was run, not a rounder number below it.

**What the floor does not promise.** The full suites were run with Flutter
3.50.1 only. Flutter versions between 3.47.6 and 3.50.1 were not run at all;
they are admitted by the constraint on the strength of both ends working.

**Finding.** The repository's example app cannot be built for Android with
Flutter 3.47.6, because its Gradle project was created by Flutter 3.50.1
(AGP 9.5.3, new DSL). The plugin was therefore tested from an app created by
Flutter 3.47.6 itself, which is also what a user of that Flutter has.

### D-073 — The plugin configures the H.264 encoder itself (0.1.2)

**Finding.** On a phone with a MediaTek chipset, every transcode failed with
`output_validation_failed: videoProfile expected main, was high`. The cause
is in Media3 1.11.1, not in the phone: `DefaultEncoderFactory` writes the
requested profile and level into the encoder's format and then calls
`adjustMediaFormatForH264EncoderSettings`, which replaces the profile with
High whenever the encoder offers High (API 26 and up). The requested level
survives; the profile does not. It was read from the library's bytecode.

The emulator never showed it, because its software encoder has no High
profile and the replacement is skipped there. Every phone with a hardware
encoder is affected.

**Decision.** `VerifiedVideoEncoderFactory` builds the encoder's
`MediaFormat` and creates Media3's `DefaultCodec` with it directly. Profile
and level are the verified ones. Everything else is set as Media3 sets it
(VBR, surface input, key frame interval, best-effort priority, operating
rate with Media3's chipset exceptions, `max-bframes`), so speed and rate
control are unchanged. Media3's factory still encodes the audio.

**Rejected.** Accepting High when Main was asked for. Output validation did
what it is for: Main is asked for because of what the file must play on.

**Not carried over.** On API 26 to 28 Media3 also set `latency = 1` together
with the High profile; it belonged to that replacement and is gone with it.

**Status.** The format is unit tested and the factory integration tested on
the emulator, where the result is the same as before. That a hardware
encoder now writes Main was **not tested**: no phone was attached.
`handoff/ANDROID_DEVICES.md`, T1, is the check.

### D-074 — A Dolby Vision stream goes to a base-layer decoder as its base layer (0.1.2)

**Finding.** A 720x1280 Dolby Vision recording (`dvhe.08.02`, HLG) failed on
the same phone with `ERROR_CODE_DECODING_FAILED` from `c2.mtk.hevc.decoder`.
The phone has no Dolby Vision decoder, so Media3 falls back to the HEVC
decoder, which is correct for profile 8. But it describes the stream to that
decoder with the Dolby Vision numbers: `profile=256, level=2` under
`mime=video/hevc`, as the error's format dump shows. For HEVC, 256 is not a
profile at all.

**Decision.** `SourceDecoderFactory` wraps Media3's decoder factory. When
the decoder Media3 would choose for a Dolby Vision stream is not a Dolby
Vision decoder, the format is rewritten to the base layer's MIME type with
no codec string, so no profile or level key is sent and the decoder reads
them from the stream, as for any HEVC file. With a Dolby Vision decoder
present, nothing changes.

**Status: the cause is not confirmed.** The wrong numbers are a fact; that
they are why this decoder failed is an inference. The other possibility is
that the phone's HEVC decoder cannot decode 10-bit video at all, in which
case no software fix exists (Android's software HEVC decoder is 8-bit) and
D-075 applies. The new path is integration tested on the emulator with an
8-bit stream tagged as Dolby Vision; the recording that failed was not
available.

### D-075 — A decoder that fails on a source it never declared is `unsupported_video_codec` (0.1.2)

**Decision.** When a video decoder fails part-way
(`ERROR_CODE_DECODING_FAILED`), its declared capabilities are compared with
the source: 10-bit HEVC, the frame size, the size at the source's frame
rate. If the source is outside them, the error is `unsupported_video_codec`
with `details['reason']` naming what is missing, instead of
`transcoding_failed`.

**Why.** `transcoding_failed` is marked recoverable; an app would offer to
try again, and it would fail again. Decoders are still tried on sources they
do not declare, because many decode more than they declare; only the
classification of a failure changes.
