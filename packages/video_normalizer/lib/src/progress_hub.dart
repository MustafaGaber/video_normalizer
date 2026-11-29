import 'dart:async';

import 'package:meta/meta.dart';
import 'package:video_normalizer_platform_interface/video_normalizer_platform_interface.dart';

/// Returns the current time. Injected so tests can control the clock.
typedef Clock = DateTime Function();

/// Turns raw stage and fraction updates into the per-request progress
/// streams the facade hands out.
///
/// It guarantees three things:
///
/// * **Isolation.** Each request id has its own stream. An update for one id
///   is never delivered on another id's stream.
/// * **Rate limiting.** At most [maxEventsPerSecond] events per request are
///   delivered. Updates that arrive faster are coalesced: the newest one is
///   delivered when the next slot opens. Terminal events are delivered
///   immediately and are never dropped.
/// * **Honest estimates.** `fraction` is passed through from the engine and
///   never invented. `estimatedRemaining` is computed from measured
///   throughput, and only once [etaMinimumFraction] of the stage is done and
///   [etaMinimumElapsed] has passed in it.
class ProgressHub {
  /// Creates a hub. [clock] defaults to the wall clock.
  ProgressHub({Clock? clock}) : _clock = clock ?? DateTime.now;

  /// The most events delivered per second for one request.
  static const int maxEventsPerSecond = 4;

  /// The shortest time between two delivered events of one request.
  static const Duration minInterval = Duration(
    milliseconds: 1000 ~/ maxEventsPerSecond,
  );

  /// The share of a stage that must be done before a remaining time is
  /// estimated.
  static const double etaMinimumFraction = 0.10;

  /// The time a stage must have been running before a remaining time is
  /// estimated.
  static const Duration etaMinimumElapsed = Duration(seconds: 3);

  final Clock _clock;
  final Map<String, _Channel> _channels = <String, _Channel>{};

  /// The progress stream of [requestId].
  ///
  /// It may be requested before the request starts. It is a broadcast stream
  /// that closes after the terminal event (completed, cancelled or failed).
  Stream<VideoProcessingProgress> stream(String requestId) =>
      _channel(requestId).controller.stream;

  /// Marks the start of [requestId]; elapsed time is measured from here.
  void begin(String requestId) {
    final _Channel channel = _channel(requestId);
    channel
      ..startedAt = _clock()
      ..active = true;
  }

  /// Whether [requestId] has begun and not yet reached a terminal stage.
  bool isActive(String requestId) => _channels[requestId]?.active ?? false;

  /// Reports that [requestId] is in [stage], optionally with a [fraction].
  ///
  /// Updates for a request that has not begun or has already finished are
  /// ignored, which makes late native events harmless.
  void report(
    String requestId,
    VideoProcessingStage stage, {
    double? fraction,
  }) {
    final _Channel? channel = _channels[requestId];
    if (channel == null || !channel.active) {
      return;
    }
    final DateTime now = _clock();

    if (stage != channel.stage) {
      channel
        ..stage = stage
        ..stageStartedAt = now
        ..stageStartFraction = fraction;
    } else if (channel.stageStartFraction == null && fraction != null) {
      // The first measurable point of this stage is the baseline for
      // throughput, so that queueing or set-up time does not distort it.
      channel
        ..stageStartedAt = now
        ..stageStartFraction = fraction;
    }

    final VideoProcessingProgress event = VideoProcessingProgress(
      requestId: requestId,
      stage: stage,
      fraction: fraction,
      elapsed: now.difference(channel.startedAt ?? now),
      estimatedRemaining: _estimateRemaining(channel, fraction, now),
    );

    if (stage.isTerminal) {
      channel.pendingTimer?.cancel();
      channel
        ..pending = null
        ..pendingTimer = null
        ..active = false;
      _deliver(channel, event, now);
      unawaited(channel.controller.close());
      _channels.remove(requestId);
      return;
    }

    final DateTime? last = channel.lastDeliveredAt;
    if (last == null || now.difference(last) >= minInterval) {
      channel.pendingTimer?.cancel();
      channel
        ..pending = null
        ..pendingTimer = null;
      _deliver(channel, event, now);
      return;
    }

    // Too soon: keep only the newest update and deliver it when the slot opens.
    channel.pending = event;
    channel.pendingTimer ??= Timer(minInterval - now.difference(last), () {
      channel.pendingTimer = null;
      final VideoProcessingProgress? pending = channel.pending;
      channel.pending = null;
      if (pending != null && channel.active) {
        _deliver(channel, pending, _clock());
      }
    });
  }

  /// The number of ids with an open stream. For tests.
  @visibleForTesting
  int get openChannelCount => _channels.length;

  void _deliver(_Channel channel, VideoProcessingProgress event, DateTime now) {
    channel.lastDeliveredAt = now;
    if (!channel.controller.isClosed) {
      channel.controller.add(event);
    }
  }

  Duration? _estimateRemaining(
    _Channel channel,
    double? fraction,
    DateTime now,
  ) {
    final double? start = channel.stageStartFraction;
    final DateTime? startedAt = channel.stageStartedAt;
    if (fraction == null || start == null || startedAt == null) {
      return null;
    }
    final Duration inStage = now.difference(startedAt);
    final double done = fraction - start;
    if (fraction < etaMinimumFraction ||
        inStage < etaMinimumElapsed ||
        done <= 0) {
      return null;
    }
    final double remaining = (1 - fraction).clamp(0.0, 1.0);
    final double microseconds = inStage.inMicroseconds * remaining / done;
    return Duration(microseconds: microseconds.round());
  }

  _Channel _channel(String requestId) {
    return _channels.putIfAbsent(requestId, () {
      late final _Channel channel;
      channel = _Channel(
        // Synchronous delivery: a listener has received the terminal event by
        // the time the request's future completes, so code that awaits
        // normalize() and then cancels its subscription never misses it.
        StreamController<VideoProcessingProgress>.broadcast(
          sync: true,
          onCancel: () {
            // Nobody listens and nothing runs: forget the id so that streams
            // requested for requests that never start do not accumulate.
            if (!channel.active && !channel.controller.hasListener) {
              _channels.remove(requestId);
            }
          },
        ),
      );
      return channel;
    });
  }
}

class _Channel {
  _Channel(this.controller);

  final StreamController<VideoProcessingProgress> controller;
  bool active = false;
  DateTime? startedAt;
  VideoProcessingStage? stage;
  DateTime? stageStartedAt;
  double? stageStartFraction;
  DateTime? lastDeliveredAt;
  VideoProcessingProgress? pending;
  Timer? pendingTimer;
}
