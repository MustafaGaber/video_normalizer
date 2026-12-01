import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_normalizer_web/src/job_queue.dart';

class _Task implements Cancellable {
  final Completer<String> completer = Completer<String>();
  bool started = false;
  bool cancelCalled = false;

  Future<String> start(void Function(Cancellable) register) {
    started = true;
    register(this);
    return completer.future;
  }

  @override
  Future<void> cancel() async {
    cancelCalled = true;
    if (!completer.isCompleted) {
      completer.completeError(StateError('stopped'));
    }
  }
}

class _Cancelled implements Exception {}

void main() {
  Future<String> add(JobQueue<String> queue, String id, _Task task) =>
      queue.add(id, task.start, onCancelled: _Cancelled.new);

  test('with one slot, tasks run first-in first-out', () async {
    final JobQueue<String> queue = JobQueue<String>();
    final _Task a = _Task();
    final _Task b = _Task();
    final _Task c = _Task();
    final Future<String> fa = add(queue, 'a', a);
    final Future<String> fb = add(queue, 'b', b);
    final Future<String> fc = add(queue, 'c', c);

    expect(a.started, isTrue);
    expect(b.started, isFalse);
    expect(queue.runningCount, 1);
    expect(queue.waitingCount, 2);

    a.completer.complete('A');
    expect(await fa, 'A');
    await pumpEventQueue();
    expect(b.started, isTrue);
    expect(c.started, isFalse);

    b.completer.complete('B');
    c.completer.complete('C');
    expect(await fb, 'B');
    expect(await fc, 'C');
    expect(queue.runningCount, 0);
  });

  test('two slots run two tasks at once', () async {
    final JobQueue<String> queue = JobQueue<String>(maxConcurrent: 2);
    final _Task a = _Task();
    final _Task b = _Task();
    final _Task c = _Task();
    final List<Future<String>> all = <Future<String>>[
      add(queue, 'a', a),
      add(queue, 'b', b),
      add(queue, 'c', c),
    ];
    expect(a.started && b.started, isTrue);
    expect(c.started, isFalse);
    a.completer.complete('A');
    b.completer.complete('B');
    c.completer.complete('C');
    expect(await Future.wait(all), <String>['A', 'B', 'C']);
  });

  test('raising the limit starts waiting tasks', () async {
    final JobQueue<String> queue = JobQueue<String>();
    final _Task a = _Task();
    final _Task b = _Task();
    final Future<String> fa = add(queue, 'a', a);
    final Future<String> fb = add(queue, 'b', b);
    expect(b.started, isFalse);
    queue.maxConcurrent = 2;
    expect(b.started, isTrue);
    expect(() => queue.maxConcurrent = 3, throwsRangeError);
    expect(() => queue.maxConcurrent = 0, throwsRangeError);
    a.completer.complete('A');
    b.completer.complete('B');
    await Future.wait(<Future<String>>[fa, fb]);
  });

  test('a waiting task is cancelled without ever starting', () async {
    final JobQueue<String> queue = JobQueue<String>();
    final _Task a = _Task();
    final _Task b = _Task();
    final Future<String> fa = add(queue, 'a', a);
    final Future<String> fb = add(queue, 'b', b);
    unawaited(expectLater(fb, throwsA(isA<_Cancelled>())));

    expect(await queue.cancel('b'), isTrue);
    expect(b.started, isFalse);
    expect(queue.contains('b'), isFalse);
    a.completer.complete('A');
    expect(await fa, 'A');
  });

  test('a running task is stopped and reports the cancellation', () async {
    final JobQueue<String> queue = JobQueue<String>();
    final _Task a = _Task();
    final _Task b = _Task();
    final Future<String> fa = add(queue, 'a', a);
    final Future<String> fb = add(queue, 'b', b);
    unawaited(expectLater(fa, throwsA(isA<_Cancelled>())));

    expect(await queue.cancel('a'), isTrue);
    expect(a.cancelCalled, isTrue);
    expect(queue.contains('a'), isFalse);
    // The slot is free again.
    expect(b.started, isTrue);
    b.completer.complete('B');
    expect(await fb, 'B');
  });

  test('a result that arrives after cancel() is not delivered', () async {
    final JobQueue<String> queue = JobQueue<String>();
    final Completer<String> completer = Completer<String>();
    final Future<String> result = queue.add(
      'a',
      (void Function(Cancellable) register) => completer.future,
      onCancelled: _Cancelled.new,
    );
    unawaited(expectLater(result, throwsA(isA<_Cancelled>())));
    final Future<bool> cancelling = queue.cancel('a');
    completer.complete('too late');
    expect(await cancelling, isTrue);
  });

  test('a failing task frees its slot and reports its own error', () async {
    final JobQueue<String> queue = JobQueue<String>();
    final _Task a = _Task();
    final _Task b = _Task();
    final Future<String> fa = add(queue, 'a', a);
    final Future<String> fb = add(queue, 'b', b);
    unawaited(expectLater(fa, throwsA(isA<FormatException>())));
    a.completer.completeError(const FormatException('bad'));
    await pumpEventQueue();
    expect(b.started, isTrue);
    b.completer.complete('B');
    expect(await fb, 'B');
  });

  test('unknown ids and duplicate ids', () async {
    final JobQueue<String> queue = JobQueue<String>();
    expect(await queue.cancel('nobody'), isFalse);
    final _Task a = _Task();
    final Future<String> fa = add(queue, 'a', a);
    expect(() => add(queue, 'a', _Task()), throwsStateError);
    a.completer.complete('A');
    await fa;
    expect(() => JobQueue<String>(maxConcurrent: 3), throwsRangeError);
  });
}
