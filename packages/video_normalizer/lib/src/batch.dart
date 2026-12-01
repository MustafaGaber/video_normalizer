import 'dart:async';

import 'package:meta/meta.dart';
import 'package:video_normalizer_platform_interface/video_normalizer_platform_interface.dart';

/// The outcome of one request of a batch: a [result] or an [error], never
/// both.
@immutable
class VideoBatchItem {
  /// Creates the outcome of the request at [index].
  const VideoBatchItem({
    required this.index,
    required this.request,
    this.result,
    this.error,
  }) : assert(
         (result == null) != (error == null),
         'An item has either a result or an error.',
       );

  /// The position of [request] in the list given to `normalizeAll()`.
  final int index;

  /// The request.
  final VideoNormalizationRequest request;

  /// What `normalize()` returned, or null when it failed.
  final VideoNormalizationResult? result;

  /// What `normalize()` threw, or null when it succeeded.
  final VideoNormalizationException? error;

  /// Whether the request produced a result.
  bool get isSuccess => result != null;

  /// Whether the request was cancelled, or never started because the batch
  /// was cancelled or stopped before its turn.
  bool get wasCancelled => error is NormalizationCancelled;

  @override
  String toString() => isSuccess
      ? 'VideoBatchItem($index, ${result!.action.name})'
      : 'VideoBatchItem($index, ${error!.code})';
}

/// How far a batch has come.
@immutable
class VideoBatchProgress {
  /// Creates a progress report.
  const VideoBatchProgress({
    required this.total,
    required this.finished,
    this.currentIndex,
    this.current,
    this.currentFraction = 0,
  });

  /// The number of requests in the batch.
  final int total;

  /// The number of requests that have finished, whatever their outcome.
  final int finished;

  /// The index of the request being processed, or null when none is.
  final int? currentIndex;

  /// The latest progress of the request being processed, when it has
  /// reported any.
  final VideoProcessingProgress? current;

  /// How far the request being processed has come, 0.0 to 1.0: the highest
  /// fraction it has reported so far. It does not fall back when the request
  /// enters a stage that reports no fraction, or one that counts from zero
  /// again.
  final double currentFraction;

  /// Whether every request has finished.
  bool get isDone => finished >= total;

  /// The progress of the whole batch, 0.0 to 1.0, counting every request
  /// equally: finished requests plus [currentFraction]. It never goes
  /// backwards.
  double get fraction {
    if (total == 0) {
      return 1;
    }
    final double running = isDone ? 0 : currentFraction.clamp(0.0, 1.0);
    return ((finished + running) / total).clamp(0.0, 1.0);
  }

  @override
  String toString() =>
      'VideoBatchProgress($finished of $total'
      '${currentIndex == null ? '' : ', at $currentIndex: ${current?.stage.name}'})';
}

/// A list of requests that is processed one after the other.
///
/// Returned by `VideoNormalizer.normalizeAll()`. The requests run strictly in
/// the order given, one at a time: the next one is analyzed only when the
/// previous one has finished. A request that fails does not stop the batch
/// unless `stopOnError` was set.
///
/// ```dart
/// final batch = VideoNormalizer.instance.normalizeAll([
///   for (final file in picked) VideoNormalizationRequest(input: VideoInput.file(file)),
/// ]);
/// batch.progress.listen((p) => showProgress(p.fraction));
/// for (final item in await batch.done) {
///   if (item.isSuccess) await upload(item.result!.output!);
/// }
/// ```
class VideoNormalizationBatch {
  /// Creates a batch. Called by `VideoNormalizer.normalizeAll()`.
  @internal
  VideoNormalizationBatch({
    required List<VideoNormalizationRequest> requests,
    required this._normalize,
    required this._progressOf,
    required this._cancel,
    required this.stopOnError,
  }) : requests = List<VideoNormalizationRequest>.unmodifiable(requests) {
    final Set<String> ids = <String>{};
    for (final VideoNormalizationRequest request in this.requests) {
      if (!ids.add(request.id)) {
        throw ArgumentError.value(
          request.id,
          'requests',
          'Two requests of a batch have the same id',
        );
      }
    }
    _done = _run();
  }

  /// The requests, in the order in which they are processed.
  final List<VideoNormalizationRequest> requests;

  /// Whether the batch stops at the first request that fails.
  final bool stopOnError;

  final Future<VideoNormalizationResult> Function(VideoNormalizationRequest)
  _normalize;
  final Stream<VideoProcessingProgress> Function(String) _progressOf;
  final Future<bool> Function(String) _cancel;
  final StreamController<VideoBatchItem> _items =
      StreamController<VideoBatchItem>.broadcast();
  final StreamController<VideoBatchProgress> _progress =
      StreamController<VideoBatchProgress>.broadcast();
  late final Future<List<VideoBatchItem>> _done;
  String? _currentId;
  bool _cancelRequested = false;
  String? _stopReason;

  /// Completes when every request has finished, with one item per request in
  /// the order of [requests]. It never completes with an error: failures are
  /// in the items.
  Future<List<VideoBatchItem>> get done => _done;

  /// Each item as its request finishes, in order. A broadcast stream that
  /// closes when the batch is done.
  Stream<VideoBatchItem> get items => _items.stream;

  /// The progress of the batch as a whole. A broadcast stream that closes
  /// when the batch is done. The progress of a single request is still
  /// available from `VideoNormalizer.progress(request.id)`.
  Stream<VideoBatchProgress> get progress => _progress.stream;

  /// Whether [cancel] was called.
  bool get isCancelled => _cancelRequested;

  /// Cancels the request that is being processed and every request after it.
  ///
  /// Completes when the batch is done. Requests that had already finished
  /// keep their results; the others end with [NormalizationCancelled].
  Future<void> cancel() async {
    if (!_cancelRequested) {
      _cancelRequested = true;
      _stopReason ??= 'batch_cancelled';
      final String? current = _currentId;
      if (current != null) {
        await _cancel(current);
      }
    }
    await _done;
  }

  Future<List<VideoBatchItem>> _run() async {
    // Let the caller subscribe to the streams before the first event.
    await Future<void>.delayed(Duration.zero);
    final List<VideoBatchItem> results = <VideoBatchItem>[];
    final int total = requests.length;
    for (int index = 0; index < total; index++) {
      final VideoNormalizationRequest request = requests[index];
      final VideoBatchItem item;
      final String? stopReason = _stopReason;
      if (stopReason != null) {
        item = VideoBatchItem(
          index: index,
          request: request,
          error: NormalizationCancelled(
            stopReason == 'batch_cancelled'
                ? 'The batch was cancelled before request ${request.id} started.'
                : 'The batch stopped after an earlier request failed; '
                      'request ${request.id} was not started.',
            platform: 'dart',
            details: <String, Object?>{
              'requestId': request.id,
              'reason': stopReason,
            },
          ),
        );
      } else {
        item = await _runOne(index, request, total);
        if (!item.isSuccess && stopOnError && !_cancelRequested) {
          _stopReason = 'batch_stopped_on_error';
        }
      }
      results.add(item);
      _items.add(item);
      _progress.add(VideoBatchProgress(total: total, finished: index + 1));
    }
    await _items.close();
    await _progress.close();
    return List<VideoBatchItem>.unmodifiable(results);
  }

  Future<VideoBatchItem> _runOne(
    int index,
    VideoNormalizationRequest request,
    int total,
  ) async {
    _currentId = request.id;
    _progress.add(
      VideoBatchProgress(total: total, finished: index, currentIndex: index),
    );
    double furthest = 0;
    final StreamSubscription<VideoProcessingProgress> subscription =
        _progressOf(request.id).listen((VideoProcessingProgress progress) {
          if (!progress.stage.isTerminal) {
            final double? fraction = progress.fraction;
            if (fraction != null && fraction > furthest) {
              furthest = fraction;
            }
            _progress.add(
              VideoBatchProgress(
                total: total,
                finished: index,
                currentIndex: index,
                current: progress,
                currentFraction: furthest,
              ),
            );
          }
        });
    try {
      final VideoNormalizationResult result = await _normalize(request);
      return VideoBatchItem(index: index, request: request, result: result);
    } on VideoNormalizationException catch (error) {
      return VideoBatchItem(index: index, request: request, error: error);
    } on Object catch (error, stackTrace) {
      // normalize() only throws the package's exceptions; anything else is
      // a programming error, kept as an item so that the batch still ends.
      return VideoBatchItem(
        index: index,
        request: request,
        error: InternalError(
          'Unexpected error in request ${request.id}: $error',
          platform: 'dart',
          details: <String, Object?>{
            'requestId': request.id,
            'stackTrace': '$stackTrace',
          },
          cause: error,
        ),
      );
    } finally {
      _currentId = null;
      await subscription.cancel();
    }
  }
}
