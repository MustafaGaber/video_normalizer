import 'dart:async';

import 'package:meta/meta.dart';
import 'package:video_normalizer_platform_interface/video_normalizer_platform_interface.dart';

import 'batch.dart';
import 'pipeline.dart';
import 'progress_hub.dart';
import 'task_registry.dart';

/// Normalizes videos into a standard MP4 that plays on current and older
/// devices.
///
/// ```dart
/// final request = VideoNormalizationRequest(
///   input: VideoInput.file(pickedPath),
///   preset: VideoPreset.compatibility,
/// );
///
/// final sub = VideoNormalizer.instance
///     .progress(request.id)
///     .listen((p) => debugPrint('${p.stage} ${p.fraction}'));
///
/// final result = await VideoNormalizer.instance.normalize(request);
/// // result.action, result.output.path / result.output.blob, result.statistics
/// ```
///
/// All processing happens on the device or in the browser. Nothing is
/// uploaded anywhere.
class VideoNormalizer {
  VideoNormalizer._({VideoNormalizerPlatform? platform, Clock? clock})
    : _platformOverride = platform,
      _clock = clock ?? DateTime.now,
      _progress = ProgressHub(clock: clock);

  /// Creates an instance bound to [platform] instead of the registered one.
  ///
  /// For tests; apps use [instance].
  @visibleForTesting
  VideoNormalizer.withPlatform(VideoNormalizerPlatform platform, {Clock? clock})
    : this._(platform: platform, clock: clock);

  /// The shared instance.
  static final VideoNormalizer instance = VideoNormalizer._();

  /// The smallest value accepted by [setMaxConcurrentJobs].
  static const int minConcurrentJobs = 1;

  /// The largest value accepted by [setMaxConcurrentJobs].
  static const int maxConcurrentJobs = 2;

  final VideoNormalizerPlatform? _platformOverride;
  final Clock _clock;
  final ProgressHub _progress;
  final TaskRegistry _tasks = TaskRegistry();

  VideoNormalizerPlatform? _subscribedPlatform;
  StreamSubscription<EngineProgressEvent>? _engineEvents;
  VideoNormalizerPlatform? _capabilitiesPlatform;
  Future<VideoCapabilities>? _capabilities;

  VideoNormalizerPlatform get _platform =>
      _platformOverride ?? VideoNormalizerPlatform.instance;

  /// Normalizes the video described by [request].
  ///
  /// The stages are the same on every platform: the source is analyzed, a
  /// decision is made (skip, remux or transcode), encoder settings are
  /// resolved and confirmed against the live encoder, the video is processed,
  /// and the output is validated before this future completes. A file that
  /// fails validation is deleted and never returned.
  ///
  /// Requests run one at a time by default and wait in arrival order; see
  /// [setMaxConcurrentJobs].
  ///
  /// Throws a [VideoNormalizationException]; see `docs/ERRORS.md` for every
  /// code. Throws a [StateError] when a request with the same id is already
  /// active.
  Future<VideoNormalizationResult> normalize(
    VideoNormalizationRequest request,
  ) async {
    final VideoNormalizerPlatform platform = _platform;
    final NormalizationTask task = _tasks.register(request);
    _listenToEngine(platform);

    Timer? timeoutTimer;
    final Duration? timeout = request.timeout;
    if (timeout != null) {
      timeoutTimer = Timer(timeout, () {
        task.timedOut = true;
        unawaited(_cancelTask(task, platform));
      });
    }

    try {
      return await NormalizationPipeline(
        platform: platform,
        progress: _progress,
        capabilities: () => _cachedCapabilities(platform),
        clock: _clock,
      ).run(task);
    } finally {
      timeoutTimer?.cancel();
      _tasks.complete(task);
    }
  }

  /// Normalizes [requests] one after the other, in the order given.
  ///
  /// Unlike calling [normalize] for each request at once, a batch analyzes
  /// and processes one source at a time, whatever [setMaxConcurrentJobs]
  /// says: the next request starts when the previous one has finished. That
  /// keeps memory and storage use at what a single request needs.
  ///
  /// A request that fails does not stop the batch, unless [stopOnError] is
  /// true; the requests after it then end with [NormalizationCancelled]
  /// without being started. The returned batch reports every outcome, can be
  /// cancelled, and has a progress stream for the batch as a whole.
  ///
  /// Throws an [ArgumentError] when two requests have the same id.
  VideoNormalizationBatch normalizeAll(
    List<VideoNormalizationRequest> requests, {
    bool stopOnError = false,
  }) => VideoNormalizationBatch(
    requests: requests,
    normalize: normalize,
    progressOf: progress,
    cancel: cancel,
    stopOnError: stopOnError,
  );

  /// The progress of the request with [requestId].
  ///
  /// The stream may be listened to before `normalize()` is called. It is a
  /// broadcast stream, delivers at most four events per second, and closes
  /// after the terminal event (`completed`, `cancelled` or `failed`). Events
  /// of other requests never appear on it.
  Stream<VideoProcessingProgress> progress(String requestId) =>
      _progress.stream(requestId);

  /// Cancels the request with [requestId].
  ///
  /// Returns true when the request was active. The future completes after
  /// the native task has stopped, its partial output has been deleted and its
  /// codecs or worker have been released; the pending `normalize()` future
  /// has then completed with [NormalizationCancelled].
  ///
  /// Cancelling an unknown or finished id is a no-op that returns false.
  Future<bool> cancel(String requestId) async {
    final NormalizationTask? task = _tasks[requestId];
    if (task == null) {
      return false;
    }
    await _cancelTask(task, _platform);
    return true;
  }

  /// Reads stream-level information about [input] without decoding media.
  ///
  /// Fields the platform cannot determine are null.
  ///
  /// Throws [InvalidInput] for missing, unreadable, empty or zero-duration
  /// inputs and for files without a video track.
  Future<VideoInfo> inspect(VideoInput input) => _platform.inspect(input);

  /// Reports what the current platform can do: encoders, maximum
  /// dimensions, HDR tone mapping, and on the web the browser prerequisites.
  ///
  /// The report is computed once and cached.
  Future<VideoCapabilities> capabilities() => _cachedCapabilities(_platform);

  /// Sets how many requests may be processed at the same time: 1 (the
  /// default) or 2. Further requests wait in first-in first-out order.
  ///
  /// Throws a [RangeError] for any other value.
  Future<void> setMaxConcurrentJobs(int count) {
    RangeError.checkValueInInterval(
      count,
      minConcurrentJobs,
      maxConcurrentJobs,
      'count',
    );
    return _platform.setMaxConcurrentJobs(count);
  }

  /// Deletes temporary files left behind by earlier runs, for example after
  /// the app was killed mid-transcode. Files of active requests are kept.
  ///
  /// Call it once at start-up. Returns the number of files removed.
  Future<int> cleanupTemporaryFiles() => _platform.cleanupTemporaryFiles();

  /// The ids of the requests that are currently active in this isolate.
  List<String> get activeRequestIds => _tasks.activeIds;

  Future<void> _cancelTask(
    NormalizationTask task,
    VideoNormalizerPlatform platform,
  ) async {
    task.cancelRequested = true;
    if (task.engineJobStarted) {
      try {
        await platform.cancelJob(task.request.id);
      } on Object {
        // The outcome of the job is reported by its own future; an error
        // while asking it to stop must not mask that.
      }
    }
    await task.finished;
  }

  Future<VideoCapabilities> _cachedCapabilities(
    VideoNormalizerPlatform platform,
  ) {
    final Future<VideoCapabilities>? cached = _capabilities;
    if (cached != null && identical(_capabilitiesPlatform, platform)) {
      return cached;
    }
    final Future<VideoCapabilities> future = platform.capabilities();
    _capabilitiesPlatform = platform;
    _capabilities = future;
    // A failed lookup is not cached, so that the next call tries again.
    future.then<void>(
      (_) {},
      onError: (Object _) {
        if (identical(_capabilities, future)) {
          _capabilities = null;
        }
      },
    );
    return future;
  }

  void _listenToEngine(VideoNormalizerPlatform platform) {
    if (identical(_subscribedPlatform, platform)) {
      return;
    }
    unawaited(_engineEvents?.cancel());
    _subscribedPlatform = platform;
    _engineEvents = platform.progressEvents.listen(
      (EngineProgressEvent event) => _progress.report(
        event.requestId,
        event.stage,
        fraction: event.fraction,
      ),
      // Progress is best effort: a broken event stream must never fail a job.
      onError: (Object _) {},
    );
  }
}
