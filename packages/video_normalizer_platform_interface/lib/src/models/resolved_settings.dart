import 'package:meta/meta.dart';

import 'enums.dart';

/// How the output frame rate is derived from the source.
enum FrameRateMode {
  /// Every source frame is kept.
  keep,

  /// Every n-th frame is kept, which preserves an even cadence
  /// (60 → 30, 59.94 → 29.97, 50 → 25).
  decimate,

  /// Frames are dropped by timestamp so that the output does not exceed the
  /// maximum frame rate. Used when no integer factor gives an acceptable rate
  /// and for variable-frame-rate sources.
  cap,
}

/// The frame-rate part of [ResolvedEncoderSettings].
///
/// Presentation timestamps of the frames that are kept are never changed.
@immutable
class FrameRatePlan {
  /// Creates a frame-rate plan.
  const FrameRatePlan({
    required this.mode,
    required this.sourceFrameRate,
    required this.outputFrameRate,
    this.decimationFactor = 1,
    this.cap,
  });

  /// A plan that keeps every frame of a source at [frameRate].
  const FrameRatePlan.keep(double? frameRate)
    : mode = FrameRateMode.keep,
      sourceFrameRate = frameRate,
      outputFrameRate = frameRate,
      decimationFactor = 1,
      cap = null;

  /// How frames are selected.
  final FrameRateMode mode;

  /// The frame rate of the source, when known.
  final double? sourceFrameRate;

  /// The frame rate the output is expected to have, when it can be predicted.
  final double? outputFrameRate;

  /// For [FrameRateMode.decimate]: one frame in this many is kept.
  final int decimationFactor;

  /// For [FrameRateMode.cap]: the rate the output must not exceed.
  final double? cap;

  @override
  bool operator ==(Object other) =>
      other is FrameRatePlan &&
      other.mode == mode &&
      other.sourceFrameRate == sourceFrameRate &&
      other.outputFrameRate == outputFrameRate &&
      other.decimationFactor == decimationFactor &&
      other.cap == cap;

  @override
  int get hashCode => Object.hash(
    mode,
    sourceFrameRate,
    outputFrameRate,
    decimationFactor,
    cap,
  );

  @override
  String toString() => switch (mode) {
    FrameRateMode.keep =>
      'FrameRatePlan(keep ${outputFrameRate ?? 'unknown'} fps)',
    FrameRateMode.decimate =>
      'FrameRatePlan(1 in $decimationFactor: $sourceFrameRate → $outputFrameRate fps)',
    FrameRateMode.cap => 'FrameRatePlan(cap at $cap fps)',
  };
}

/// What happens to the audio of the source.
enum AudioMode {
  /// The source has no audio; neither has the output.
  none,

  /// The compressed audio is copied unchanged.
  passthrough,

  /// The audio is decoded and re-encoded to AAC-LC.
  encode,
}

/// The audio part of [ResolvedEncoderSettings].
@immutable
class AudioPlan {
  /// Creates an audio plan.
  const AudioPlan({
    required this.mode,
    this.sampleRate,
    this.channels,
    this.bitrate,
  });

  /// A plan for a source without audio.
  const AudioPlan.none()
    : mode = AudioMode.none,
      sampleRate = null,
      channels = null,
      bitrate = null;

  /// What is done with the audio.
  final AudioMode mode;

  /// The output sample rate in Hz. For [AudioMode.passthrough] this is the
  /// source's rate when known.
  final int? sampleRate;

  /// The number of output channels (1 or 2). For [AudioMode.passthrough] this
  /// is the source's channel count when known.
  final int? channels;

  /// The output bitrate in bits per second. For [AudioMode.passthrough] this
  /// is the source's bitrate when known.
  final int? bitrate;

  @override
  bool operator ==(Object other) =>
      other is AudioPlan &&
      other.mode == mode &&
      other.sampleRate == sampleRate &&
      other.channels == channels &&
      other.bitrate == bitrate;

  @override
  int get hashCode => Object.hash(mode, sampleRate, channels, bitrate);

  @override
  String toString() => switch (mode) {
    AudioMode.none => 'AudioPlan(none)',
    AudioMode.passthrough =>
      'AudioPlan(passthrough $sampleRate Hz, $channels ch)',
    AudioMode.encode =>
      'AudioPlan(AAC-LC $sampleRate Hz, $channels ch, $bitrate bps)',
  };
}

/// Everything a platform needs to transcode one source, fully computed.
///
/// Produced by `EncoderSettingsResolver`. The platform confirms it against
/// the live encoder and then executes it; it does not make policy decisions.
@immutable
class ResolvedEncoderSettings {
  /// Creates resolved settings.
  const ResolvedEncoderSettings({
    required this.width,
    required this.height,
    required this.frameRate,
    required this.videoBitrate,
    required this.profile,
    required this.level,
    required this.keyframeIntervalSeconds,
    required this.maxBFrames,
    required this.audio,
    required this.sourceIsHdr,
    required this.hdrFallback,
    this.downscaledForTargetSize = false,
  });

  /// The width of the upright output picture in pixels. Always even.
  final int width;

  /// The height of the upright output picture in pixels. Always even.
  final int height;

  /// How the frame rate is derived.
  final FrameRatePlan frameRate;

  /// The video bitrate in bits per second.
  final int videoBitrate;

  /// The H.264 profile.
  final H264Profile profile;

  /// The H.264 level.
  final H264Level level;

  /// The distance between keyframes in seconds.
  final double keyframeIntervalSeconds;

  /// The number of consecutive B-frames allowed, or null for the encoder's
  /// default.
  final int? maxBFrames;

  /// What is done with the audio.
  final AudioPlan audio;

  /// Whether the source is HDR and must be tone-mapped to SDR.
  final bool sourceIsHdr;

  /// What to do when [sourceIsHdr] and tone mapping is unavailable.
  final HdrFallback hdrFallback;

  /// Whether the resolution was lowered by one tier to reach a target size.
  final bool downscaledForTargetSize;

  /// The frame rate used for bitrate and size estimates: the expected output
  /// rate, or 30 when it is unknown.
  double get nominalOutputFrameRate => frameRate.outputFrameRate ?? 30;

  /// The estimated size in bytes of an output lasting [duration], including a
  /// small allowance for container overhead.
  int estimateOutputBytes(Duration duration) {
    final double seconds =
        duration.inMicroseconds / Duration.microsecondsPerSecond;
    final int audioBitrate = audio.mode == AudioMode.none
        ? 0
        : (audio.bitrate ?? 128000);
    final double mediaBytes = (videoBitrate + audioBitrate) * seconds / 8;
    return (mediaBytes * 1.02).ceil() + containerOverheadBytes(duration);
  }

  /// A conservative estimate of the MP4 index size for [duration]: sample
  /// tables grow with the number of video frames and audio packets.
  int containerOverheadBytes(Duration duration) {
    final double seconds =
        duration.inMicroseconds / Duration.microsecondsPerSecond;
    final double videoSamples = seconds * nominalOutputFrameRate;
    final double audioSamples = audio.mode == AudioMode.none
        ? 0
        : seconds * (audio.sampleRate ?? 48000) / 1024;
    // About 16 bytes per video sample (size, time-to-sample, sync, chunk) and
    // 8 per audio sample, plus fixed headers.
    return (4096 + videoSamples * 16 + audioSamples * 8).ceil();
  }

  @override
  bool operator ==(Object other) =>
      other is ResolvedEncoderSettings &&
      other.width == width &&
      other.height == height &&
      other.frameRate == frameRate &&
      other.videoBitrate == videoBitrate &&
      other.profile == profile &&
      other.level == level &&
      other.keyframeIntervalSeconds == keyframeIntervalSeconds &&
      other.maxBFrames == maxBFrames &&
      other.audio == audio &&
      other.sourceIsHdr == sourceIsHdr &&
      other.hdrFallback == hdrFallback &&
      other.downscaledForTargetSize == downscaledForTargetSize;

  @override
  int get hashCode => Object.hash(
    width,
    height,
    frameRate,
    videoBitrate,
    profile,
    level,
    keyframeIntervalSeconds,
    maxBFrames,
    audio,
    sourceIsHdr,
    hdrFallback,
    downscaledForTargetSize,
  );

  @override
  String toString() =>
      'ResolvedEncoderSettings($width×$height, $frameRate, $videoBitrate bps, '
      'H.264 ${profile.token} L${level.label}, keyframes ${keyframeIntervalSeconds}s, '
      'maxBFrames ${maxBFrames ?? 'default'}, $audio'
      '${sourceIsHdr ? ', HDR→SDR (fallback ${hdrFallback.name})' : ''}'
      '${downscaledForTargetSize ? ', downscaled for target size' : ''})';
}
