import 'dart:math' as math;

import '../errors.dart';
import '../models/configuration.dart';
import '../models/resolved_settings.dart';
import '../models/video_info.dart';
import 'decision_engine.dart';

/// A pair of even pixel dimensions.
typedef VideoDimensions = ({int width, int height});

/// Computes the encoder settings for transcoding a source: dimensions, frame
/// rate, bitrate, profile, level and the audio plan.
///
/// The rules are those of `docs/PRESETS.md`. This class is pure: it has no
/// state and performs no I/O. The platform still confirms the result against
/// the live encoder before it starts.
class EncoderSettingsResolver {
  /// Creates a resolver.
  const EncoderSettingsResolver();

  /// A decimated frame rate must be at least this fraction of the configured
  /// maximum to be preferred over dropping frames by timestamp. With a
  /// 30 fps maximum this is 24 fps.
  static const double minDecimatedFraction = 0.8;

  /// The frame rate assumed for bitrate estimates when the source's is
  /// unknown.
  static const double assumedFrameRate = 30;

  /// Resolves the settings for [info] under [configuration].
  ///
  /// Throws [InvalidInput] when the picture dimensions are unknown, because
  /// no output size can be derived without them.
  ResolvedEncoderSettings resolve({
    required VideoInfo info,
    required VideoNormalizationConfiguration configuration,
  }) {
    return resolveWithin(
      info: info,
      configuration: configuration,
      maxLongEdge: configuration.maxLongEdge,
      maxShortEdge: configuration.maxShortEdge,
    );
  }

  /// As [resolve], but with explicit dimension limits. Used by the target
  /// size planner to step down one resolution tier.
  ResolvedEncoderSettings resolveWithin({
    required VideoInfo info,
    required VideoNormalizationConfiguration configuration,
    required int maxLongEdge,
    required int maxShortEdge,
  }) {
    final int? sourceWidth = info.displayWidth;
    final int? sourceHeight = info.displayHeight;
    if (sourceWidth == null ||
        sourceHeight == null ||
        sourceWidth <= 0 ||
        sourceHeight <= 0) {
      throw const InvalidInput(
        'The video dimensions could not be determined, so no output size can be derived.',
        platform: 'dart',
      );
    }

    final VideoDimensions dimensions = fitDimensions(
      width: sourceWidth,
      height: sourceHeight,
      maxLongEdge: maxLongEdge,
      maxShortEdge: maxShortEdge,
    );
    final FrameRatePlan frameRate = planFrameRate(
      info: info,
      maxFrameRate: configuration.maxFrameRate,
    );
    final double bitrateFrameRate =
        frameRate.outputFrameRate ??
        math.min(
          info.effectiveFrameRate ?? assumedFrameRate,
          configuration.maxFrameRate,
        );
    final AudioPlan audio = planAudio(info: info, configuration: configuration);
    final int bitrate = videoBitrate(
      width: dimensions.width,
      height: dimensions.height,
      frameRate: bitrateFrameRate,
      configuration: configuration,
      sourceBitrate: sourceVideoBitrateBound(info: info, audio: audio),
    );

    return ResolvedEncoderSettings(
      width: dimensions.width,
      height: dimensions.height,
      frameRate: frameRate,
      videoBitrate: bitrate,
      profile: configuration.h264Profile,
      level: configuration.h264Level,
      keyframeIntervalSeconds: configuration.keyframeIntervalSeconds,
      maxBFrames: configuration.maxBFrames,
      audio: audio,
      sourceIsHdr: info.hdrFormat?.isHdr ?? false,
      hdrFallback: configuration.hdrFallback,
    );
  }

  /// Scales [width]×[height] so that the long edge is at most [maxLongEdge]
  /// and the short edge at most [maxShortEdge], whichever binds first.
  ///
  /// The aspect ratio is preserved, nothing is ever scaled up, and both
  /// results are rounded down to even numbers (never below 2).
  static VideoDimensions fitDimensions({
    required int width,
    required int height,
    required int maxLongEdge,
    required int maxShortEdge,
  }) {
    final bool landscape = width >= height;
    final int long = landscape ? width : height;
    final int short = landscape ? height : width;

    int outLong = long;
    int outShort = short;
    if (long > maxLongEdge || short > maxShortEdge) {
      // Compare long/maxLong with short/maxShort without floating point:
      // the larger ratio is the constraint that binds.
      if (long * maxShortEdge >= short * maxLongEdge) {
        outLong = maxLongEdge;
        outShort = (short * maxLongEdge) ~/ long;
      } else {
        outShort = maxShortEdge;
        outLong = (long * maxShortEdge) ~/ short;
      }
    }
    outLong = math.max(2, outLong & ~1);
    outShort = math.max(2, outShort & ~1);
    return landscape
        ? (width: outLong, height: outShort)
        : (width: outShort, height: outLong);
  }

  /// Plans how the output frame rate is reached.
  ///
  /// * At or below [maxFrameRate]: every frame is kept.
  /// * Above it, with a constant frame rate: the smallest integer factor that
  ///   brings the rate to [maxFrameRate] or below is used when the result is
  ///   at least [minDecimatedFraction] of the maximum (60 → 30,
  ///   59.94 → 29.97, 50 → 25, 120 → 30).
  /// * Otherwise, including variable-frame-rate and unknown-rate sources:
  ///   frames are dropped by timestamp so the rate stays at or below the
  ///   maximum.
  static FrameRatePlan planFrameRate({
    required VideoInfo info,
    required double maxFrameRate,
  }) {
    final double? nominal = info.frameRate;
    final double? average = info.averageFrameRate;
    final double? source = nominal ?? average;

    if (source == null || source <= 0) {
      // Unknown: cap by timestamp, which is a no-op for slow sources.
      return FrameRatePlan(
        mode: FrameRateMode.cap,
        sourceFrameRate: null,
        outputFrameRate: null,
        cap: maxFrameRate,
      );
    }

    final double highest = math.max(nominal ?? 0, average ?? 0);
    if (!DecisionEngine.exceedsFrameRate(highest, maxFrameRate)) {
      return FrameRatePlan.keep(source);
    }

    if (info.isVariableFrameRate ?? false) {
      return FrameRatePlan(
        mode: FrameRateMode.cap,
        sourceFrameRate: source,
        outputFrameRate: null,
        cap: maxFrameRate,
      );
    }

    final double limit = maxFrameRate * (1 + DecisionEngine.frameRateTolerance);
    final int factor = (source / limit).ceil();
    final double decimated = source / factor;
    if (factor >= 2 && decimated >= maxFrameRate * minDecimatedFraction) {
      return FrameRatePlan(
        mode: FrameRateMode.decimate,
        sourceFrameRate: source,
        outputFrameRate: decimated,
        decimationFactor: factor,
      );
    }
    return FrameRatePlan(
      mode: FrameRateMode.cap,
      sourceFrameRate: source,
      outputFrameRate: maxFrameRate,
      cap: maxFrameRate,
    );
  }

  /// The bitrate the preset assigns to a picture of [width]×[height] at
  /// [frameRate]: bits per pixel per frame, before any clamping.
  static int presetBitrate({
    required int width,
    required int height,
    required double frameRate,
    required VideoNormalizationConfiguration configuration,
  }) => (configuration.bitsPerPixel * width * height * frameRate).round();

  /// The video bitrate in bits per second.
  ///
  /// [presetBitrate], raised to the configured floor, limited to what the
  /// H.264 level allows, and finally capped at [sourceBitrate] when that is
  /// known: the output never spends more bits than the source did.
  static int videoBitrate({
    required int width,
    required int height,
    required double frameRate,
    required VideoNormalizationConfiguration configuration,
    int? sourceBitrate,
  }) {
    int bitrate = presetBitrate(
      width: width,
      height: height,
      frameRate: frameRate,
      configuration: configuration,
    );
    bitrate = math.max(bitrate, configuration.minVideoBitrate);
    bitrate = math.min(
      bitrate,
      configuration.h264Level.maxBitrateFor(configuration.h264Profile),
    );
    if (sourceBitrate != null && sourceBitrate > 0) {
      bitrate = math.min(bitrate, sourceBitrate);
    }
    return bitrate;
  }

  /// The most the output video may spend, in bits per second, so that neither
  /// the video nor the file as a whole needs more bits than the source did.
  ///
  /// Two bounds, of which the lower one applies:
  ///
  /// * the source's own video bitrate, when the platform could read it;
  /// * the source's overall bitrate (size divided by duration) minus what the
  ///   output audio will take. This is the only bound for containers that
  ///   carry no per-track bitrate (WebM, for one), and it is the tighter one
  ///   when audio is re-encoded at a higher rate than the source's.
  ///
  /// Null when neither is known: there is then nothing to cap at.
  static int? sourceVideoBitrateBound({
    required VideoInfo info,
    required AudioPlan audio,
  }) {
    int? bound = info.videoBitrate;
    if (bound != null && bound <= 0) {
      bound = null;
    }
    final int? overall = info.overallBitrate;
    if (overall != null) {
      final int outputAudio = switch (audio.mode) {
        AudioMode.none => 0,
        AudioMode.passthrough => info.audioBitrate ?? 0,
        AudioMode.encode => audio.bitrate ?? 0,
      };
      final int remaining = overall - outputAudio;
      if (remaining > 0 && (bound == null || remaining < bound)) {
        bound = remaining;
      }
    }
    return bound;
  }

  /// Plans the audio: none when the source has none, pass-through when it is
  /// already AAC-LC mono or stereo at up to 48 kHz, otherwise re-encoding to
  /// AAC-LC at 48 kHz (44.1 kHz when the source is 44.1 kHz), mono or stereo
  /// as the source.
  static AudioPlan planAudio({
    required VideoInfo info,
    required VideoNormalizationConfiguration configuration,
  }) {
    if (info.hasAudio == false) {
      return const AudioPlan.none();
    }
    if (DecisionEngine.isAudioCompliant(info)) {
      return AudioPlan(
        mode: AudioMode.passthrough,
        sampleRate: info.audioSampleRate,
        channels: info.audioChannels,
        bitrate: info.audioBitrate,
      );
    }
    final int? sourceChannels = info.audioChannels;
    // More than two channels are mixed down to stereo; an unknown layout is
    // encoded as stereo.
    final int channels = sourceChannels == 1 ? 1 : 2;
    final int sampleRate = info.audioSampleRate == 44100 ? 44100 : 48000;
    return AudioPlan(
      mode: AudioMode.encode,
      sampleRate: sampleRate,
      channels: channels,
      bitrate: configuration.audioBitrateFor(channels),
    );
  }
}
