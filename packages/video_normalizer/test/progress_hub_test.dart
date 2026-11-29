import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_normalizer/src/progress_hub.dart';
import 'package:video_normalizer_platform_interface/video_normalizer_platform_interface.dart';

void main() {
  final DateTime start = DateTime.utc(2026, 11, 29, 12);

  /// Runs [body] with a hub whose clock is the fake clock of [FakeAsync].
  void withHub(void Function(FakeAsync async, ProgressHub hub) body) {
    fakeAsync((FakeAsync async) {
      final ProgressHub hub = ProgressHub(
        clock: () => async.getClock(start).now(),
      );
      body(async, hub);
    });
  }

  List<VideoProcessingProgress> record(ProgressHub hub, String id) {
    final List<VideoProcessingProgress> events = <VideoProcessingProgress>[];
    hub.stream(id).listen(events.add);
    return events;
  }

  group('isolation between request ids', () {
    test('an update is delivered only on the stream of its own id', () {
      withHub((FakeAsync async, ProgressHub hub) {
        final List<VideoProcessingProgress> a = record(hub, 'a');
        final List<VideoProcessingProgress> b = record(hub, 'b');
        hub
          ..begin('a')
          ..begin('b');

        for (int i = 0; i < 10; i++) {
          hub.report('a', VideoProcessingStage.transcoding, fraction: i / 10);
          async.elapse(const Duration(milliseconds: 300));
          hub.report(
            'b',
            VideoProcessingStage.remuxing,
            fraction: (9 - i) / 10,
          );
          async.elapse(const Duration(milliseconds: 300));
        }

        expect(a, hasLength(10));
        expect(b, hasLength(10));
        expect(
          a.every((VideoProcessingProgress p) => p.requestId == 'a'),
          isTrue,
        );
        expect(
          b.every((VideoProcessingProgress p) => p.requestId == 'b'),
          isTrue,
        );
        expect(
          a.every(
            (VideoProcessingProgress p) =>
                p.stage == VideoProcessingStage.transcoding,
          ),
          isTrue,
        );
        expect(
          b.every(
            (VideoProcessingProgress p) =>
                p.stage == VideoProcessingStage.remuxing,
          ),
          isTrue,
        );
        expect(a.map((VideoProcessingProgress p) => p.fraction), <double>[
          for (int i = 0; i < 10; i++) i / 10,
        ]);
        expect(b.map((VideoProcessingProgress p) => p.fraction), <double>[
          for (int i = 0; i < 10; i++) (9 - i) / 10,
        ]);
      });
    });

    test('finishing one request does not touch another', () {
      withHub((FakeAsync async, ProgressHub hub) {
        final List<VideoProcessingProgress> a = record(hub, 'a');
        final List<VideoProcessingProgress> b = record(hub, 'b');
        hub
          ..begin('a')
          ..begin('b')
          ..report('a', VideoProcessingStage.failed);
        async.flushMicrotasks();
        expect(hub.isActive('a'), isFalse);
        expect(hub.isActive('b'), isTrue);

        async.elapse(const Duration(seconds: 1));
        hub.report('b', VideoProcessingStage.transcoding, fraction: 0.5);
        async.flushMicrotasks();
        expect(a.single.stage, VideoProcessingStage.failed);
        expect(b.single.fraction, 0.5);
      });
    });

    test(
      'throttling state is per id: a busy request does not delay a quiet one',
      () {
        withHub((FakeAsync async, ProgressHub hub) {
          final List<VideoProcessingProgress> quiet = record(hub, 'quiet');
          record(hub, 'busy');
          hub
            ..begin('busy')
            ..begin('quiet');
          for (int i = 0; i < 50; i++) {
            hub.report(
              'busy',
              VideoProcessingStage.transcoding,
              fraction: i / 100,
            );
          }
          hub.report('quiet', VideoProcessingStage.analyzing);
          async.flushMicrotasks();
          expect(quiet.single.stage, VideoProcessingStage.analyzing);
        });
      },
    );
  });

  group('rate limiting', () {
    test('at most four events per second are delivered', () {
      withHub((FakeAsync async, ProgressHub hub) {
        final List<VideoProcessingProgress> events = record(hub, 'r');
        hub.begin('r');
        // 100 updates per second for three seconds.
        for (int i = 0; i < 300; i++) {
          hub.report('r', VideoProcessingStage.transcoding, fraction: i / 300);
          async.elapse(const Duration(milliseconds: 10));
        }
        async.elapse(const Duration(seconds: 1));

        expect(
          events.length,
          lessThanOrEqualTo(3 * ProgressHub.maxEventsPerSecond + 1),
        );
        expect(
          events.length,
          greaterThanOrEqualTo(3 * ProgressHub.maxEventsPerSecond - 1),
        );
        // No two deliveries are closer than the minimum interval.
        for (int i = 1; i < events.length; i++) {
          expect(
            events[i].elapsed - events[i - 1].elapsed,
            greaterThanOrEqualTo(
              ProgressHub.minInterval - const Duration(milliseconds: 10),
            ),
          );
        }
      });
    });

    test(
      'coalescing keeps the newest update, so the last value is not lost',
      () {
        withHub((FakeAsync async, ProgressHub hub) {
          final List<VideoProcessingProgress> events = record(hub, 'r');
          hub.begin('r');
          hub.report('r', VideoProcessingStage.transcoding, fraction: 0.10);
          hub.report('r', VideoProcessingStage.transcoding, fraction: 0.20);
          hub.report('r', VideoProcessingStage.transcoding, fraction: 0.30);
          async.flushMicrotasks();
          expect(
            events.map((VideoProcessingProgress p) => p.fraction),
            <double>[0.10],
          );

          async.elapse(ProgressHub.minInterval);
          expect(
            events.map((VideoProcessingProgress p) => p.fraction),
            <double>[0.10, 0.30],
          );
        });
      },
    );

    test('fractions are delivered in the order they were reported', () {
      withHub((FakeAsync async, ProgressHub hub) {
        final List<VideoProcessingProgress> events = record(hub, 'r');
        hub.begin('r');
        for (int i = 0; i <= 100; i++) {
          hub.report('r', VideoProcessingStage.transcoding, fraction: i / 100);
          async.elapse(const Duration(milliseconds: 37));
        }
        async.elapse(const Duration(seconds: 1));
        final List<double> fractions = events
            .map((VideoProcessingProgress p) => p.fraction!)
            .toList();
        expect(fractions, orderedEquals(<double>[...fractions]..sort()));
        expect(fractions.last, 1.0);
      });
    });

    test(
      'a terminal event is delivered immediately and replaces a pending update',
      () {
        withHub((FakeAsync async, ProgressHub hub) {
          final List<VideoProcessingProgress> events = record(hub, 'r');
          bool closed = false;
          hub.stream('r').listen(null, onDone: () => closed = true);
          hub.begin('r');
          hub.report('r', VideoProcessingStage.transcoding, fraction: 0.5);
          hub.report(
            'r',
            VideoProcessingStage.transcoding,
            fraction: 0.6,
          ); // pending
          hub.report('r', VideoProcessingStage.completed, fraction: 1);
          async.flushMicrotasks();

          expect(
            events.map((VideoProcessingProgress p) => p.stage),
            <VideoProcessingStage>[
              VideoProcessingStage.transcoding,
              VideoProcessingStage.completed,
            ],
          );
          expect(closed, isTrue);

          // The cancelled pending update must not arrive later.
          async.elapse(const Duration(seconds: 2));
          expect(events, hasLength(2));
          expect(hub.openChannelCount, 0);
        });
      },
    );
  });

  group('life cycle', () {
    test('a stream may be listened to before the request begins', () {
      withHub((FakeAsync async, ProgressHub hub) {
        final List<VideoProcessingProgress> events = record(hub, 'early');
        hub.report(
          'early',
          VideoProcessingStage.analyzing,
        ); // not begun: ignored
        async.flushMicrotasks();
        expect(events, isEmpty);

        hub.begin('early');
        hub.report('early', VideoProcessingStage.initializing);
        async.flushMicrotasks();
        expect(events.single.stage, VideoProcessingStage.initializing);
      });
    });

    test('updates after the terminal event are ignored', () {
      withHub((FakeAsync async, ProgressHub hub) {
        final List<VideoProcessingProgress> events = record(hub, 'r');
        hub
          ..begin('r')
          ..report('r', VideoProcessingStage.cancelled);
        async.elapse(const Duration(seconds: 1));
        expect(
          () =>
              hub.report('r', VideoProcessingStage.transcoding, fraction: 0.9),
          returnsNormally,
        );
        async.flushMicrotasks();
        expect(events.single.stage, VideoProcessingStage.cancelled);
      });
    });

    test('updates for unknown ids are ignored', () {
      withHub((FakeAsync async, ProgressHub hub) {
        expect(
          () => hub.report('nobody', VideoProcessingStage.transcoding),
          returnsNormally,
        );
        expect(hub.openChannelCount, 0);
      });
    });

    test('a stream that was requested but never used is forgotten when its listener leaves', () {
      withHub((FakeAsync async, ProgressHub hub) {
        hub.stream('abandoned').listen((_) {}).cancel();
        async.flushMicrotasks();
        expect(hub.openChannelCount, 0);
      });
    });

    test('an id can be reused after its request finished', () {
      withHub((FakeAsync async, ProgressHub hub) {
        final List<VideoProcessingProgress> first = record(hub, 'again');
        hub
          ..begin('again')
          ..report('again', VideoProcessingStage.completed);
        async.flushMicrotasks();

        final List<VideoProcessingProgress> second = record(hub, 'again');
        hub
          ..begin('again')
          ..report('again', VideoProcessingStage.analyzing);
        async.flushMicrotasks();
        expect(first.single.stage, VideoProcessingStage.completed);
        expect(second.single.stage, VideoProcessingStage.analyzing);
      });
    });

    test('several listeners receive the same events', () {
      withHub((FakeAsync async, ProgressHub hub) {
        final List<VideoProcessingProgress> one = record(hub, 'r');
        final List<VideoProcessingProgress> two = record(hub, 'r');
        hub
          ..begin('r')
          ..report('r', VideoProcessingStage.analyzing);
        async.flushMicrotasks();
        expect(one, hasLength(1));
        expect(two, hasLength(1));
      });
    });
  });

  group('elapsed and estimated remaining time', () {
    test('elapsed is measured from begin', () {
      withHub((FakeAsync async, ProgressHub hub) {
        final List<VideoProcessingProgress> events = record(hub, 'r');
        hub.begin('r');
        async.elapse(const Duration(seconds: 2));
        hub.report('r', VideoProcessingStage.analyzing);
        async.flushMicrotasks();
        expect(events.single.elapsed, const Duration(seconds: 2));
      });
    });

    test('no estimate without a fraction: time alone is never used', () {
      withHub((FakeAsync async, ProgressHub hub) {
        final List<VideoProcessingProgress> events = record(hub, 'r');
        hub.begin('r');
        for (int i = 0; i < 10; i++) {
          async.elapse(const Duration(seconds: 2));
          hub.report('r', VideoProcessingStage.transcoding);
        }
        async.flushMicrotasks();
        expect(events, isNotEmpty);
        expect(
          events.every((VideoProcessingProgress p) => p.fraction == null),
          isTrue,
        );
        expect(
          events.every(
            (VideoProcessingProgress p) => p.estimatedRemaining == null,
          ),
          isTrue,
        );
      });
    });

    test('no estimate before 10 % is done', () {
      withHub((FakeAsync async, ProgressHub hub) {
        final List<VideoProcessingProgress> events = record(hub, 'r');
        hub
          ..begin('r')
          ..report('r', VideoProcessingStage.transcoding, fraction: 0);
        async.elapse(const Duration(seconds: 10));
        hub.report('r', VideoProcessingStage.transcoding, fraction: 0.09);
        async.flushMicrotasks();
        expect(events.last.estimatedRemaining, isNull);
      });
    });

    test('no estimate before 3 s have passed in the stage', () {
      withHub((FakeAsync async, ProgressHub hub) {
        final List<VideoProcessingProgress> events = record(hub, 'r');
        hub
          ..begin('r')
          ..report('r', VideoProcessingStage.transcoding, fraction: 0);
        async.elapse(const Duration(milliseconds: 2900));
        hub.report('r', VideoProcessingStage.transcoding, fraction: 0.5);
        async.flushMicrotasks();
        expect(events.last.estimatedRemaining, isNull);
      });
    });

    test('the estimate is the measured throughput applied to what is left', () {
      withHub((FakeAsync async, ProgressHub hub) {
        final List<VideoProcessingProgress> events = record(hub, 'r');
        hub
          ..begin('r')
          ..report('r', VideoProcessingStage.transcoding, fraction: 0);
        async.elapse(const Duration(seconds: 10));
        // 25 % in 10 s -> the remaining 75 % take 30 s.
        hub.report('r', VideoProcessingStage.transcoding, fraction: 0.25);
        async.flushMicrotasks();
        expect(events.last.estimatedRemaining, const Duration(seconds: 30));

        async.elapse(const Duration(seconds: 10));
        // 50 % in 20 s -> 20 s left.
        hub.report('r', VideoProcessingStage.transcoding, fraction: 0.5);
        async.flushMicrotasks();
        expect(events.last.estimatedRemaining, const Duration(seconds: 20));
      });
    });

    test('time spent in earlier stages does not distort the estimate', () {
      withHub((FakeAsync async, ProgressHub hub) {
        final List<VideoProcessingProgress> events = record(hub, 'r');
        hub
          ..begin('r')
          ..report('r', VideoProcessingStage.initializing);
        async.elapse(const Duration(minutes: 5)); // waiting in the queue
        hub.report('r', VideoProcessingStage.transcoding, fraction: 0);
        async.elapse(const Duration(seconds: 4));
        hub.report('r', VideoProcessingStage.transcoding, fraction: 0.5);
        async.flushMicrotasks();
        expect(events.last.estimatedRemaining, const Duration(seconds: 4));
        expect(events.last.elapsed, const Duration(minutes: 5, seconds: 4));
      });
    });

    test('throughput is measured from the first fraction, not from zero', () {
      withHub((FakeAsync async, ProgressHub hub) {
        final List<VideoProcessingProgress> events = record(hub, 'r');
        hub
          ..begin('r')
          ..report('r', VideoProcessingStage.transcoding); // no fraction yet
        async.elapse(const Duration(seconds: 30));
        hub.report(
          'r',
          VideoProcessingStage.transcoding,
          fraction: 0.2,
        ); // baseline
        async.elapse(const Duration(seconds: 10));
        // 20 % more in 10 s -> the remaining 60 % take 30 s.
        hub.report('r', VideoProcessingStage.transcoding, fraction: 0.4);
        async.flushMicrotasks();
        expect(events.last.estimatedRemaining, const Duration(seconds: 30));
      });
    });

    test('a finished stage has nothing remaining', () {
      withHub((FakeAsync async, ProgressHub hub) {
        final List<VideoProcessingProgress> events = record(hub, 'r');
        hub
          ..begin('r')
          ..report('r', VideoProcessingStage.transcoding, fraction: 0);
        async.elapse(const Duration(seconds: 8));
        hub.report('r', VideoProcessingStage.transcoding, fraction: 1);
        async.flushMicrotasks();
        expect(events.last.estimatedRemaining, Duration.zero);
      });
    });
  });
}
