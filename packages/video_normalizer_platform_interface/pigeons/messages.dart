// The single source of truth for the Dart <-> native contract.
//
// Android (Kotlin) and iOS (Swift) are both generated from this file, so the
// two platforms share one contract by construction. Regenerate with
//
//   dart run pigeon --input pigeons/messages.dart
//
// from packages/video_normalizer_platform_interface.
//
// Conventions used by every message:
//  * A field the platform cannot determine is null. Nothing is defaulted.
//  * Enumerated vocabularies cross the channel as lower-case string tokens
//    (listed next to each field) and are parsed in one place on the Dart side,
//    so an unknown token degrades to "other" instead of breaking decoding.
//  * Durations are microseconds, sizes are bytes, bitrates are bits/second.

import 'package:pigeon/pigeon.dart';

/// How [PlatformInput.value] must be interpreted.
@ConfigurePigeon(
  PigeonOptions(
    dartPackageName: 'video_normalizer_platform_interface',
    dartOut: 'lib/src/pigeon/messages.g.dart',
    kotlinOut: '../video_normalizer_android/android/src/main/kotlin/com/kidgenix/video_normalizer/Messages.g.kt',
    kotlinOptions: KotlinOptions(
      package: 'com.kidgenix.video_normalizer',
      errorClassName: 'VideoNormalizerFlutterError',
    ),
    swiftOut: '../video_normalizer_ios/ios/video_normalizer_ios/Sources/video_normalizer_ios/Messages.g.swift',
    swiftOptions: SwiftOptions(errorClassName: 'VideoNormalizerPigeonError'),
  ),
)
enum PlatformInputKind {
  /// An absolute file system path.
  filePath,

  /// An Android `content://` URI.
  contentUri,

  /// A `file://` URL (iOS), possibly security-scoped.
  fileUrl,
}

/// What a job does with the source.
enum PlatformJobAction {
  /// Copy the compressed samples into a new MP4 container.
  remux,

  /// Decode and re-encode.
  transcode,
}

/// What a job does with the source audio.
enum PlatformAudioMode {
  /// The output has no audio track (the source has none).
  none,

  /// Copy the compressed audio samples unchanged.
  passthrough,

  /// Decode and re-encode to AAC-LC.
  encode,
}

/// A video source on the native side.
class PlatformInput {
  PlatformInput({required this.kind, required this.value});

  PlatformInputKind kind;
  String value;
}

/// Everything the platform could read from the streams of a video.
class PlatformVideoInfo {
  PlatformVideoInfo();

  /// `mp4`, `mov`, `webm`, `matroska`, `3gp`, or another lower-case token.
  String? container;

  /// The `ftyp` major brand, for example `isom` or `qt  `.
  String? majorBrand;

  /// Whether `moov` precedes `mdat`. Null for non-ISO-BMFF containers.
  bool? isFastStart;

  int? durationUs;
  int? fileSizeBytes;
  int? videoTrackCount;
  int? audioTrackCount;

  /// Tracks that are neither video nor audio (subtitles, timed metadata, ...).
  int? otherTrackCount;

  /// `h264`, `hevc`, `vp8`, `vp9`, `av1`, `mpeg4`, `h263`, `dolby_vision`, or
  /// another lower-case token.
  String? videoCodec;

  /// The platform's own identifier, for example `video/avc` or `avc1`.
  String? videoCodecRaw;

  /// H.264: `baseline`, `constrained_baseline`, `main`, `extended`, `high`,
  /// `high10`, `high422`, `high444`. HEVC: `main`, `main10`. Otherwise a
  /// platform-specific lower-case token.
  String? videoProfile;

  /// Level times ten: 31 for H.264 Level 3.1, 51 for HEVC Level 5.1.
  int? videoLevel;

  /// Coded width and height, before [rotationDegrees] is applied.
  int? width;
  int? height;

  /// Clockwise rotation needed for upright display: 0, 90, 180 or 270.
  int? rotationDegrees;

  /// Nominal frame rate declared by the container or the stream.
  double? frameRate;

  /// Frame count divided by duration.
  double? averageFrameRate;

  int? videoBitrate;
  int? bitDepth;

  /// `bt709`, `bt601_625`, `bt601_525`, `bt2020`, `p3`, or another token.
  String? colorPrimaries;

  /// `bt709`, `srgb`, `bt601`, `pq`, `hlg`, `linear`, or another token.
  String? colorTransfer;

  /// `limited` or `full`.
  String? colorRange;

  /// `sdr`, `hlg`, `hdr10`, `hdr10_plus`, or `dolby_vision`.
  String? hdrFormat;

  bool? hasAudio;

  /// `aac`, `mp3`, `opus`, `vorbis`, `pcm`, `amr_nb`, `amr_wb`, `ac3`, `eac3`,
  /// `flac`, `alac`, or another lower-case token.
  String? audioCodec;

  String? audioCodecRaw;

  /// AAC: `lc`, `he`, `he_v2`, `ld`, `eld`, `xhe`, `main`.
  String? audioProfile;

  int? audioSampleRate;
  int? audioChannels;
  int? audioBitrate;

  /// Whether GPS or other location metadata is present.
  bool? hasLocationMetadata;

  /// Whether recording-device identifiers (make, model, software) are present.
  bool? hasDeviceMetadata;
}

/// One encoder the platform offers for H.264 or AAC.
class PlatformEncoderInfo {
  PlatformEncoderInfo({
    required this.name,
    required this.codec,
    required this.isHardwareAccelerated,
  });

  String name;

  /// `h264` or `aac`.
  String codec;

  bool? isHardwareAccelerated;
  int? maxWidth;
  int? maxHeight;
  int? maxBitrate;

  /// Supported H.264 profiles: `baseline`, `main`, `high`.
  List<String>? profiles;

  /// Highest supported level, times ten, for each entry of [profiles].
  List<int>? maxLevels;

  int? maxInstances;
}

/// What the platform can do, independent of any particular input.
class PlatformCapabilities {
  PlatformCapabilities({required this.platform, required this.encoders});

  /// `android` or `ios`.
  String platform;

  /// The OS version: API level on Android, `major.minor` on iOS.
  String? osVersion;

  List<PlatformEncoderInfo> encoders;
  bool? canEncodeH264;
  bool? canEncodeAac;
  int? maxEncodeWidth;
  int? maxEncodeHeight;
  bool? hasHardwareH264Encoder;

  /// Whether HDR input can be tone-mapped to SDR on this device.
  bool? supportsHdrToSdrToneMapping;

  /// Free-form explanation when [supportsHdrToSdrToneMapping] is false.
  String? hdrToneMappingDetail;

  /// The engine in use, for example `media3-transformer 1.11.1`.
  String? backend;
}

/// A fully resolved job. The native side executes it and decides nothing.
class PlatformJobSpec {
  PlatformJobSpec({
    required this.requestId,
    required this.input,
    required this.action,
    required this.stripLocationMetadata,
    required this.audioMode,
    required this.sourceIsHdr,
    required this.allowHdrPassThrough,
  });

  String requestId;
  PlatformInput input;
  PlatformJobAction action;

  /// Absolute destination path, or null for the managed temp directory.
  String? destinationPath;

  bool stripLocationMetadata;

  // ---- video; null when [action] is remux ----

  /// Upright output dimensions.
  int? width;
  int? height;

  int? videoBitrate;

  /// `baseline`, `main` or `high`.
  String? h264Profile;

  /// Level times ten.
  int? h264Level;

  double? keyframeIntervalSeconds;

  /// Null leaves the number of B-frames to the encoder.
  int? maxBFrames;

  /// Keep every n-th frame when greater than one.
  int? frameDecimationFactor;

  /// Drop frames by timestamp so the output does not exceed this rate.
  double? frameRateCap;

  /// Nominal source frame rate, when known.
  double? sourceFrameRate;

  /// The frame rate the output is expected to have; used by validation.
  double? expectedFrameRate;

  bool sourceIsHdr;

  /// Whether to continue without tone mapping when it is unavailable.
  bool allowHdrPassThrough;

  // ---- audio ----

  PlatformAudioMode audioMode;
  int? audioSampleRate;
  int? audioChannels;
  int? audioBitrate;

  // ---- expectations and pre-checks ----

  int? sourceDurationUs;

  /// Used for the free-space pre-check.
  int? estimatedOutputBytes;
}

/// A non-fatal remark about how a job was executed.
class PlatformWarning {
  PlatformWarning({required this.code, required this.message});

  String code;
  String message;
}

/// The outcome of a successful job.
class PlatformJobResult {
  PlatformJobResult({
    required this.outputPath,
    required this.outputSizeBytes,
    required this.outputInfo,
    required this.warnings,
    required this.processingTimeMs,
  });

  String outputPath;
  int outputSizeBytes;
  PlatformVideoInfo outputInfo;
  List<PlatformWarning> warnings;
  int processingTimeMs;
  String? videoEncoderName;
  String? audioEncoderName;
}

/// A progress update for one request.
class PlatformProgressEvent {
  PlatformProgressEvent({required this.requestId, required this.stage});

  String requestId;

  /// `preparing`, `transcoding`, `remuxing`, `finalizing` or `validating`.
  String stage;

  /// 0.0 to 1.0, or null when the engine cannot report progress.
  double? fraction;
}

/// Calls from Dart into the platform.
///
/// Every failure is reported as a platform error whose code is one of the
/// stable codes documented in docs/ERRORS.md.
@HostApi()
abstract class VideoNormalizerHostApi {
  /// Reads stream-level information without decoding any media.
  @asyncCallback
  PlatformVideoInfo inspect(PlatformInput input);

  @asyncCallback
  PlatformCapabilities getCapabilities();

  /// Queues [spec] and completes when the job has finished: with a result,
  /// or with an error (`cancelled` when it was cancelled).
  @asyncCallback
  PlatformJobResult runJob(PlatformJobSpec spec);

  /// Cancels a queued or running job and completes once it has fully
  /// stopped and its partial output is deleted. Returns false when
  /// [requestId] is unknown or already finished.
  @asyncCallback
  bool cancelJob(String requestId);

  /// Sets how many jobs may run at once (1 or 2).
  void setMaxConcurrentJobs(int maxConcurrentJobs);

  /// Deletes leftovers in the managed temp directory that belong to no
  /// active job. Returns the number of files removed.
  @asyncCallback
  int cleanupTemporaryFiles();

  /// Deletes an output file previously produced by this plugin.
  @asyncCallback
  void releaseOutput(String path);
}

/// Events from the platform to Dart.
@EventChannelApi()
abstract class VideoNormalizerEventApi {
  /// Progress of every job, tagged with its request id.
  PlatformProgressEvent progressEvents();
}
