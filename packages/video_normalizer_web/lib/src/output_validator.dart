import 'dart:math' as math;

import 'package:video_normalizer_platform_interface/video_normalizer_platform_interface.dart';

import 'worker_messages.dart';

/// Compares what the worker read back from a finished output with what was
/// asked for.
///
/// Validation is never skipped: a job reports success only after [validate]
/// has passed. Every difference is collected, so a failure names all
/// mismatching fields at once. The rules are those of the Android and iOS
/// validators. Pure: it performs no I/O.
abstract final class OutputValidator {
  /// How far the output's duration may be from the source's, at least.
  static const int minDurationToleranceUs = 40000;

  /// The relative tolerance for frame rates.
  static const double frameRateTolerance = 0.02;

  /// Returns the fields of [output] that differ from what [job] asked for,
  /// each with `expected` and `actual`. Empty when the output is valid.
  static Map<String, Map<String, Object?>> compare({
    required EngineJob job,
    required VideoInfo output,
    int? sourceFrameCount,
    int? outputFrameCount,
  }) {
    final Map<String, Map<String, Object?>> mismatches =
        <String, Map<String, Object?>>{};
    void expect(String field, Object? expected, Object? actual, [bool? ok]) {
      if (!(ok ?? expected == actual)) {
        mismatches[field] = <String, Object?>{
          'expected': expected,
          'actual': actual,
        };
      }
    }

    final VideoInfo source = job.sourceInfo;
    final ResolvedEncoderSettings? settings =
        job.action == VideoNormalizationAction.transcoded ? job.settings : null;
    final AudioPlan audio = WorkerMessages.audioPlan(job);

    // ---- container ----
    expect('container', 'mp4', output.container?.token);
    expect('isFastStart', true, output.isFastStart);
    expect('videoTrackCount', 1, output.videoTrackCount);
    expect('otherTrackCount', 0, output.otherTrackCount);

    // ---- video ----
    expect('videoCodec', 'h264', output.videoCodec?.token);
    if (settings != null) {
      final String wanted = settings.profile.token;
      // Constrained Baseline is a subset of Baseline, so it satisfies it.
      expect(
        'videoProfile',
        wanted,
        output.videoProfile,
        output.videoProfile == wanted ||
            (wanted == 'baseline' &&
                output.videoProfile == 'constrained_baseline'),
      );
      // The stream may declare a lower level than requested, never a higher.
      final int? level = output.videoLevel;
      expect(
        'videoLevel',
        '<= ${settings.level.tenths}',
        level,
        level != null && level <= settings.level.tenths,
      );
      expect('displayWidth', settings.width, output.displayWidth);
      expect('displayHeight', settings.height, output.displayHeight);
      // Upright pixels: no rotation metadata is needed or expected.
      expect('rotationDegrees', 0, output.rotationDegrees);
      expect('bitDepth', 8, output.bitDepth);
      expect('hdrFormat', 'sdr', output.hdrFormat?.token);
      _frameRate(job, output, sourceFrameCount, outputFrameCount, expect);
    } else {
      // Remux: the streams must be exactly the source's.
      expect('videoProfile', source.videoProfile, output.videoProfile);
      expect('videoLevel', source.videoLevel, output.videoLevel);
      expect('displayWidth', source.displayWidth, output.displayWidth);
      expect('displayHeight', source.displayHeight, output.displayHeight);
      if (sourceFrameCount != null) {
        _frameCount(sourceFrameCount, outputFrameCount, expect);
      }
    }

    // ---- audio ----
    switch (audio.mode) {
      case AudioMode.none:
        expect('hasAudio', false, output.hasAudio);
        expect('audioTrackCount', 0, output.audioTrackCount);
      case AudioMode.passthrough:
        expect('hasAudio', true, output.hasAudio);
        expect('audioTrackCount', 1, output.audioTrackCount);
        expect(
          'audioCodec',
          source.audioCodec?.token,
          output.audioCodec?.token,
        );
        expect('audioProfile', source.audioProfile, output.audioProfile);
        expect(
          'audioSampleRate',
          source.audioSampleRate,
          output.audioSampleRate,
        );
        expect('audioChannels', source.audioChannels, output.audioChannels);
      case AudioMode.encode:
        expect('hasAudio', true, output.hasAudio);
        expect('audioTrackCount', 1, output.audioTrackCount);
        expect('audioCodec', 'aac', output.audioCodec?.token);
        expect('audioProfile', 'lc', output.audioProfile);
        expect('audioSampleRate', audio.sampleRate, output.audioSampleRate);
        expect('audioChannels', audio.channels, output.audioChannels);
    }

    // ---- duration ----
    final int? sourceUs = source.duration?.inMicroseconds;
    final int? outputUs = output.duration?.inMicroseconds;
    if (sourceUs != null && outputUs != null) {
      final int tolerance = durationToleranceUs(job, output);
      expect(
        'durationUs',
        '$sourceUs +/- $tolerance',
        outputUs,
        (outputUs - sourceUs).abs() <= tolerance,
      );
    }

    // ---- metadata ----
    if (job.stripLocationMetadata) {
      expect('hasLocationMetadata', false, output.hasLocationMetadata);
      expect('hasDeviceMetadata', false, output.hasDeviceMetadata);
    }
    return mismatches;
  }

  /// Throws [OutputValidationFailed] when [compare] finds a difference.
  static void validate({
    required EngineJob job,
    required VideoInfo output,
    int? sourceFrameCount,
    int? outputFrameCount,
  }) {
    final Map<String, Map<String, Object?>> mismatches = compare(
      job: job,
      output: output,
      sourceFrameCount: sourceFrameCount,
      outputFrameCount: outputFrameCount,
    );
    if (mismatches.isEmpty) {
      return;
    }
    final String summary = mismatches.entries
        .map(
          (MapEntry<String, Map<String, Object?>> e) =>
              '${e.key} expected ${e.value['expected']}, was ${e.value['actual']}',
        )
        .join('; ');
    throw OutputValidationFailed(
      'The output does not match the resolved settings: $summary',
      platform: 'web',
      details: <String, Object?>{
        'requestId': job.requestId,
        'mismatches': mismatches,
      },
    );
  }

  /// How far the output's duration may be from the source's: one output
  /// frame, and never less than 40 ms.
  static int durationToleranceUs(EngineJob job, VideoInfo output) {
    final double? rate =
        WorkerMessages.expectedFrameRate(job) ??
        output.averageFrameRate ??
        output.frameRate;
    final int frameUs = rate != null && rate > 0
        ? (Duration.microsecondsPerSecond / rate).floor()
        : 0;
    return math.max(minDurationToleranceUs, frameUs);
  }

  /// Checks the frame rate through the frame count, which is exact, when the
  /// source's count is known; otherwise through the average rate.
  static void _frameRate(
    EngineJob job,
    VideoInfo output,
    int? sourceFrameCount,
    int? outputFrameCount,
    void Function(String, Object?, Object?, [bool?]) expect,
  ) {
    final FrameRatePlan plan = job.settings!.frameRate;
    final double? average = output.averageFrameRate;
    final double? cap = plan.mode == FrameRateMode.cap ? plan.cap : null;
    if (cap != null) {
      // Dropping by timestamp: the result is bounded, not predictable.
      expect(
        'averageFrameRate',
        '<= $cap',
        average,
        average != null && average <= cap * (1 + frameRateTolerance),
      );
      return;
    }
    if (sourceFrameCount != null) {
      final int factor = plan.mode == FrameRateMode.decimate
          ? plan.decimationFactor
          : 1;
      _frameCount(
        factor > 1 ? (sourceFrameCount / factor).ceil() : sourceFrameCount,
        outputFrameCount,
        expect,
      );
      return;
    }
    final double? expectedRate = WorkerMessages.expectedFrameRate(job);
    if (expectedRate == null) {
      return;
    }
    expect(
      'averageFrameRate',
      expectedRate,
      average,
      average != null &&
          (average - expectedRate).abs() <=
              math.max(0.5, expectedRate * frameRateTolerance),
    );
  }

  static void _frameCount(
    int expectedFrames,
    int? actualFrames,
    void Function(String, Object?, Object?, [bool?]) expect,
  ) {
    if (actualFrames == null) {
      return;
    }
    // The first or last frame may be dropped or repeated at the edges.
    final int tolerance = math.max(2, expectedFrames ~/ 100);
    expect(
      'frameCount',
      expectedFrames,
      actualFrames,
      (actualFrames - expectedFrames).abs() <= tolerance,
    );
  }
}
