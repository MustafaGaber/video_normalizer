import 'dart:async';

import 'package:video_normalizer_platform_interface/video_normalizer_platform_interface.dart';

/// The Dart-side state of one active request.
///
/// A task is created when `normalize()` is called and removed when its
/// future completes. Its life cycle is:
///
/// ```
/// running ──► (cancel requested) ──► finished
///    └──────────────────────────────► finished
/// ```
///
/// Cancellation is cooperative on the Dart side: [throwIfCancelled] is called
/// between the pipeline's stages. Once the native job has started, the
/// platform is asked to stop it, and the task finishes when the platform has
/// confirmed that it stopped and cleaned up.
class NormalizationTask {
  /// Creates the task of [request].
  NormalizationTask(this.request);

  /// The request this task carries out.
  final VideoNormalizationRequest request;

  final Completer<void> _finished = Completer<void>();

  /// Whether `cancel()` was called for this task.
  bool cancelRequested = false;

  /// Whether the request's timeout elapsed.
  bool timedOut = false;

  /// Whether the job has been handed to the platform engine.
  bool engineJobStarted = false;

  /// Completes when the request's `normalize()` future has settled and all
  /// clean-up is done.
  Future<void> get finished => _finished.future;

  /// Whether the task has finished.
  bool get isFinished => _finished.isCompleted;

  /// Throws [NormalizationCancelled] when cancellation was requested.
  void throwIfCancelled() {
    if (cancelRequested) {
      throw NormalizationCancelled(
        'Request ${request.id} was cancelled.',
        platform: 'dart',
        details: <String, Object?>{'requestId': request.id},
      );
    }
  }

  void _finish() {
    if (!_finished.isCompleted) {
      _finished.complete();
    }
  }
}

/// The set of active requests of one isolate, keyed by request id.
///
/// Native job state lives in a process-wide registry on each platform; this
/// class only tracks what the Dart side needs: which ids are active, whether
/// cancellation was requested, and when a request has fully settled.
class TaskRegistry {
  final Map<String, NormalizationTask> _tasks = <String, NormalizationTask>{};

  /// The ids of all active requests.
  List<String> get activeIds => List<String>.unmodifiable(_tasks.keys);

  /// The active task of [requestId], or null.
  NormalizationTask? operator [](String requestId) => _tasks[requestId];

  /// Registers a task for [request].
  ///
  /// Throws a [StateError] when a request with the same id is still active,
  /// because progress and cancellation are addressed by id.
  NormalizationTask register(VideoNormalizationRequest request) {
    if (_tasks.containsKey(request.id)) {
      throw StateError(
        'A request with id "${request.id}" is already active. '
        'Request ids must be unique among active requests.',
      );
    }
    final NormalizationTask task = NormalizationTask(request);
    _tasks[request.id] = task;
    return task;
  }

  /// Marks [task] as finished and forgets it.
  void complete(NormalizationTask task) {
    if (identical(_tasks[task.request.id], task)) {
      _tasks.remove(task.request.id);
    }
    task._finish();
  }
}
