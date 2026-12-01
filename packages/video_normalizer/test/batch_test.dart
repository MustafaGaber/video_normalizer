import 'package:flutter_test/flutter_test.dart';
import 'package:video_normalizer/video_normalizer.dart';
import 'package:video_normalizer_platform_interface/video_normalizer_platform_interface.dart'
    show EngineJob;

import 'support/fake_platform.dart';
import 'support/info.dart';

// The batch queue against FakePlatform: order, one request at a time, what a
// failure and a cancellation do, and the progress of the batch as a whole.

void main() {
  late FakePlatform platform;
  late VideoNormalizer normalizer;

  DateTime Function() steppingClock() {
    DateTime now = DateTime.utc(2026, 12, 1, 12);
    return () {
      now = now.add(const Duration(seconds: 1));
      return now;
    };
  }

  setUp(() {
    platform = FakePlatform();
    normalizer = VideoNormalizer.withPlatform(platform, clock: steppingClock());
  });

  tearDown(() => platform.dispose());

  VideoNormalizationRequest request(String id, {int? targetSizeBytes}) =>
      VideoNormalizationRequest(
        id: id,
        input: VideoInput.file('/videos/$id.mov'),
        targetSizeBytes: targetSizeBytes,
      );

  List<String> startedJobs() =>
      platform.jobs.map((EngineJob job) => job.requestId).toList();

  test('requests run in order, one at a time', () async {
    platform.autoCompleteJobs = false;
    final VideoNormalizationBatch batch = normalizer.normalizeAll(
      <VideoNormalizationRequest>[request('a'), request('b'), request('c')],
    );
    final List<int> finished = <int>[];
    batch.items.listen((VideoBatchItem item) => finished.add(item.index));
    await pumpEventQueue();

    // Only the first source has been looked at, and only its job runs.
    expect(platform.inspectCalls, 1);
    expect(startedJobs(), <String>['a']);
    expect(normalizer.activeRequestIds, <String>['a']);

    platform.completeJob('a');
    await pumpEventQueue();
    expect(finished, <int>[0]);
    expect(platform.inspectCalls, 2);
    expect(startedJobs(), <String>['a', 'b']);

    platform.completeJob('b');
    await pumpEventQueue();
    platform.completeJob('c');
    final List<VideoBatchItem> items = await batch.done;

    expect(items.map((VideoBatchItem i) => i.request.id), <String>[
      'a',
      'b',
      'c',
    ]);
    expect(items.every((VideoBatchItem i) => i.isSuccess), isTrue);
    expect(
      items.every(
        (VideoBatchItem i) =>
            i.result!.action == VideoNormalizationAction.transcoded,
      ),
      isTrue,
    );
    expect(finished, <int>[0, 1, 2]);
    expect(normalizer.activeRequestIds, isEmpty);
  });

  test(
    'a batch is sequential even when two jobs may run at the same time',
    () async {
      platform.autoCompleteJobs = false;
      await normalizer.setMaxConcurrentJobs(2);
      final VideoNormalizationBatch batch = normalizer.normalizeAll(
        <VideoNormalizationRequest>[request('a'), request('b')],
      );
      await pumpEventQueue();
      expect(startedJobs(), <String>['a']);
      platform.completeJob('a');
      await pumpEventQueue();
      expect(startedJobs(), <String>['a', 'b']);
      platform.completeJob('b');
      await batch.done;
    },
  );

  test('a failing request does not stop the batch', () async {
    final VideoNormalizationBatch batch = normalizer.normalizeAll(
      <VideoNormalizationRequest>[
        request('a'),
        request('b', targetSizeBytes: 1),
        request('c'),
      ],
    );
    final List<VideoBatchItem> items = await batch.done;

    expect(items[0].isSuccess, isTrue);
    expect(items[1].isSuccess, isFalse);
    expect(items[1].error, isA<TargetSizeUnreachable>());
    expect(items[1].wasCancelled, isFalse);
    expect(items[1].result, isNull);
    expect(items[2].isSuccess, isTrue);
    expect(startedJobs(), <String>['a', 'c']);
  });

  test('stopOnError ends the batch at the first failure', () async {
    final VideoNormalizationBatch batch = normalizer.normalizeAll(
      <VideoNormalizationRequest>[
        request('a'),
        request('b', targetSizeBytes: 1),
        request('c'),
        request('d'),
      ],
      stopOnError: true,
    );
    final List<VideoBatchItem> items = await batch.done;

    expect(items, hasLength(4));
    expect(items[0].isSuccess, isTrue);
    expect(items[1].error, isA<TargetSizeUnreachable>());
    for (final VideoBatchItem item in items.skip(2)) {
      expect(item.error, isA<NormalizationCancelled>());
      expect(item.wasCancelled, isTrue);
      expect(item.error!.details?['reason'], 'batch_stopped_on_error');
    }
    // The requests after the failure were never analyzed or run.
    expect(platform.inspectCalls, 2);
    expect(startedJobs(), <String>['a']);
    expect(batch.isCancelled, isFalse);
  });

  test('cancel() stops the running request and skips the rest', () async {
    platform.autoCompleteJobs = false;
    final VideoNormalizationBatch batch = normalizer.normalizeAll(
      <VideoNormalizationRequest>[request('a'), request('b'), request('c')],
    );
    await pumpEventQueue();
    platform.completeJob('a');
    await pumpEventQueue();
    expect(startedJobs(), <String>['a', 'b']);

    await batch.cancel();
    final List<VideoBatchItem> items = await batch.done;

    expect(batch.isCancelled, isTrue);
    expect(platform.cancelRequests, <String>['b']);
    expect(items[0].isSuccess, isTrue, reason: 'finished work is kept');
    expect(items[1].error, isA<NormalizationCancelled>());
    expect(items[2].error, isA<NormalizationCancelled>());
    expect(items[2].error!.details?['reason'], 'batch_cancelled');
    expect(startedJobs(), <String>['a', 'b'], reason: 'c never started');
    expect(platform.inspectCalls, 2);
    expect(normalizer.activeRequestIds, isEmpty);

    // Cancelling again is harmless.
    await batch.cancel();
  });

  test('cancel() before anything started cancels everything', () async {
    final VideoNormalizationBatch batch = normalizer.normalizeAll(
      <VideoNormalizationRequest>[request('a'), request('b')],
    );
    await batch.cancel();
    final List<VideoBatchItem> items = await batch.done;
    expect(items.every((VideoBatchItem i) => i.wasCancelled), isTrue);
    expect(platform.inspectCalls, 0);
    expect(platform.jobs, isEmpty);
  });

  test(
    'progress counts finished requests and follows the current one',
    () async {
      platform.autoCompleteJobs = false;
      final VideoNormalizationBatch batch = normalizer.normalizeAll(
        <VideoNormalizationRequest>[request('a'), request('b')],
      );
      final List<VideoBatchProgress> progress = <VideoBatchProgress>[];
      batch.progress.listen(progress.add);
      await pumpEventQueue();

      platform.emit('a', VideoProcessingStage.transcoding, 0.5);
      await pumpEventQueue();
      expect(progress.last.total, 2);
      expect(progress.last.finished, 0);
      expect(progress.last.currentIndex, 0);
      expect(progress.last.current!.stage, VideoProcessingStage.transcoding);
      expect(progress.last.fraction, closeTo(0.25, 1e-9));
      expect(progress.last.isDone, isFalse);

      platform.completeJob('a');
      await pumpEventQueue();
      platform.emit('b', VideoProcessingStage.transcoding, 0.5);
      await pumpEventQueue();
      expect(progress.last.finished, 1);
      expect(progress.last.currentIndex, 1);
      expect(progress.last.fraction, closeTo(0.75, 1e-9));

      platform.completeJob('b');
      await batch.done;
      await pumpEventQueue();
      expect(progress.last.finished, 2);
      expect(progress.last.isDone, isTrue);
      expect(progress.last.fraction, 1.0);
      expect(progress.last.currentIndex, isNull);

      // The fraction of the batch never goes backwards.
      double previous = 0;
      for (final VideoBatchProgress p in progress) {
        expect(p.fraction, greaterThanOrEqualTo(previous));
        expect(p.fraction, inInclusiveRange(0.0, 1.0));
        previous = p.fraction;
      }
    },
  );

  test(
    'a stage without a fraction does not move the batch backwards',
    () async {
      platform.autoCompleteJobs = false;
      final VideoNormalizationBatch batch = normalizer.normalizeAll(
        <VideoNormalizationRequest>[request('a'), request('b')],
      );
      final List<VideoBatchProgress> progress = <VideoBatchProgress>[];
      batch.progress.listen(progress.add);
      await pumpEventQueue();

      platform.emit('a', VideoProcessingStage.transcoding, 0.9);
      await pumpEventQueue();
      expect(progress.last.fraction, closeTo(0.45, 1e-9));
      // Finalizing reports nothing at first, then counts from zero again.
      platform.emit('a', VideoProcessingStage.finalizing);
      await pumpEventQueue();
      expect(progress.last.current!.stage, VideoProcessingStage.finalizing);
      expect(progress.last.current!.fraction, isNull);
      expect(progress.last.currentFraction, closeTo(0.9, 1e-9));
      expect(progress.last.fraction, closeTo(0.45, 1e-9));
      platform.emit('a', VideoProcessingStage.finalizing, 0.2);
      platform.emit('a', VideoProcessingStage.validating);
      await pumpEventQueue();
      expect(progress.last.fraction, closeTo(0.45, 1e-9));

      platform.completeJob('a');
      await pumpEventQueue();
      // The next request starts from its own zero, half-way through the batch.
      expect(progress.last.currentFraction, 0);
      expect(progress.last.fraction, closeTo(0.5, 1e-9));
      platform.completeJob('b');
      await batch.done;

      double previous = 0;
      for (final VideoBatchProgress p in progress) {
        expect(p.fraction, greaterThanOrEqualTo(previous));
        previous = p.fraction;
      }
    },
  );

  test('skipped sources are successes', () async {
    platform.info = makeInfo();
    final List<VideoBatchItem> items = await normalizer.normalizeAll(
      <VideoNormalizationRequest>[request('a'), request('b')],
    ).done;
    expect(
      items.map((VideoBatchItem i) => i.result!.action),
      everyElement(VideoNormalizationAction.skipped),
    );
    expect(platform.jobs, isEmpty);
  });

  test('an empty batch is done at once and closes its streams', () async {
    final VideoNormalizationBatch batch = normalizer.normalizeAll(
      const <VideoNormalizationRequest>[],
    );
    final Future<List<VideoBatchItem>> allItems = batch.items.toList();
    final Future<List<VideoBatchProgress>> allProgress = batch.progress
        .toList();
    expect(await batch.done, isEmpty);
    expect(await allItems, isEmpty);
    expect(await allProgress, isEmpty);
    expect(
      const VideoBatchProgress(total: 0, finished: 0).fraction,
      1.0,
      reason: 'nothing to do is all done',
    );
  });

  test('two requests with the same id are refused', () {
    expect(
      () => normalizer.normalizeAll(<VideoNormalizationRequest>[
        request('same'),
        request('same'),
      ]),
      throwsArgumentError,
    );
    expect(platform.inspectCalls, 0);
  });

  test('the request list of a batch cannot be changed afterwards', () async {
    final List<VideoNormalizationRequest> list = <VideoNormalizationRequest>[
      request('a'),
    ];
    final VideoNormalizationBatch batch = normalizer.normalizeAll(list);
    list.add(request('b'));
    expect(batch.requests, hasLength(1));
    expect(() => batch.requests.add(request('c')), throwsUnsupportedError);
    expect(await batch.done, hasLength(1));
  });

  test('items describe themselves', () async {
    final List<VideoBatchItem> items = await normalizer.normalizeAll(
      <VideoNormalizationRequest>[
        request('a'),
        request('b', targetSizeBytes: 1),
      ],
    ).done;
    expect('${items[0]}', 'VideoBatchItem(0, transcoded)');
    expect('${items[1]}', 'VideoBatchItem(1, target_size_unreachable)');
    expect(
      '${const VideoBatchProgress(total: 3, finished: 1)}',
      'VideoBatchProgress(1 of 3)',
    );
  });
}
