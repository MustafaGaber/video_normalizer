import 'package:meta/meta.dart';

import 'enums.dart';

/// A progress update for one request.
@immutable
class VideoProcessingProgress {
  /// Creates a progress update.
  const VideoProcessingProgress({
    required this.requestId,
    required this.stage,
    required this.elapsed,
    this.fraction,
    this.estimatedRemaining,
  });

  /// The request this update belongs to.
  final String requestId;

  /// The stage the request is in.
  final VideoProcessingStage stage;

  /// Progress of the current stage from 0.0 to 1.0, taken from the native
  /// engine. Null whenever the engine cannot report it; it is never
  /// estimated from elapsed time.
  final double? fraction;

  /// Time since `normalize()` was called.
  final Duration elapsed;

  /// The expected remaining time, computed from measured throughput. Only
  /// reported once at least 10 % is done and 3 seconds have passed.
  final Duration? estimatedRemaining;

  @override
  String toString() =>
      'VideoProcessingProgress($requestId, ${stage.name}'
      '${fraction == null ? '' : ', ${(fraction! * 100).toStringAsFixed(1)} %'}'
      ', elapsed ${elapsed.inMilliseconds} ms'
      '${estimatedRemaining == null ? '' : ', remaining ~${estimatedRemaining!.inSeconds} s'})';
}
