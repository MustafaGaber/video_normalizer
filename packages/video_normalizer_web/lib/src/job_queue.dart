import 'dart:async';
import 'dart:collection';

/// A running task that can be asked to stop.
abstract interface class Cancellable {
  /// Stops the task. Completes when it has fully stopped.
  Future<void> cancel();
}

/// Runs tasks first-in first-out, at most [maxConcurrent] at a time.
///
/// Pure Dart: what a task does is up to the caller.
class JobQueue<T> {
  /// Creates a queue that runs [maxConcurrent] tasks at once (1 or 2).
  JobQueue({int maxConcurrent = 1}) : _maxConcurrent = maxConcurrent {
    RangeError.checkValueInInterval(maxConcurrent, 1, 2, 'maxConcurrent');
  }

  int _maxConcurrent;
  final Queue<_Entry<T>> _waiting = Queue<_Entry<T>>();
  final Map<String, _Entry<T>> _running = <String, _Entry<T>>{};

  /// How many tasks may run at once.
  int get maxConcurrent => _maxConcurrent;

  set maxConcurrent(int value) {
    if (value < 1 || value > 2) {
      throw RangeError.range(value, 1, 2, 'maxConcurrent');
    }
    _maxConcurrent = value;
    _pump();
  }

  /// The number of tasks that are running.
  int get runningCount => _running.length;

  /// The number of tasks that are waiting.
  int get waitingCount => _waiting.length;

  /// Whether a task with [id] is waiting or running.
  bool contains(String id) =>
      _running.containsKey(id) || _waiting.any((_Entry<T> e) => e.id == id);

  /// Schedules [start] under [id] and completes with its result.
  ///
  /// [start] is called when a slot is free. It receives a callback through
  /// which it registers the handle that stops it. [onCancelled] builds the
  /// error a cancelled task completes with.
  Future<T> add(
    String id,
    Future<T> Function(void Function(Cancellable handle) register) start, {
    required Object Function() onCancelled,
  }) {
    if (contains(id)) {
      throw StateError('A job with the id "$id" is already scheduled.');
    }
    final _Entry<T> entry = _Entry<T>(id, start, onCancelled);
    _waiting.add(entry);
    _pump();
    return entry.completer.future;
  }

  /// Cancels the waiting or running task [id].
  ///
  /// Completes once the task has stopped. Returns false when there is none.
  Future<bool> cancel(String id) async {
    for (final _Entry<T> entry in _waiting) {
      if (entry.id == id) {
        _waiting.remove(entry);
        entry.completer.completeError(entry.onCancelled(), StackTrace.current);
        return true;
      }
    }
    final _Entry<T>? entry = _running[id];
    if (entry == null) {
      return false;
    }
    entry.cancelled = true;
    await entry.handle?.cancel();
    await entry.finished.future;
    return true;
  }

  void _pump() {
    while (_running.length < _maxConcurrent && _waiting.isNotEmpty) {
      final _Entry<T> entry = _waiting.removeFirst();
      _running[entry.id] = entry;
      unawaited(_run(entry));
    }
  }

  Future<void> _run(_Entry<T> entry) async {
    try {
      final T result = await entry.start((Cancellable handle) {
        entry.handle = handle;
        if (entry.cancelled) {
          // cancel() arrived before the task had a handle to stop it with.
          unawaited(handle.cancel());
        }
      });
      if (entry.cancelled) {
        entry.completer.completeError(entry.onCancelled(), StackTrace.current);
      } else {
        entry.completer.complete(result);
      }
    } on Object catch (error, stackTrace) {
      entry.completer.completeError(
        entry.cancelled ? entry.onCancelled() : error,
        stackTrace,
      );
    } finally {
      _running.remove(entry.id);
      entry.finished.complete();
      _pump();
    }
  }
}

class _Entry<T> {
  _Entry(this.id, this.start, this.onCancelled);

  final String id;
  final Future<T> Function(void Function(Cancellable handle) register) start;
  final Object Function() onCancelled;
  final Completer<T> completer = Completer<T>();
  final Completer<void> finished = Completer<void>();
  Cancellable? handle;
  bool cancelled = false;
}
