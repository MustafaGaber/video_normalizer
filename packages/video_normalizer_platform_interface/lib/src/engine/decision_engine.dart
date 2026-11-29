import 'dart:math' as math;

import '../models/configuration.dart';
import '../models/decision.dart';
import '../models/enums.dart';
import '../models/video_info.dart';

/// Decides what to do with a source: skip it, remux it, or transcode it.
///
/// The rule is conservative in one direction only: a source is skipped when
/// every criterion was positively confirmed. A property the platform could
/// not read is never assumed to be fine.
///
/// | Finding | Action |
/// |---|---|
/// | any stream-level reason | transcode |
/// | only container-level reasons | remux |
/// | no reason | skip |
///
/// This class is pure: it has no state and performs no I/O.
class DecisionEngine {
  /// Creates a decision engine.
  const DecisionEngine();

  /// Frame rates are compared with this relative tolerance, so that a
  /// 30.0 fps limit accepts 30000/1001 and container rounding such as 30.01.
  static const double frameRateTolerance = 0.005;

  /// The highest audio sample rate that is passed through, in Hz.
  static const int maxPassthroughSampleRate = 48000;

  /// Compares [info] with [configuration] and returns the action to take,
  /// together with every reason that keeps the source from being skipped.
  ///
  /// [SkipPolicy.analyzeOnly] yields the same decision as
  /// [SkipPolicy.skipWhenCompliant]; the caller simply does not execute it.
  VideoNormalizationDecision decide({
    required VideoInfo info,
    required VideoNormalizationConfiguration configuration,
    SkipPolicy skipPolicy = SkipPolicy.skipWhenCompliant,
    MetadataPolicy metadataPolicy = MetadataPolicy.stripLocation,
    int? targetSizeBytes,
  }) {
    final List<NormalizationReason> reasons = <NormalizationReason>[
      if (skipPolicy == SkipPolicy.alwaysTranscode)
        NormalizationReason.forcedByPolicy,
      ..._containerReasons(info),
      ..._videoReasons(info, configuration),
      ..._audioReasons(info),
      ..._trackReasons(info),
      ..._targetSizeReasons(info, targetSizeBytes),
      ..._metadataReasons(info, metadataPolicy),
      ..._fastStartReasons(info, configuration),
    ];

    final VideoNormalizationAction action;
    if (reasons.any((NormalizationReason reason) => reason.requiresTranscode)) {
      action = VideoNormalizationAction.transcoded;
    } else if (reasons.isNotEmpty) {
      action = VideoNormalizationAction.remuxed;
    } else {
      action = VideoNormalizationAction.skipped;
    }
    return VideoNormalizationDecision(
      action: action,
      reasons: List<NormalizationReason>.unmodifiable(reasons),
    );
  }

  /// Whether the audio of [info] may be copied unchanged: AAC-LC, mono or
  /// stereo, at most 48 kHz. False when any of that is unknown.
  static bool isAudioCompliant(VideoInfo info) =>
      info.hasAudio == true &&
      info.audioCodec == AudioCodec.aac &&
      info.audioProfile == 'lc' &&
      (info.audioChannels ?? 0) >= 1 &&
      (info.audioChannels ?? 99) <= 2 &&
      (info.audioSampleRate ?? 0) > 0 &&
      (info.audioSampleRate ?? maxPassthroughSampleRate + 1) <=
          maxPassthroughSampleRate;

  /// Whether [frameRate] exceeds [limit] by more than [frameRateTolerance].
  static bool exceedsFrameRate(double frameRate, double limit) =>
      frameRate > limit * (1 + frameRateTolerance);

  List<NormalizationReason> _containerReasons(VideoInfo info) {
    final VideoContainer? container = info.container;
    if (container == null) {
      return const <NormalizationReason>[NormalizationReason.containerUnknown];
    }
    if (container != VideoContainer.mp4) {
      return const <NormalizationReason>[NormalizationReason.containerNotMp4];
    }
    return const <NormalizationReason>[];
  }

  List<NormalizationReason> _videoReasons(
    VideoInfo info,
    VideoNormalizationConfiguration configuration,
  ) {
    final List<NormalizationReason> reasons = <NormalizationReason>[];
    if (info.videoTrackCount == 0) {
      return const <NormalizationReason>[NormalizationReason.noVideoTrack];
    }

    if (info.videoCodec != VideoCodec.h264) {
      reasons.add(NormalizationReason.videoCodecNotH264);
    } else {
      final String? profileToken = info.videoProfile;
      if (profileToken == null) {
        reasons.add(NormalizationReason.videoProfileUnknown);
      } else {
        final H264Profile? profile = H264Profile.tryParse(profileToken);
        if (profile == null ||
            profile.index > configuration.h264Profile.index) {
          reasons.add(NormalizationReason.videoProfileNotAllowed);
        }
      }
      final int? level = info.videoLevel;
      if (level == null) {
        reasons.add(NormalizationReason.videoLevelUnknown);
      } else if (level > configuration.h264Level.tenths) {
        reasons.add(NormalizationReason.videoLevelTooHigh);
      }
    }

    final int? width = info.displayWidth;
    final int? height = info.displayHeight;
    if (width == null || height == null || width <= 0 || height <= 0) {
      reasons.add(NormalizationReason.resolutionUnknown);
    } else if (math.max(width, height) > configuration.maxLongEdge ||
        math.min(width, height) > configuration.maxShortEdge) {
      reasons.add(NormalizationReason.resolutionTooLarge);
    }

    final double? nominal = info.frameRate;
    final double? average = info.averageFrameRate;
    if (nominal == null && average == null) {
      reasons.add(NormalizationReason.frameRateUnknown);
    } else {
      final double highest = math.max(nominal ?? 0, average ?? 0);
      if (exceedsFrameRate(highest, configuration.maxFrameRate)) {
        reasons.add(NormalizationReason.frameRateTooHigh);
      }
    }

    final HdrFormat? hdrFormat = info.hdrFormat;
    final int? bitDepth = info.bitDepth;
    if (hdrFormat == null && bitDepth == null) {
      reasons.add(NormalizationReason.dynamicRangeUnknown);
    } else {
      if (hdrFormat != null && hdrFormat.isHdr) {
        reasons.add(NormalizationReason.hdr);
      }
      if (bitDepth != null && bitDepth != 8) {
        reasons.add(NormalizationReason.bitDepthNot8);
      }
    }
    return reasons;
  }

  List<NormalizationReason> _audioReasons(VideoInfo info) {
    final bool? hasAudio = info.hasAudio;
    if (hasAudio == null) {
      return const <NormalizationReason>[
        NormalizationReason.audioPropertiesUnknown,
      ];
    }
    if (!hasAudio) {
      return const <NormalizationReason>[];
    }
    final List<NormalizationReason> reasons = <NormalizationReason>[];
    final AudioCodec? codec = info.audioCodec;
    final String? profile = info.audioProfile;
    final int? channels = info.audioChannels;
    final int? sampleRate = info.audioSampleRate;
    bool unknown = false;

    if (codec == null) {
      unknown = true;
    } else if (codec != AudioCodec.aac) {
      reasons.add(NormalizationReason.audioCodecNotAacLc);
    } else if (profile == null) {
      unknown = true;
    } else if (profile != 'lc') {
      reasons.add(NormalizationReason.audioCodecNotAacLc);
    }

    if (channels == null) {
      unknown = true;
    } else if (channels > 2) {
      reasons.add(NormalizationReason.audioChannelsNotAllowed);
    }

    if (sampleRate == null) {
      unknown = true;
    } else if (sampleRate > maxPassthroughSampleRate) {
      reasons.add(NormalizationReason.audioSampleRateNotAllowed);
    }

    if (unknown) {
      reasons.add(NormalizationReason.audioPropertiesUnknown);
    }
    return reasons;
  }

  List<NormalizationReason> _trackReasons(VideoInfo info) {
    final bool extra =
        (info.videoTrackCount ?? 1) > 1 ||
        (info.audioTrackCount ?? 0) > 1 ||
        (info.otherTrackCount ?? 0) > 0;
    return extra
        ? const <NormalizationReason>[NormalizationReason.extraTracks]
        : const <NormalizationReason>[];
  }

  List<NormalizationReason> _targetSizeReasons(
    VideoInfo info,
    int? targetSizeBytes,
  ) {
    if (targetSizeBytes == null) {
      return const <NormalizationReason>[];
    }
    final int? size = info.fileSize;
    // An unknown size cannot be shown to satisfy the bound.
    if (size == null || size > targetSizeBytes) {
      return const <NormalizationReason>[
        NormalizationReason.targetSizeRequested,
      ];
    }
    return const <NormalizationReason>[];
  }

  List<NormalizationReason> _metadataReasons(
    VideoInfo info,
    MetadataPolicy metadataPolicy,
  ) {
    if (metadataPolicy != MetadataPolicy.stripLocation) {
      return const <NormalizationReason>[];
    }
    // Unknown counts as "may be present": privacy errs on the side of removing.
    if (info.hasLocationMetadata != false || info.hasDeviceMetadata != false) {
      return const <NormalizationReason>[NormalizationReason.metadataToStrip];
    }
    return const <NormalizationReason>[];
  }

  List<NormalizationReason> _fastStartReasons(
    VideoInfo info,
    VideoNormalizationConfiguration configuration,
  ) {
    if (!configuration.ensureFastStart ||
        info.container != VideoContainer.mp4) {
      return const <NormalizationReason>[];
    }
    final bool? fastStart = info.isFastStart;
    if (fastStart == null) {
      return const <NormalizationReason>[NormalizationReason.fastStartUnknown];
    }
    return fastStart
        ? const <NormalizationReason>[]
        : const <NormalizationReason>[NormalizationReason.notFastStart];
  }
}
