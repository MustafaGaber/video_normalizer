import 'dart:math' as math;

import '../errors.dart';
import '../models/configuration.dart';
import '../models/resolved_settings.dart';
import '../models/video_info.dart';
import 'encoder_settings_resolver.dart';

/// Adjusts resolved settings so the output fits a target file size.
///
/// ```
/// videoBitrate = (targetBytes × 8 − audioBitrate × duration − overhead) / duration
/// ```
///
/// The video bitrate is only ever lowered, never raised above what the
/// preset would use. Each resolution has a quality floor: half of the bitrate
/// the preset would normally use there, and never less than the configured
/// minimum. When the target needs less than the floor, the resolution is
/// lowered by one tier; when even that is not enough, the request fails with
/// [TargetSizeUnreachable] and the smallest size that would have worked. An
/// unusable video is never produced to hit a number.
///
/// This class is pure: it has no state and performs no I/O.
class TargetSizePlanner {
  /// Creates a planner.
  const TargetSizePlanner({this.resolver = const EncoderSettingsResolver()});

  /// The resolver used to compute settings at a lower resolution tier.
  final EncoderSettingsResolver resolver;

  /// The resolution tiers, largest first, as long edge × short edge of a
  /// 16:9 picture.
  static const List<({int longEdge, int shortEdge})> tiers =
      <({int longEdge, int shortEdge})>[
        (longEdge: 1920, shortEdge: 1080),
        (longEdge: 1280, shortEdge: 720),
        (longEdge: 854, shortEdge: 480),
        (longEdge: 640, shortEdge: 360),
        (longEdge: 426, shortEdge: 240),
      ];

  /// The fraction of the normal bitrate below which quality is considered
  /// unusable.
  static const double floorFraction = 0.5;

  /// The share of the computed video bitrate that is actually requested from
  /// the encoder. Rate control is approximate; the margin keeps typical
  /// overshoot inside the target.
  static const double safetyMargin = 0.96;

  /// The audio bitrate assumed for pass-through audio whose bitrate is
  /// unknown.
  static const int assumedAudioBitrate = 128000;

  /// Returns [settings] adjusted to fit [targetSizeBytes], or [settings]
  /// unchanged when it already fits.
  ///
  /// Throws [TargetSizeUnreachable] when the target cannot be met, or when
  /// the duration of the source is unknown.
  ResolvedEncoderSettings plan({
    required ResolvedEncoderSettings settings,
    required VideoInfo info,
    required VideoNormalizationConfiguration configuration,
    required int targetSizeBytes,
  }) {
    final Duration? duration = info.duration;
    if (duration == null || duration <= Duration.zero) {
      throw const TargetSizeUnreachable(
        'The duration of the source is unknown, so no bitrate can be derived '
        'from the target size.',
        platform: 'dart',
      );
    }
    final double seconds =
        duration.inMicroseconds / Duration.microsecondsPerSecond;

    final int available = _availableVideoBitrate(
      settings,
      seconds,
      duration,
      targetSizeBytes,
    );
    if (available >= settings.videoBitrate) {
      return settings; // The normal settings already fit.
    }

    final int floor = _floorFor(settings, configuration);
    if (available >= floor) {
      return _withBitrate(settings, available, downscaled: false);
    }

    // Step down exactly one tier.
    final ({int longEdge, int shortEdge})? tier = _nextTierBelow(settings);
    if (tier == null) {
      throw _unreachable(settings, floor, seconds, duration, targetSizeBytes);
    }
    final ResolvedEncoderSettings lower = resolver.resolveWithin(
      info: info,
      configuration: configuration,
      maxLongEdge: tier.longEdge,
      maxShortEdge: tier.shortEdge,
    );
    final int lowerAvailable = _availableVideoBitrate(
      lower,
      seconds,
      duration,
      targetSizeBytes,
    );
    final int lowerFloor = _floorFor(lower, configuration);
    if (lowerAvailable >= lowerFloor) {
      return _withBitrate(
        lower,
        math.min(lowerAvailable, lower.videoBitrate),
        downscaled: true,
      );
    }
    throw _unreachable(lower, lowerFloor, seconds, duration, targetSizeBytes);
  }

  /// The quality floor for [settings]: [floorFraction] of the bitrate that
  /// would normally be used at this resolution, and at least the configured
  /// minimum — unless the normal bitrate is itself below that minimum
  /// because the source's bitrate is.
  int _floorFor(
    ResolvedEncoderSettings settings,
    VideoNormalizationConfiguration configuration,
  ) {
    final int half = (settings.videoBitrate * floorFraction).round();
    final int minimum = math.min(
      configuration.minVideoBitrate,
      settings.videoBitrate,
    );
    return math.max(half, minimum);
  }

  int _audioBitrate(ResolvedEncoderSettings settings) =>
      switch (settings.audio.mode) {
        AudioMode.none => 0,
        AudioMode.passthrough ||
        AudioMode.encode => settings.audio.bitrate ?? assumedAudioBitrate,
      };

  int _availableVideoBitrate(
    ResolvedEncoderSettings settings,
    double seconds,
    Duration duration,
    int targetSizeBytes,
  ) {
    final int overheadBits = settings.containerOverheadBytes(duration) * 8;
    final double audioBits = _audioBitrate(settings) * seconds;
    final double videoBits = targetSizeBytes * 8 - audioBits - overheadBits;
    return (videoBits / seconds * safetyMargin).floor();
  }

  ({int longEdge, int shortEdge})? _nextTierBelow(
    ResolvedEncoderSettings settings,
  ) {
    final int short = math.min(settings.width, settings.height);
    for (final ({int longEdge, int shortEdge}) tier in tiers) {
      if (tier.shortEdge < short) {
        return tier;
      }
    }
    return null;
  }

  ResolvedEncoderSettings _withBitrate(
    ResolvedEncoderSettings settings,
    int bitrate, {
    required bool downscaled,
  }) => ResolvedEncoderSettings(
    width: settings.width,
    height: settings.height,
    frameRate: settings.frameRate,
    videoBitrate: bitrate,
    profile: settings.profile,
    level: settings.level,
    keyframeIntervalSeconds: settings.keyframeIntervalSeconds,
    maxBFrames: settings.maxBFrames,
    audio: settings.audio,
    sourceIsHdr: settings.sourceIsHdr,
    hdrFallback: settings.hdrFallback,
    downscaledForTargetSize: downscaled,
  );

  TargetSizeUnreachable _unreachable(
    ResolvedEncoderSettings settings,
    int floor,
    double seconds,
    Duration duration,
    int targetSizeBytes,
  ) {
    // Invert the bitrate formula at the floor, including the safety margin,
    // then nudge the result up until the forward formula agrees, so that the
    // size reported here is guaranteed to be accepted when asked for.
    final double videoBits = floor / safetyMargin * seconds;
    final double audioBits = _audioBitrate(settings) * seconds;
    int smallest =
        ((videoBits + audioBits) / 8).ceil() +
        settings.containerOverheadBytes(duration);
    while (_availableVideoBitrate(settings, seconds, duration, smallest) <
        floor) {
      smallest += 1;
    }
    return TargetSizeUnreachable(
      'A target of $targetSizeBytes bytes cannot be reached at an acceptable '
      'quality. The smallest achievable size is about $smallest bytes '
      '(${settings.width}×${settings.height} at $floor bit/s).',
      smallestAchievableBytes: smallest,
      platform: 'dart',
      details: <String, Object?>{
        'targetSizeBytes': targetSizeBytes,
        'smallestAchievableBytes': smallest,
        'floorVideoBitrate': floor,
        'width': settings.width,
        'height': settings.height,
      },
    );
  }
}
