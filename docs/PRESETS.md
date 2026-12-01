# Presets and the output specification

Every output is an MP4 with one H.264 video track and at most one AAC-LC audio
track, in 8-bit SDR, with the index (`moov`) ahead of the media data so that
playback can start before the download finishes.

The rules below are implemented once, in Dart, by `EncoderSettingsResolver`,
`DecisionEngine` and `TargetSizePlanner`
(`packages/video_normalizer_platform_interface/lib/src/engine/`). They are
covered by unit tests, and every number in this document is asserted there.

## The presets

| Property | `compatibility` (default) | `balanced` | `highQuality` |
|---|---|---|---|
| Container | MP4, fast-start | same | same |
| Video codec | H.264 / AVC | same | same |
| Profile and level | Main, Level 3.1 | Main, Level 3.1 | High, Level 4.0 |
| Max resolution (long × short edge) | 1280 × 720 | 1280 × 720 | 1920 × 1080 |
| Max frame rate | 30 fps | 30 fps | 30 fps |
| Colour | SDR, BT.709, 8-bit 4:2:0 | same | same |
| Keyframe interval | 2 s | 2 s | 2 s |
| B-frames | 0 | 0 | encoder default |
| Bits per pixel per frame | 0.08 | 0.10 | 0.14 |
| Video bitrate floor | 300 kbps | 300 kbps | 300 kbps |
| Audio | AAC-LC, mono or stereo as the source | same | same |
| Audio bitrate (when re-encoded) | 96 kbps mono, 128 kbps stereo | same | 96 kbps mono, 160 kbps stereo |
| Upscaling | never | never | never |

`compatibility` is the reference: it targets Android 8+ phones with 2 GB of RAM
and no hardware HEVC decoder, iOS 15+, and Chromium's `<video>` element.

```dart
// A preset as it is:
VideoNormalizationRequest(input: input, preset: VideoPreset.balanced);

// A preset with changes:
VideoNormalizationRequest(
  input: input,
  preset: VideoPreset.custom,
  configuration: VideoNormalizationConfiguration.balanced.copyWith(maxFrameRate: 25),
);
```

A `VideoNormalizationConfiguration` validates itself. The constructor and
`copyWith` throw an `ArgumentError` naming every problem, for example when the
H.264 level cannot carry the configured picture ("Level 3.1 cannot carry
1920×1080 at 30 fps"). At run time the resolved settings are checked against
the device's encoders before processing starts; what does not fit raises
`encoder_configuration_unsupported`.

## Resolution

The picture is scaled so that its long edge and its short edge both fit the
preset's limits, whichever binds first. The aspect ratio is preserved, both
dimensions are rounded **down** to even numbers, and nothing is ever scaled up.
Rotation metadata is applied first, so the rule works on the upright picture.

| Source (upright) | `compatibility` output | Binding edge |
|---|---|---|
| 3840 × 2160 | 1280 × 720 | both |
| 1920 × 1080 | 1280 × 720 | both |
| 1080 × 1920 (portrait) | 720 × 1280 | both |
| 1440 × 1080 (4:3) | 960 × 720 | short |
| 2560 × 1080 (21:9) | 1280 × 540 | long |
| 1000 × 1000 | 720 × 720 | short |
| 1280 × 720, 854 × 480, 640 × 480 | unchanged | none |
| 853 × 481 | 852 × 480 | none (even rounding only) |

The output is upright with rotation 0: pixels are rotated, not flagged. If an
encoder rejects the portrait size but accepts the swapped one, the video is
encoded in landscape with rotation metadata and the result carries the warning
`rotation_metadata_used`; it still plays upright.

## Frame rate

| Source | Output | How |
|---|---|---|
| ≤ 30 fps (30, 29.97, 25, 24, …) | unchanged | every frame is kept |
| 60 | 30 | every 2nd frame |
| 59.94 | 29.97 | every 2nd frame |
| 50 | 25 | every 2nd frame |
| 48 | 24 | every 2nd frame |
| 90 | 30 | every 3rd frame |
| 120 | 30 | every 4th frame |
| 40 | ≤ 30 | frames dropped by timestamp |
| variable frame rate above 30 | ≤ 30 | frames dropped by timestamp |
| variable frame rate at or below 30 | unchanged | every frame is kept |

Above the maximum, a constant-rate source is decimated by the smallest integer
factor that brings it to the maximum or below, as long as the result is at
least 80 % of the maximum (24 fps for a 30 fps limit). That keeps motion even.
When no such factor exists, frames are dropped by timestamp instead.

Presentation timestamps of the frames that are kept are never changed, so the
duration of the output matches the source within one frame. A 0.5 % tolerance
is applied when comparing with the maximum, so that 30000/1001 and container
rounding such as 30.01 are not treated as "above 30".

## Video bitrate

```
bitrate = bitsPerPixel × width × height × frameRate      (of the output)
bitrate = max(bitrate, 300 kbps)                          floor
bitrate = min(bitrate, level limit)                       14 Mbps for Main 3.1, 25 Mbps for High 4.0
bitrate = min(bitrate, source video bitrate)              when the platform can read it
bitrate = min(bitrate, source overall − output audio)     when size and duration are known
```

The last two lines always win: the output never spends more bits than the
source, neither on the video alone nor on the file as a whole. The overall
bitrate is the file size divided by the duration. It is the only bound for
containers without per-track bitrates (WebM, for one), and it is the tighter
one when audio has to be re-encoded at a higher rate than the source's.

| Output | `compatibility` | `balanced` | `highQuality` |
|---|---|---|---|
| 1280 × 720 @ 30 | 2 211 840 bps (≈ 2.2 Mbps) | 2 764 800 (≈ 2.8) | 3 870 720 (≈ 3.9) |
| 854 × 480 @ 30 | 983 808 (≈ 1.0) | 1 229 760 (≈ 1.2) | 1 721 664 (≈ 1.7) |
| 640 × 360 @ 30 | 552 960 (≈ 0.55) | 691 200 (≈ 0.7) | 967 680 (≈ 1.0) |
| 1920 × 1080 @ 30 | n/a (capped at 720p) | n/a | 8 709 120 (≈ 8.7) |

The frame rate in the formula is the output's, so a 50 fps source that becomes
25 fps gets 25/30 of the 30 fps bitrate.

## Audio

| Source audio | Output |
|---|---|
| none | none |
| AAC-LC, mono or stereo, up to 48 kHz | copied unchanged (pass-through) |
| anything else (PCM, MP3, Opus, Vorbis, HE-AAC, AC-3, more than two channels, above 48 kHz) | re-encoded to AAC-LC |

When audio is re-encoded: 48 kHz, or 44.1 kHz if the source is 44.1 kHz; mono
for a mono source, stereo otherwise (5.1 and other layouts are mixed down, the
centre and surround channels 3 dB lower, the LFE channel left out).

## Smart Skip: skip, remux or transcode

Analysis compares the source with the configuration, and every difference is
recorded as a `NormalizationReason`:

| Finding | Action |
|---|---|
| a stream-level reason (container is not MP4, codec is not H.264, profile or level too high, picture too large, frame rate too high, not 8-bit SDR, audio not AAC-LC stereo/mono at ≤ 48 kHz, extra tracks), or `SkipPolicy.alwaysTranscode` | **transcode** |
| only container-level reasons: location or device metadata to strip, or `moov` after the media data | **remux** (lossless, fast) |
| nothing | **skip** — the source is returned as the output, untouched |

A source is skipped only when every criterion was positively confirmed. A
property the platform could not read counts against skipping
(`videoLevelUnknown`, `audioPropertiesUnknown`, …).

`SkipPolicy.analyzeOnly` returns the decision, the reasons and the resolved
settings without producing anything.

Two defaults matter here:

* `MetadataPolicy.stripLocation` is the default, so a compliant recording that
  carries GPS coordinates is remuxed, not skipped. Use
  `MetadataPolicy.preserve` to keep metadata and skip such files.
* `ensureFastStart` is on, so a compliant file whose index is at the end is
  remuxed, not skipped. Set it to `false` to skip such files.

## HDR

HDR input (HLG, HDR10/PQ, Dolby Vision) is tone-mapped to SDR BT.709. If the
device cannot tone-map the input, the request fails with
`hdr_conversion_unsupported`. `HdrFallback.passThrough` is an explicit opt-in
to continue without tone mapping; colours then look washed out and the result
carries the warning `hdr_not_tone_mapped`. It is never the default.

## Target file size

```dart
VideoNormalizationRequest(input: input, targetSizeBytes: 12 * 1000 * 1000);
```

```
videoBitrate = (targetBytes × 8 − audioBitrate × duration − containerOverhead) / duration × 0.96
```

The 4 % margin absorbs typical encoder overshoot. The bitrate is only ever
lowered: a generous target does not raise it above the preset's value.

Each resolution has a quality floor: half of the bitrate the preset would
normally use there, and never less than the 300 kbps minimum. If the target
needs less than the floor:

1. the resolution is lowered by exactly one tier
   (1080p → 720p → 480p → 360p → 240p) and the result carries
   `downscaled_for_target_size`;
2. if that is still not enough, the request fails with
   `target_size_unreachable`, and `smallestAchievableBytes` says what would
   have worked.

An unusable video is never produced to hit a number. A source that is already
at or below the target and otherwise compliant is still skipped.

A target is a request to the encoder's rate control, not a guarantee. When
the output is larger than the target, the result says so with the warning
`target_size_exceeded`; it is still a valid, validated video. What was
measured with a 10-second 1080p source (M4):

| Target | Resolution, bitrate asked | Chrome 158, hardware encoder | Android emulator, software encoder |
|---|---|---|---|
| 2 000 000 bytes | 1280x720, 1.5 Mbit/s | 1 901 479 bytes, 95 % of the target | 2 632 796 bytes, 132 %, `target_size_exceeded` |
| 1 200 000 bytes | 852x480 (one tier down), 0.89 Mbit/s | 1 134 523 bytes, 95 % | 1 575 352 bytes, 131 %, `target_size_exceeded` |
| 300 000 bytes | – | `target_size_unreachable`, smallest achievable 676 153 bytes | the same error, 677 587 bytes |

The emulator's software encoder does not go below roughly 2 Mbit/s for this
picture whatever it is asked, which is why it misses both targets. A phone's
hardware encoder is expected to behave like the browser's, but that is **Not
tested**.

## Metadata privacy

`MetadataPolicy.stripLocation` is the default. It removes what says where a
recording was made and on which device, and keeps what a player needs.

| | Removed | Kept |
|---|---|---|
| Location | `©xyz` and `loci` in `udta`; `com.apple.quicktime.location.*` keys | |
| Device | `©mak`, `©mod`, `©swr`; the keys `com.apple.quicktime.make`, `.model`, `.software`, `com.android.manufacturer`, `.model`, `.version`; XMP packets (they routinely hold both kinds) | |
| Needed for playback | | rotation, colour description, timing, track structure |

A source that carries any of the removed entries is never skipped: it is
remuxed when its streams are compliant (lossless, under a second), and
transcoded otherwise. After every job the output is scanned again; an entry
that survived fails the job with `output_validation_failed`.

How each platform does it:

| Platform | Mechanism | Status |
|---|---|---|
| Android | Media3 hands the plugin the complete set of metadata entries just before the file is written (`MetadataFilter`); identifying entries are dropped there. Nothing is scrubbed from a finished file | **Integration tested**: a location box (`©xyz`) is gone after a remux; `com.android.*` and `com.apple.quicktime.location.ISO6709` keys are gone after a remux and after a transcode; ffprobe and a box scan on the host agree |
| iOS | Transcode: `AVAssetWriter.metadata` is left empty. Remux: `AVMetadataItemFilter.forSharing()` | **Implemented**, **Not tested** (D-052) |
| Web | The muxer writes only what it is given, and it is given no descriptive metadata at all | **Verified on device/browser** (Chrome 158), same fixtures and checks as Android |

What is not removable, on any platform: nothing that was found. What is not
looked for: identifying information inside the pictures or the sound, and
proprietary boxes this package does not know. The creation time in the MP4
header is written by the muxers and is the time of processing, not of
recording.

`MetadataPolicy.preserve` means "do not process a file just because of its
metadata": a compliant source with GPS coordinates is then skipped and stays
byte for byte what it was (**Integration tested**, Android and Chrome). It
does not promise that metadata survives processing. In the one case measured,
a transcode with `preserve` of a source with the keys above, neither Android
nor the web carried the location or the device keys into the output. Treat
metadata as lost whenever a file is remuxed or transcoded.

## What the presets were run with

| Preset | Chrome 158 (hardware encoder) | Android emulator (software encoders) |
|---|---|---|
| Compatibility | every fixture (M3) | every fixture (M1) |
| Balanced, 1080p source | 1280x720 Main, 2 764 800 bit/s asked, 2 691 476 measured | 1280x720 Main, 2 764 800 asked, 2 783 286 measured |
| High Quality, 1080p High source | skipped: already compliant | skipped |
| High Quality, 4K60 HEVC source | 1920x1080 High Level 4.0 at 30 fps, 8 708 946 bit/s asked, 8 308 692 measured | `encoder_configuration_unsupported`: the emulator has no High profile encoder. **Not tested** |
| High Quality limits with the Main profile (custom) | 1920x1080 Main Level 4.0, 8 310 672 bit/s measured | 1920x1080 Main Level 4.0, 8 792 660 bit/s measured |

All of these outputs passed the ffprobe checks on the host.
