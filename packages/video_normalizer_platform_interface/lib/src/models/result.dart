import 'package:meta/meta.dart';

import 'decision.dart';
import 'enums.dart';
import 'resolved_settings.dart';
import 'video_info.dart';
import 'video_output.dart';

/// A non-fatal remark about how a request was carried out.
///
/// Warnings exist so that nothing is ever substituted silently: whenever the
/// result differs from what was asked for in a permitted way, a warning says
/// so.
@immutable
class VideoNormalizationWarning {
  /// Creates a warning.
  const VideoNormalizationWarning({required this.code, required this.message});

  /// The encoder does not support the requested H.264 level; the highest
  /// supported level below it was used.
  static const String encoderLevelLowered = 'encoder_level_lowered';

  /// Web: the browser's encoder declared a higher H.264 level than was asked
  /// for. The stream was checked against the limits of the requested level
  /// and its declaration set to that level.
  static const String levelDeclarationCorrected =
      'h264_level_declaration_corrected';

  /// The encoder rejected the upright portrait size; the video was encoded
  /// in landscape with rotation metadata instead. It still plays upright.
  static const String rotationMetadataUsed = 'rotation_metadata_used';

  /// HDR input was encoded without tone mapping because
  /// `HdrFallback.passThrough` was requested and no tone-mapping path exists.
  static const String hdrNotToneMapped = 'hdr_not_tone_mapped';

  /// The resolution was lowered by one tier to reach the target file size.
  static const String downscaledForTargetSize = 'downscaled_for_target_size';

  /// The output is larger than the requested target size. Encoder rate
  /// control is approximate; the result is still a valid, validated video.
  static const String targetSizeExceeded = 'target_size_exceeded';

  /// Some metadata could not be removed on this platform.
  static const String metadataNotFullyRemovable =
      'metadata_not_fully_removable';

  /// Compliant audio had to be re-encoded because the engine could not copy
  /// it unchanged.
  static const String audioPassthroughUnavailable =
      'audio_passthrough_unavailable';

  /// The output is more than [sizeGrowthTolerance] larger than the source.
  /// This can happen for short or already heavily compressed sources.
  static const String outputLargerThanSource = 'output_larger_than_source';

  /// The relative growth above which [outputLargerThanSource] is reported:
  /// one percent. Rewriting a file's index alone changes its size by a few
  /// hundred bytes in either direction.
  static const double sizeGrowthTolerance = 0.01;

  /// A stable, machine-readable identifier; one of the constants above.
  final String code;

  /// A human-readable explanation.
  final String message;

  @override
  bool operator ==(Object other) =>
      other is VideoNormalizationWarning &&
      other.code == code &&
      other.message == message;

  @override
  int get hashCode => Object.hash(code, message);

  @override
  String toString() => 'VideoNormalizationWarning($code: $message)';
}

/// Numbers describing what a request did. Unavailable values are null.
@immutable
class VideoNormalizationStatistics {
  /// Creates statistics.
  const VideoNormalizationStatistics({
    required this.action,
    required this.processingTime,
    this.sourceSize,
    this.outputSize,
    this.sourceWidth,
    this.sourceHeight,
    this.outputWidth,
    this.outputHeight,
    this.sourceVideoCodec,
    this.outputVideoCodec,
    this.sourceAudioCodec,
    this.outputAudioCodec,
    this.sourceFrameRate,
    this.outputFrameRate,
    this.sourceDuration,
    this.outputDuration,
    this.sourceAudioSampleRate,
    this.outputAudioSampleRate,
    this.sourceAudioChannels,
    this.outputAudioChannels,
  });

  /// What was done.
  final VideoNormalizationAction action;

  /// Wall-clock time from `normalize()` being called to its completion.
  final Duration processingTime;

  /// The size of the source in bytes.
  final int? sourceSize;

  /// The size of the output in bytes.
  final int? outputSize;

  /// The upright width of the source.
  final int? sourceWidth;

  /// The upright height of the source.
  final int? sourceHeight;

  /// The upright width of the output.
  final int? outputWidth;

  /// The upright height of the output.
  final int? outputHeight;

  /// The video codec of the source.
  final VideoCodec? sourceVideoCodec;

  /// The video codec of the output.
  final VideoCodec? outputVideoCodec;

  /// The audio codec of the source.
  final AudioCodec? sourceAudioCodec;

  /// The audio codec of the output.
  final AudioCodec? outputAudioCodec;

  /// The frame rate of the source.
  final double? sourceFrameRate;

  /// The frame rate of the output.
  final double? outputFrameRate;

  /// The duration of the source.
  final Duration? sourceDuration;

  /// The duration of the output.
  final Duration? outputDuration;

  /// The audio sample rate of the source.
  final int? sourceAudioSampleRate;

  /// The audio sample rate of the output.
  final int? outputAudioSampleRate;

  /// The audio channel count of the source.
  final int? sourceAudioChannels;

  /// The audio channel count of the output.
  final int? outputAudioChannels;

  /// Output size divided by source size: 0.25 means the output is a quarter
  /// of the source. Null when either size is unknown or the source is empty.
  double? get compressionRatio {
    final int? source = sourceSize;
    final int? output = outputSize;
    if (source == null || output == null || source <= 0) {
      return null;
    }
    return output / source;
  }

  /// How much smaller the output is than the source, in percent. Negative
  /// when the output is larger.
  double? get percentageReduction {
    final double? ratio = compressionRatio;
    return ratio == null ? null : (1 - ratio) * 100;
  }

  @override
  String toString() =>
      'VideoNormalizationStatistics(${action.name}, '
      '$sourceSize → $outputSize bytes, '
      '$sourceWidth×$sourceHeight → $outputWidth×$outputHeight, '
      '${sourceVideoCodec?.token} → ${outputVideoCodec?.token}, '
      '$sourceFrameRate → $outputFrameRate fps, '
      'in ${processingTime.inMilliseconds} ms)';
}

/// The outcome of a successful request.
@immutable
class VideoNormalizationResult {
  /// Creates a result.
  const VideoNormalizationResult({
    required this.requestId,
    required this.action,
    required this.decision,
    required this.sourceInfo,
    required this.statistics,
    this.output,
    this.outputInfo,
    this.settings,
    this.warnings = const <VideoNormalizationWarning>[],
  });

  /// The id of the request this result belongs to.
  final String requestId;

  /// The normalized video, or null for `SkipPolicy.analyzeOnly`.
  final VideoOutput? output;

  /// What was done — or, for `SkipPolicy.analyzeOnly`, what would be done.
  final VideoNormalizationAction action;

  /// The decision and the reasons behind it.
  final VideoNormalizationDecision decision;

  /// What analysis found in the source.
  final VideoInfo sourceInfo;

  /// What the platform read back from the output while validating it. Null
  /// when no output was produced; equal to [sourceInfo] when the source was
  /// skipped.
  final VideoInfo? outputInfo;

  /// The encoder settings that were resolved, or null when nothing is
  /// encoded (skip and remux).
  final ResolvedEncoderSettings? settings;

  /// Sizes, dimensions, codecs, durations and timing.
  final VideoNormalizationStatistics statistics;

  /// Everything that deviates, in a permitted and documented way, from what
  /// was asked for.
  final List<VideoNormalizationWarning> warnings;

  /// Whether this is the result of `SkipPolicy.analyzeOnly`.
  bool get isAnalysisOnly => output == null;

  @override
  String toString() =>
      'VideoNormalizationResult($requestId, ${action.name}, '
      '${output == null ? 'no output' : 'output ${output!.path ?? 'blob'}'}, '
      '${warnings.length} warning(s))';
}
