import 'package:meta/meta.dart';

import 'enums.dart';

/// Why a source is not left untouched.
///
/// Reasons fall into two groups. A *stream* reason means the compressed video
/// or audio itself does not meet the specification, so it must be decoded and
/// re-encoded. A *container* reason means the streams are fine and only the
/// file around them has to be rewritten, which is fast and lossless.
enum NormalizationReason {
  /// `SkipPolicy.alwaysTranscode` was requested.
  forcedByPolicy(
    requiresTranscode: true,
    'transcoding was requested by SkipPolicy.alwaysTranscode',
  ),

  /// The container is not MP4 (for example QuickTime or WebM).
  containerNotMp4(requiresTranscode: true, 'the container is not MP4'),

  /// The container could not be identified.
  containerUnknown(
    requiresTranscode: true,
    'the container could not be identified',
  ),

  /// The file has no video track.
  noVideoTrack(requiresTranscode: true, 'the file has no video track'),

  /// The video codec is not H.264.
  videoCodecNotH264(requiresTranscode: true, 'the video codec is not H.264'),

  /// The H.264 profile is above the configured one, or cannot be produced by
  /// this package (for example High 10).
  videoProfileNotAllowed(
    requiresTranscode: true,
    'the H.264 profile exceeds the configured one',
  ),

  /// The H.264 profile could not be read.
  videoProfileUnknown(
    requiresTranscode: true,
    'the H.264 profile could not be determined',
  ),

  /// The H.264 level is above the configured one.
  videoLevelTooHigh(
    requiresTranscode: true,
    'the H.264 level exceeds the configured one',
  ),

  /// The H.264 level could not be read.
  videoLevelUnknown(
    requiresTranscode: true,
    'the H.264 level could not be determined',
  ),

  /// The picture is larger than the configured limits.
  resolutionTooLarge(
    requiresTranscode: true,
    'the resolution exceeds the configured limits',
  ),

  /// The picture dimensions could not be read.
  resolutionUnknown(
    requiresTranscode: true,
    'the resolution could not be determined',
  ),

  /// The frame rate is above the configured maximum.
  frameRateTooHigh(
    requiresTranscode: true,
    'the frame rate exceeds the configured maximum',
  ),

  /// The frame rate could not be read.
  frameRateUnknown(
    requiresTranscode: true,
    'the frame rate could not be determined',
  ),

  /// The video is not 8-bit.
  bitDepthNot8(requiresTranscode: true, 'the video is not 8-bit'),

  /// The video is HDR (HLG, PQ or Dolby Vision).
  hdr(requiresTranscode: true, 'the video is HDR'),

  /// The dynamic range or bit depth could not be read.
  dynamicRangeUnknown(
    requiresTranscode: true,
    'the dynamic range could not be determined',
  ),

  /// The audio codec is not AAC-LC.
  audioCodecNotAacLc(requiresTranscode: true, 'the audio codec is not AAC-LC'),

  /// The audio has more than two channels.
  audioChannelsNotAllowed(
    requiresTranscode: true,
    'the audio has more than two channels',
  ),

  /// The audio sample rate is above 48 kHz.
  audioSampleRateNotAllowed(
    requiresTranscode: true,
    'the audio sample rate is above 48 kHz',
  ),

  /// The audio codec, profile, channel count or sample rate could not be read.
  audioPropertiesUnknown(
    requiresTranscode: true,
    'the audio format could not be determined',
  ),

  /// The file has more than one video or audio track, or tracks of another
  /// kind such as subtitles or timed metadata.
  extraTracks(requiresTranscode: true, 'the file has extra tracks'),

  /// A target file size was requested that the source exceeds.
  targetSizeRequested(
    requiresTranscode: true,
    'the source is larger than the requested target size',
  ),

  /// Location or device metadata is present and must be removed.
  metadataToStrip(
    requiresTranscode: false,
    'location or device metadata must be removed',
  ),

  /// The `moov` box comes after the media data.
  notFastStart(
    requiresTranscode: false,
    'the index (moov) is not at the start of the file',
  ),

  /// It could not be determined whether the `moov` box comes first.
  fastStartUnknown(
    requiresTranscode: false,
    'it could not be determined whether the index is at the start',
  );

  const NormalizationReason(
    this.description, {
    required this.requiresTranscode,
  });

  /// Whether this reason alone forces decoding and re-encoding. When false,
  /// rewriting the container is enough.
  final bool requiresTranscode;

  /// A short English description.
  final String description;
}

/// The outcome of comparing a source with a configuration.
@immutable
class VideoNormalizationDecision {
  /// Creates a decision.
  const VideoNormalizationDecision({
    required this.action,
    required this.reasons,
  });

  /// What is done with the source.
  final VideoNormalizationAction action;

  /// Everything that keeps the source from being skipped. Empty exactly when
  /// [action] is [VideoNormalizationAction.skipped].
  final List<NormalizationReason> reasons;

  /// Whether the source already meets the specification.
  bool get isCompliant => reasons.isEmpty;

  @override
  String toString() =>
      'VideoNormalizationDecision(${action.name}'
      '${reasons.isEmpty ? '' : ': ${reasons.map((NormalizationReason r) => r.name).join(', ')}'})';
}
