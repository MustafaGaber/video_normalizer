import 'package:meta/meta.dart';

import 'enums.dart';

const Object _unset = Object();

/// The output specification a request is normalized to.
///
/// Instances are immutable and always valid: the public constructor and
/// [copyWith] throw an [ArgumentError] listing every problem when a value is
/// out of range or the values contradict each other.
///
/// Start from a preset and adjust it:
///
/// ```dart
/// final config = VideoNormalizationConfiguration.balanced.copyWith(
///   maxFrameRate: 25,
/// );
/// ```
@immutable
class VideoNormalizationConfiguration {
  /// Creates a configuration. Defaults are those of
  /// [VideoPreset.compatibility].
  ///
  /// Throws an [ArgumentError] when [validate] reports a problem.
  factory VideoNormalizationConfiguration({
    int maxLongEdge = 1280,
    int maxShortEdge = 720,
    double maxFrameRate = 30,
    H264Profile h264Profile = H264Profile.main,
    H264Level h264Level = H264Level.level31,
    double bitsPerPixel = 0.08,
    int minVideoBitrate = 300000,
    double keyframeIntervalSeconds = 2,
    int? maxBFrames = 0,
    int audioBitrateMono = 96000,
    int audioBitrateStereo = 128000,
    HdrFallback hdrFallback = HdrFallback.fail,
    bool ensureFastStart = true,
  }) {
    final VideoNormalizationConfiguration configuration =
        VideoNormalizationConfiguration._(
          maxLongEdge: maxLongEdge,
          maxShortEdge: maxShortEdge,
          maxFrameRate: maxFrameRate,
          h264Profile: h264Profile,
          h264Level: h264Level,
          bitsPerPixel: bitsPerPixel,
          minVideoBitrate: minVideoBitrate,
          keyframeIntervalSeconds: keyframeIntervalSeconds,
          maxBFrames: maxBFrames,
          audioBitrateMono: audioBitrateMono,
          audioBitrateStereo: audioBitrateStereo,
          hdrFallback: hdrFallback,
          ensureFastStart: ensureFastStart,
        );
    final List<String> problems = configuration.validate();
    if (problems.isNotEmpty) {
      throw ArgumentError(
        'Invalid VideoNormalizationConfiguration: ${problems.join('; ')}',
      );
    }
    return configuration;
  }

  const VideoNormalizationConfiguration._({
    required this.maxLongEdge,
    required this.maxShortEdge,
    required this.maxFrameRate,
    required this.h264Profile,
    required this.h264Level,
    required this.bitsPerPixel,
    required this.minVideoBitrate,
    required this.keyframeIntervalSeconds,
    required this.maxBFrames,
    required this.audioBitrateMono,
    required this.audioBitrateStereo,
    required this.hdrFallback,
    required this.ensureFastStart,
  });

  /// The configuration of a built-in preset.
  ///
  /// Throws an [ArgumentError] for [VideoPreset.custom], which has no
  /// predefined values.
  factory VideoNormalizationConfiguration.forPreset(VideoPreset preset) {
    switch (preset) {
      case VideoPreset.compatibility:
        return compatibility;
      case VideoPreset.balanced:
        return balanced;
      case VideoPreset.highQuality:
        return highQuality;
      case VideoPreset.custom:
        throw ArgumentError.value(
          preset,
          'preset',
          'VideoPreset.custom has no predefined configuration; pass one explicitly',
        );
    }
  }

  /// H.264 Main Level 3.1, 1280×720, 30 fps, 0.08 bits per pixel per frame.
  static const VideoNormalizationConfiguration compatibility =
      VideoNormalizationConfiguration._(
        maxLongEdge: 1280,
        maxShortEdge: 720,
        maxFrameRate: 30,
        h264Profile: H264Profile.main,
        h264Level: H264Level.level31,
        bitsPerPixel: 0.08,
        minVideoBitrate: 300000,
        keyframeIntervalSeconds: 2,
        maxBFrames: 0,
        audioBitrateMono: 96000,
        audioBitrateStereo: 128000,
        hdrFallback: HdrFallback.fail,
        ensureFastStart: true,
      );

  /// As [compatibility], with 0.10 bits per pixel per frame.
  static const VideoNormalizationConfiguration balanced =
      VideoNormalizationConfiguration._(
        maxLongEdge: 1280,
        maxShortEdge: 720,
        maxFrameRate: 30,
        h264Profile: H264Profile.main,
        h264Level: H264Level.level31,
        bitsPerPixel: 0.10,
        minVideoBitrate: 300000,
        keyframeIntervalSeconds: 2,
        maxBFrames: 0,
        audioBitrateMono: 96000,
        audioBitrateStereo: 128000,
        hdrFallback: HdrFallback.fail,
        ensureFastStart: true,
      );

  /// H.264 High Level 4.0, 1920×1080, 30 fps, 0.14 bits per pixel per frame,
  /// B-frames left to the encoder, 160 kbps stereo audio.
  static const VideoNormalizationConfiguration highQuality =
      VideoNormalizationConfiguration._(
        maxLongEdge: 1920,
        maxShortEdge: 1080,
        maxFrameRate: 30,
        h264Profile: H264Profile.high,
        h264Level: H264Level.level4,
        bitsPerPixel: 0.14,
        minVideoBitrate: 300000,
        keyframeIntervalSeconds: 2,
        maxBFrames: null,
        audioBitrateMono: 96000,
        audioBitrateStereo: 160000,
        hdrFallback: HdrFallback.fail,
        ensureFastStart: true,
      );

  /// The largest allowed long edge of the upright picture, in pixels.
  final int maxLongEdge;

  /// The largest allowed short edge of the upright picture, in pixels.
  final int maxShortEdge;

  /// The highest allowed frame rate.
  final double maxFrameRate;

  /// The H.264 profile to encode with, and the highest profile a source may
  /// have to be considered compliant.
  final H264Profile h264Profile;

  /// The H.264 level to encode with, and the highest level a source may have
  /// to be considered compliant.
  final H264Level h264Level;

  /// The video bitrate budget in bits per pixel per frame.
  final double bitsPerPixel;

  /// The lowest video bitrate the resolver chooses, in bits per second.
  final int minVideoBitrate;

  /// The distance between keyframes, in seconds.
  final double keyframeIntervalSeconds;

  /// The number of consecutive B-frames the encoder may use, or null to
  /// leave the choice to the encoder.
  final int? maxBFrames;

  /// The AAC bitrate for mono audio, in bits per second.
  final int audioBitrateMono;

  /// The AAC bitrate for stereo audio, in bits per second.
  final int audioBitrateStereo;

  /// What to do with HDR input that cannot be tone-mapped.
  final HdrFallback hdrFallback;

  /// Whether a source must have its `moov` box before the media data to be
  /// skipped. When true (the default), an otherwise compliant source whose
  /// index sits at the end of the file is remuxed, which is fast and
  /// lossless, so that every output meets the specification.
  final bool ensureFastStart;

  /// The AAC bitrate for [channels] channels.
  int audioBitrateFor(int channels) =>
      channels <= 1 ? audioBitrateMono : audioBitrateStereo;

  /// Returns every problem with this configuration; empty when it is valid.
  List<String> validate() {
    final List<String> problems = <String>[];
    if (maxLongEdge < 16 || maxLongEdge > 8192) {
      problems.add(
        'maxLongEdge must be between 16 and 8192 (was $maxLongEdge)',
      );
    }
    if (maxShortEdge < 16 || maxShortEdge > 8192) {
      problems.add(
        'maxShortEdge must be between 16 and 8192 (was $maxShortEdge)',
      );
    }
    if (maxShortEdge > maxLongEdge) {
      problems.add(
        'maxShortEdge ($maxShortEdge) must not exceed maxLongEdge ($maxLongEdge)',
      );
    }
    if (!(maxFrameRate >= 1 && maxFrameRate <= 120)) {
      problems.add(
        'maxFrameRate must be between 1 and 120 (was $maxFrameRate)',
      );
    }
    if (!(bitsPerPixel > 0 && bitsPerPixel <= 1)) {
      problems.add(
        'bitsPerPixel must be greater than 0 and at most 1 (was $bitsPerPixel)',
      );
    }
    if (minVideoBitrate < 50000) {
      problems.add(
        'minVideoBitrate must be at least 50000 (was $minVideoBitrate)',
      );
    }
    if (!(keyframeIntervalSeconds >= 0.1 && keyframeIntervalSeconds <= 10)) {
      problems.add(
        'keyframeIntervalSeconds must be between 0.1 and 10 (was $keyframeIntervalSeconds)',
      );
    }
    final int? bFrames = maxBFrames;
    if (bFrames != null && (bFrames < 0 || bFrames > 16)) {
      problems.add(
        'maxBFrames must be null or between 0 and 16 (was $bFrames)',
      );
    }
    if (h264Profile == H264Profile.baseline && bFrames != null && bFrames > 0) {
      problems.add(
        'the Baseline profile does not allow B-frames (maxBFrames was $bFrames)',
      );
    }
    if (audioBitrateMono < 16000 || audioBitrateMono > 320000) {
      problems.add(
        'audioBitrateMono must be between 16000 and 320000 (was $audioBitrateMono)',
      );
    }
    if (audioBitrateStereo < 16000 || audioBitrateStereo > 320000) {
      problems.add(
        'audioBitrateStereo must be between 16000 and 320000 (was $audioBitrateStereo)',
      );
    }
    // The level has to be able to carry the largest picture the limits allow.
    if (problems.isEmpty &&
        !h264Level.supports(
          width: maxLongEdge,
          height: maxShortEdge,
          frameRate: maxFrameRate,
        )) {
      problems.add(
        'H.264 Level ${h264Level.label} cannot carry '
        '$maxLongEdge×$maxShortEdge at $maxFrameRate fps',
      );
    }
    if (problems.isEmpty &&
        minVideoBitrate > h264Level.maxBitrateFor(h264Profile)) {
      problems.add(
        'minVideoBitrate ($minVideoBitrate) exceeds the limit of '
        'H.264 ${h264Profile.token} Level ${h264Level.label}',
      );
    }
    return problems;
  }

  /// Returns a copy with the given values replaced.
  ///
  /// Pass `maxBFrames: null` to leave B-frames to the encoder. Throws an
  /// [ArgumentError] when the result is not valid.
  VideoNormalizationConfiguration copyWith({
    int? maxLongEdge,
    int? maxShortEdge,
    double? maxFrameRate,
    H264Profile? h264Profile,
    H264Level? h264Level,
    double? bitsPerPixel,
    int? minVideoBitrate,
    double? keyframeIntervalSeconds,
    Object? maxBFrames = _unset,
    int? audioBitrateMono,
    int? audioBitrateStereo,
    HdrFallback? hdrFallback,
    bool? ensureFastStart,
  }) {
    if (!identical(maxBFrames, _unset) &&
        maxBFrames != null &&
        maxBFrames is! int) {
      throw ArgumentError.value(
        maxBFrames,
        'maxBFrames',
        'must be an int or null',
      );
    }
    return VideoNormalizationConfiguration(
      maxLongEdge: maxLongEdge ?? this.maxLongEdge,
      maxShortEdge: maxShortEdge ?? this.maxShortEdge,
      maxFrameRate: maxFrameRate ?? this.maxFrameRate,
      h264Profile: h264Profile ?? this.h264Profile,
      h264Level: h264Level ?? this.h264Level,
      bitsPerPixel: bitsPerPixel ?? this.bitsPerPixel,
      minVideoBitrate: minVideoBitrate ?? this.minVideoBitrate,
      keyframeIntervalSeconds:
          keyframeIntervalSeconds ?? this.keyframeIntervalSeconds,
      maxBFrames: identical(maxBFrames, _unset)
          ? this.maxBFrames
          : maxBFrames as int?,
      audioBitrateMono: audioBitrateMono ?? this.audioBitrateMono,
      audioBitrateStereo: audioBitrateStereo ?? this.audioBitrateStereo,
      hdrFallback: hdrFallback ?? this.hdrFallback,
      ensureFastStart: ensureFastStart ?? this.ensureFastStart,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is VideoNormalizationConfiguration &&
      other.maxLongEdge == maxLongEdge &&
      other.maxShortEdge == maxShortEdge &&
      other.maxFrameRate == maxFrameRate &&
      other.h264Profile == h264Profile &&
      other.h264Level == h264Level &&
      other.bitsPerPixel == bitsPerPixel &&
      other.minVideoBitrate == minVideoBitrate &&
      other.keyframeIntervalSeconds == keyframeIntervalSeconds &&
      other.maxBFrames == maxBFrames &&
      other.audioBitrateMono == audioBitrateMono &&
      other.audioBitrateStereo == audioBitrateStereo &&
      other.hdrFallback == hdrFallback &&
      other.ensureFastStart == ensureFastStart;

  @override
  int get hashCode => Object.hash(
    maxLongEdge,
    maxShortEdge,
    maxFrameRate,
    h264Profile,
    h264Level,
    bitsPerPixel,
    minVideoBitrate,
    keyframeIntervalSeconds,
    maxBFrames,
    audioBitrateMono,
    audioBitrateStereo,
    hdrFallback,
    ensureFastStart,
  );

  @override
  String toString() =>
      'VideoNormalizationConfiguration('
      '$maxLongEdge×$maxShortEdge@$maxFrameRate, '
      'H.264 ${h264Profile.token} L${h264Level.label}, '
      'bpp $bitsPerPixel, floor $minVideoBitrate, '
      'keyframes ${keyframeIntervalSeconds}s, '
      'maxBFrames ${maxBFrames ?? 'encoder default'}, '
      'audio $audioBitrateMono/$audioBitrateStereo, '
      'hdrFallback ${hdrFallback.name}, '
      'ensureFastStart $ensureFastStart)';
}
