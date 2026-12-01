import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_normalizer/video_normalizer.dart';
import 'package:video_normalizer_platform_interface/video_normalizer_platform_interface.dart'
    show EngineJob;

import 'support/fake_platform.dart';
import 'support/info.dart';

// These tests run against FakePlatform. They prove the Dart logic: pipeline
// order, decisions, the cancellation state machine, progress routing and
// error handling. They do not prove anything about native transcoding.

void main() {
  late FakePlatform platform;
  late VideoNormalizer normalizer;

  /// A clock that jumps one second on every reading, so that no two progress
  /// events fall into the same rate-limiting slot and every stage is visible.
  DateTime Function() steppingClock() {
    DateTime now = DateTime.utc(2026, 11, 29, 12);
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

  VideoNormalizationRequest request({
    String? id,
    VideoInput input = const VideoInput.file('/videos/lesson.mov'),
    VideoPreset preset = VideoPreset.compatibility,
    VideoNormalizationConfiguration? configuration,
    SkipPolicy skipPolicy = SkipPolicy.skipWhenCompliant,
    MetadataPolicy metadataPolicy = MetadataPolicy.stripLocation,
    int? targetSizeBytes,
    String? destination,
    Duration? timeout,
  }) => VideoNormalizationRequest(
    id: id,
    input: input,
    preset: preset,
    configuration: configuration,
    skipPolicy: skipPolicy,
    metadataPolicy: metadataPolicy,
    targetSizeBytes: targetSizeBytes,
    destination: destination,
    timeout: timeout,
  );

  List<VideoProcessingStage> stagesOf(List<VideoProcessingProgress> events) =>
      events.map((VideoProcessingProgress p) => p.stage).toList();

  group('pipeline: transcode', () {
    test(
      'analyzes, resolves settings, runs the job and reports the result',
      () async {
        final VideoNormalizationRequest r = request(id: 'transcode-1');
        final List<VideoProcessingProgress> events =
            <VideoProcessingProgress>[];
        normalizer.progress(r.id).listen(events.add);

        final VideoNormalizationResult result = await normalizer.normalize(r);

        // The job the engine received is fully resolved.
        final EngineJobView job = EngineJobView(platform.jobs.single);
        expect(job.action, VideoNormalizationAction.transcoded);
        expect((job.width, job.height), (1280, 720));
        expect(job.videoBitrate, 2211840);
        expect(job.stripLocationMetadata, isTrue);
        expect(job.destination, isNull);

        expect(result.requestId, 'transcode-1');
        expect(result.action, VideoNormalizationAction.transcoded);
        expect(result.isAnalysisOnly, isFalse);
        expect(result.output!.path, '/cache/video_normalizer/transcode-1.mp4');
        expect(result.output!.isSourceFile, isFalse);
        expect(result.sourceInfo.videoCodec, VideoCodec.hevc);
        expect(result.outputInfo!.videoCodec, VideoCodec.h264);
        expect(result.settings!.level, H264Level.level31);
        expect(
          result.decision.reasons,
          containsAll(<NormalizationReason>[
            NormalizationReason.videoCodecNotH264,
            NormalizationReason.resolutionTooLarge,
            NormalizationReason.frameRateTooHigh,
            NormalizationReason.hdr,
          ]),
        );

        final VideoNormalizationStatistics stats = result.statistics;
        expect(stats.action, VideoNormalizationAction.transcoded);
        expect((stats.sourceSize, stats.outputSize), (60000000, 2925000));
        expect((stats.sourceWidth, stats.sourceHeight), (3840, 2160));
        expect((stats.outputWidth, stats.outputHeight), (1280, 720));
        expect(
          (stats.sourceVideoCodec, stats.outputVideoCodec),
          (VideoCodec.hevc, VideoCodec.h264),
        );
        expect((stats.sourceFrameRate, stats.outputFrameRate), (60, 30));
        expect(stats.percentageReduction, closeTo(95.125, 1e-6));
        expect(stats.processingTime, greaterThan(Duration.zero));

        await pumpEventQueue();
        expect(stagesOf(events), <VideoProcessingStage>[
          VideoProcessingStage.initializing,
          VideoProcessingStage.analyzing,
          VideoProcessingStage.preparing,
          VideoProcessingStage.completed,
        ]);
        expect(events.last.fraction, 1);
        expect(normalizer.activeRequestIds, isEmpty);
      },
    );

    test('engine progress is merged into the request stream between the Dart stages', () async {
      platform.autoCompleteJobs = false;
      final VideoNormalizationRequest r = request(id: 'p1');
      final List<VideoProcessingProgress> events = <VideoProcessingProgress>[];
      normalizer.progress(r.id).listen(events.add);

      final Future<VideoNormalizationResult> future = normalizer.normalize(r);
      await pumpEventQueue();
      platform
        ..emit('p1', VideoProcessingStage.transcoding, 0.0)
        ..emit('p1', VideoProcessingStage.transcoding, 0.5)
        ..emit('p1', VideoProcessingStage.finalizing)
        ..emit('p1', VideoProcessingStage.validating);
      await pumpEventQueue();
      platform.completeJob('p1');
      await future;
      await pumpEventQueue();

      expect(stagesOf(events), <VideoProcessingStage>[
        VideoProcessingStage.initializing,
        VideoProcessingStage.analyzing,
        VideoProcessingStage.preparing,
        VideoProcessingStage.transcoding,
        VideoProcessingStage.transcoding,
        VideoProcessingStage.finalizing,
        VideoProcessingStage.validating,
        VideoProcessingStage.completed,
      ]);
      expect(events[3].fraction, 0.0);
      expect(events[4].fraction, 0.5);
      expect(
        events[5].fraction,
        isNull,
        reason: 'the engine reported no fraction; none is invented',
      );
    });

    test('alwaysTranscode re-encodes a compliant source', () async {
      platform.info = makeInfo();
      final VideoNormalizationResult result = await normalizer.normalize(
        request(skipPolicy: SkipPolicy.alwaysTranscode),
      );
      expect(result.action, VideoNormalizationAction.transcoded);
      expect(platform.jobs.single.action, VideoNormalizationAction.transcoded);
      expect(result.decision.reasons, <NormalizationReason>[
        NormalizationReason.forcedByPolicy,
      ]);
    });

    test('preset, destination and metadata policy reach the engine', () async {
      await normalizer.normalize(
        request(
          preset: VideoPreset.highQuality,
          destination: '/sdcard/Movies/out.mp4',
          metadataPolicy: MetadataPolicy.preserve,
        ),
      );
      final EngineJobView job = EngineJobView(platform.jobs.single);
      expect((job.width, job.height), (1920, 1080));
      expect(job.destination, '/sdcard/Movies/out.mp4');
      expect(job.stripLocationMetadata, isFalse);
    });

    test('engine warnings are passed on', () async {
      platform.autoCompleteJobs = false;
      final Future<VideoNormalizationResult> future = normalizer.normalize(
        request(id: 'w'),
      );
      await pumpEventQueue();
      platform.completeJob(
        'w',
        warnings: const <VideoNormalizationWarning>[
          VideoNormalizationWarning(
            code: VideoNormalizationWarning.encoderLevelLowered,
            message: 'Level 3.1 is not supported; used 3.0.',
          ),
        ],
      );
      final VideoNormalizationResult result = await future;
      expect(
        result.warnings.map((VideoNormalizationWarning w) => w.code),
        <String>[VideoNormalizationWarning.encoderLevelLowered],
      );
    });

    test(
      'an output larger than the source is reported as a warning, not hidden',
      () async {
        platform
          ..info = phoneRecording(<String, Object?>{'fileSize': 1000000})
          ..autoCompleteJobs = false;
        final Future<VideoNormalizationResult> future = normalizer.normalize(
          request(id: 'big'),
        );
        await pumpEventQueue();
        platform.completeJob('big', size: 1500000);
        final VideoNormalizationResult result = await future;
        expect(
          result.warnings.map((VideoNormalizationWarning w) => w.code),
          contains(VideoNormalizationWarning.outputLargerThanSource),
        );
        expect(result.statistics.percentageReduction, lessThan(0));
      },
    );

    test('growth of up to one percent is not worth a warning', () async {
      Future<List<String>> warningsFor(String id, int outputSize) async {
        platform
          ..info = phoneRecording(<String, Object?>{'fileSize': 1000000})
          ..autoCompleteJobs = false;
        final Future<VideoNormalizationResult> future = normalizer.normalize(
          request(id: id),
        );
        await pumpEventQueue();
        platform.completeJob(id, size: outputSize);
        return (await future).warnings
            .map((VideoNormalizationWarning w) => w.code)
            .toList();
      }

      // A rewritten index: a few hundred bytes more.
      expect(
        await warningsFor('index', 1000373),
        isNot(contains(VideoNormalizationWarning.outputLargerThanSource)),
      );
      expect(
        await warningsFor('edge', 1010000),
        isNot(contains(VideoNormalizationWarning.outputLargerThanSource)),
      );
      expect(
        await warningsFor('above', 1010001),
        contains(VideoNormalizationWarning.outputLargerThanSource),
      );
    });
  });

  group('pipeline: skip, remux, analyze only', () {
    test(
      'a compliant source is skipped: no job, the output is the source itself',
      () async {
        platform.info = makeInfo();
        final VideoNormalizationRequest r = request(
          input: const VideoInput.file('/videos/ok.mp4'),
        );
        final List<VideoProcessingProgress> events =
            <VideoProcessingProgress>[];
        normalizer.progress(r.id).listen(events.add);

        final VideoNormalizationResult result = await normalizer.normalize(r);

        expect(platform.jobs, isEmpty);
        expect(result.action, VideoNormalizationAction.skipped);
        expect(result.decision.isCompliant, isTrue);
        expect(result.output!.isSourceFile, isTrue);
        expect(result.output!.path, '/videos/ok.mp4');
        expect(result.outputInfo, same(result.sourceInfo));
        expect(result.settings, isNull);
        expect(result.warnings, isEmpty);
        expect(result.statistics.compressionRatio, 1);

        // Releasing a skipped output never deletes the source.
        await result.output!.release();
        expect(platform.releasedPaths, isEmpty);

        await pumpEventQueue();
        expect(stagesOf(events), <VideoProcessingStage>[
          VideoProcessingStage.initializing,
          VideoProcessingStage.analyzing,
          VideoProcessingStage.completed,
        ]);
      },
    );

    test('a compliant source with location metadata is remuxed', () async {
      platform.info = makeInfo(<String, Object?>{'hasLocationMetadata': true});
      final VideoNormalizationResult result = await normalizer.normalize(
        request(id: 'gps'),
      );

      final EngineJobView job = EngineJobView(platform.jobs.single);
      expect(job.action, VideoNormalizationAction.remuxed);
      expect(
        job.hasSettings,
        isFalse,
        reason: 'nothing is encoded when remuxing',
      );
      expect(job.stripLocationMetadata, isTrue);
      expect(result.action, VideoNormalizationAction.remuxed);
      expect(result.settings, isNull);
      expect(result.decision.reasons, <NormalizationReason>[
        NormalizationReason.metadataToStrip,
      ]);
      expect(result.output!.isSourceFile, isFalse);
    });

    test('with MetadataPolicy.preserve the same source is skipped', () async {
      platform.info = makeInfo(<String, Object?>{'hasLocationMetadata': true});
      final VideoNormalizationResult result = await normalizer.normalize(
        request(metadataPolicy: MetadataPolicy.preserve),
      );
      expect(result.action, VideoNormalizationAction.skipped);
      expect(platform.jobs, isEmpty);
    });

    test(
      'analyzeOnly returns the decision and the settings but produces nothing',
      () async {
        final VideoNormalizationResult result = await normalizer.normalize(
          request(skipPolicy: SkipPolicy.analyzeOnly),
        );
        expect(platform.jobs, isEmpty);
        expect(result.output, isNull);
        expect(result.outputInfo, isNull);
        expect(result.isAnalysisOnly, isTrue);
        expect(
          result.action,
          VideoNormalizationAction.transcoded,
          reason: 'what would be done',
        );
        expect(result.sourceInfo.videoCodec, VideoCodec.hevc);
        expect((result.settings!.width, result.settings!.height), (1280, 720));
        expect(result.statistics.outputSize, isNull);
      },
    );

    test(
      'analyzeOnly on a compliant source reports skipped without an output',
      () async {
        platform.info = makeInfo();
        final VideoNormalizationResult result = await normalizer.normalize(
          request(skipPolicy: SkipPolicy.analyzeOnly),
        );
        expect(result.action, VideoNormalizationAction.skipped);
        expect(result.output, isNull);
        expect(platform.jobs, isEmpty);
      },
    );
  });

  group('pipeline: target size', () {
    test('the bitrate is lowered to fit and the engine receives it', () async {
      platform.info = phoneRecording(<String, Object?>{
        'duration': const Duration(seconds: 60),
      });
      final VideoNormalizationResult result = await normalizer.normalize(
        request(targetSizeBytes: 12 * 1000 * 1000),
      );
      final EngineJobView job = EngineJobView(platform.jobs.single);
      expect(job.videoBitrate, lessThan(2211840));
      expect((job.width, job.height), (1280, 720));
      expect(result.settings!.downscaledForTargetSize, isFalse);
    });

    test('a step down in resolution is reported as a warning', () async {
      platform.info = phoneRecording(<String, Object?>{
        'duration': const Duration(seconds: 60),
      });
      final VideoNormalizationResult result = await normalizer.normalize(
        request(targetSizeBytes: 7 * 1000 * 1000),
      );
      expect((result.settings!.width, result.settings!.height), (852, 480));
      expect(
        result.warnings.map((VideoNormalizationWarning w) => w.code),
        contains(VideoNormalizationWarning.downscaledForTargetSize),
      );
    });

    test('an unreachable target fails before the engine is involved', () async {
      platform.info = phoneRecording(<String, Object?>{
        'duration': const Duration(seconds: 60),
      });
      final VideoNormalizationRequest r = request(targetSizeBytes: 1000 * 1000);
      final List<VideoProcessingProgress> events = <VideoProcessingProgress>[];
      normalizer.progress(r.id).listen(events.add);

      await expectLater(
        normalizer.normalize(r),
        throwsA(
          isA<TargetSizeUnreachable>().having(
            (TargetSizeUnreachable e) => e.smallestAchievableBytes,
            'smallestAchievableBytes',
            greaterThan(1000 * 1000),
          ),
        ),
      );
      expect(platform.jobs, isEmpty);
      await pumpEventQueue();
      expect(events.last.stage, VideoProcessingStage.failed);
    });

    test('an output above the target is reported as a warning', () async {
      platform
        ..info = phoneRecording(<String, Object?>{
          'duration': const Duration(seconds: 60),
        })
        ..autoCompleteJobs = false;
      final Future<VideoNormalizationResult> future = normalizer.normalize(
        request(id: 'over', targetSizeBytes: 12 * 1000 * 1000),
      );
      await pumpEventQueue();
      platform.completeJob('over', size: 12500000);
      final VideoNormalizationResult result = await future;
      expect(
        result.warnings.map((VideoNormalizationWarning w) => w.code),
        contains(VideoNormalizationWarning.targetSizeExceeded),
      );
    });
  });

  group('capability checks happen before any processing', () {
    test(
      'a browser without the required features gets BrowserCapabilityError',
      () async {
        platform.capabilitiesValue = const VideoCapabilities(
          platform: 'web',
          isChromium: false,
          supportsWebCodecs: false,
          missingCapabilities: <String>['VideoEncoder', 'AudioEncoder'],
        );
        final VideoNormalizationRequest r = request();
        final List<VideoProcessingProgress> events =
            <VideoProcessingProgress>[];
        normalizer.progress(r.id).listen(events.add);

        await expectLater(
          normalizer.normalize(r),
          throwsA(
            isA<BrowserCapabilityError>()
                .having(
                  (BrowserCapabilityError e) => e.code,
                  'code',
                  'browser_capability_missing',
                )
                .having(
                  (BrowserCapabilityError e) => e.missing,
                  'missing',
                  <String>['VideoEncoder', 'AudioEncoder'],
                ),
          ),
        );
        expect(
          platform.inspectCalls,
          0,
          reason: 'nothing may be read or processed',
        );
        expect(platform.jobs, isEmpty);
        await pumpEventQueue();
        expect(stagesOf(events), <VideoProcessingStage>[
          VideoProcessingStage.initializing,
          VideoProcessingStage.failed,
        ]);
      },
    );

    test('a device without an H.264 encoder is rejected', () async {
      platform.capabilitiesValue = const VideoCapabilities(
        platform: 'android',
        canEncodeH264: false,
      );
      await expectLater(
        normalizer.normalize(request()),
        throwsA(isA<EncoderConfigurationUnsupported>()),
      );
      expect(platform.inspectCalls, 0);
    });

    test(
      'settings beyond the encoder limits fail before the engine runs',
      () async {
        platform.capabilitiesValue = const VideoCapabilities(
          platform: 'android',
          canEncodeH264: true,
          maxEncodeWidth: 1280,
          maxEncodeHeight: 720,
        );
        await expectLater(
          normalizer.normalize(request(preset: VideoPreset.highQuality)),
          throwsA(
            isA<EncoderConfigurationUnsupported>().having(
              (EncoderConfigurationUnsupported e) => e.details,
              'details',
              allOf(
                containsPair('width', 1920),
                containsPair('maxEncodeWidth', 1280),
              ),
            ),
          ),
        );
        expect(platform.jobs, isEmpty);
      },
    );

    test('encoder limits are compared regardless of orientation', () async {
      // The encoder reports landscape limits; a 720x1280 portrait output fits.
      platform
        ..info = phoneRecording(<String, Object?>{
          'width': 2160,
          'height': 3840,
        })
        ..capabilitiesValue = const VideoCapabilities(
          platform: 'android',
          canEncodeH264: true,
          maxEncodeWidth: 1920,
          maxEncodeHeight: 1088,
        );
      final VideoNormalizationResult result = await normalizer.normalize(
        request(),
      );
      expect((result.settings!.width, result.settings!.height), (720, 1280));
    });

    test('a profile no encoder offers is rejected', () async {
      platform.capabilitiesValue = const VideoCapabilities(
        platform: 'android',
        canEncodeH264: true,
        encoders: <VideoEncoderCapability>[
          VideoEncoderCapability(
            name: 'baseline.only',
            codec: 'h264',
            maxLevelByProfile: <H264Profile, H264Level>{
              H264Profile.baseline: H264Level.level4,
            },
          ),
        ],
      );
      await expectLater(
        normalizer.normalize(request()),
        throwsA(
          isA<EncoderConfigurationUnsupported>().having(
            (EncoderConfigurationUnsupported e) => e.details,
            'details',
            containsPair('profile', 'main'),
          ),
        ),
      );
      expect(platform.jobs, isEmpty);
    });

    test('capabilities are looked up once and cached', () async {
      platform.info = makeInfo();
      await normalizer.normalize(request());
      await normalizer.normalize(request());
      await normalizer.capabilities();
      expect(platform.capabilitiesCalls, 1);
    });

    test('a failed capability lookup is not cached', () async {
      platform
        ..info = makeInfo()
        ..capabilitiesError = const InternalError('codec list unavailable');
      await expectLater(
        normalizer.normalize(request()),
        throwsA(isA<InternalError>()),
      );
      platform.capabilitiesError = null;
      final VideoNormalizationResult result = await normalizer.normalize(
        request(),
      );
      expect(result.action, VideoNormalizationAction.skipped);
      expect(platform.capabilitiesCalls, 2);
    });
  });

  group('errors', () {
    test('a typed error from analysis is rethrown unchanged and the request ends as failed', () async {
      const InvalidInput error = InvalidInput(
        'File does not exist',
        platform: 'android',
      );
      platform.inspectError = error;
      final VideoNormalizationRequest r = request();
      final List<VideoProcessingProgress> events = <VideoProcessingProgress>[];
      normalizer.progress(r.id).listen(events.add);

      await expectLater(normalizer.normalize(r), throwsA(same(error)));
      expect(
        platform.jobs,
        isEmpty,
        reason: 'no encoder is created for an invalid input',
      );
      expect(normalizer.activeRequestIds, isEmpty);
      await pumpEventQueue();
      expect(events.last.stage, VideoProcessingStage.failed);
    });

    test('a typed error from the engine is rethrown unchanged', () async {
      platform.autoCompleteJobs = false;
      final Future<VideoNormalizationResult> future = normalizer.normalize(
        request(id: 'e'),
      );
      await pumpEventQueue();
      const TranscodingFailed error = TranscodingFailed(
        'Codec died',
        platform: 'android',
      );
      platform.failJob('e', error);
      await expectLater(future, throwsA(same(error)));
      expect(normalizer.activeRequestIds, isEmpty);
    });

    test(
      'anything unexpected becomes InternalError: no foreign exception escapes',
      () async {
        platform.inspectError = StateError('boom');
        await expectLater(
          normalizer.normalize(request()),
          throwsA(
            isA<InternalError>()
                .having((InternalError e) => e.code, 'code', 'internal')
                .having(
                  (InternalError e) => e.cause,
                  'cause',
                  isA<StateError>(),
                )
                .having(
                  (InternalError e) => e.details,
                  'details',
                  contains('stackTrace'),
                ),
          ),
        );
      },
    );

    test('a second request with an active id is refused', () async {
      platform.autoCompleteJobs = false;
      final Future<VideoNormalizationResult> first = normalizer.normalize(
        request(id: 'dup'),
      );
      await pumpEventQueue();
      expect(() => normalizer.normalize(request(id: 'dup')), throwsStateError);
      platform.completeJob('dup');
      await first;
      // Once finished, the id is free again.
      platform.autoCompleteJobs = true;
      await normalizer.normalize(request(id: 'dup'));
    });
  });

  group('cancellation state machine', () {
    test('cancelling an unknown id is a no-op that returns false', () async {
      expect(await normalizer.cancel('nobody'), isFalse);
      expect(platform.cancelRequests, isEmpty);
    });

    test('cancelling a finished id returns false', () async {
      final VideoNormalizationRequest r = request();
      await normalizer.normalize(r);
      expect(await normalizer.cancel(r.id), isFalse);
      expect(platform.cancelRequests, isEmpty);
    });

    test('cancel during analysis: the engine is never started', () async {
      platform.inspectGate = Completer<void>();
      final VideoNormalizationRequest r = request(id: 'c1');
      final List<VideoProcessingProgress> events = <VideoProcessingProgress>[];
      normalizer.progress(r.id).listen(events.add);

      final Future<VideoNormalizationResult> future = normalizer.normalize(r);
      unawaited(future.then<void>((_) {}, onError: (Object _) {}));
      await pumpEventQueue();
      expect(normalizer.activeRequestIds, <String>['c1']);

      final Future<bool> cancelled = normalizer.cancel('c1');
      platform.inspectGate!.complete();

      await expectLater(future, throwsA(isA<NormalizationCancelled>()));
      expect(await cancelled, isTrue);
      expect(platform.jobs, isEmpty);
      expect(
        platform.cancelRequests,
        isEmpty,
        reason: 'there was no engine job to stop',
      );
      expect(normalizer.activeRequestIds, isEmpty);
      await pumpEventQueue();
      expect(events.last.stage, VideoProcessingStage.cancelled);
    });

    test('cancel during processing: the engine is stopped and the request ends as cancelled', () async {
      platform.autoCompleteJobs = false;
      final VideoNormalizationRequest r = request(id: 'c2');
      final List<VideoProcessingProgress> events = <VideoProcessingProgress>[];
      normalizer.progress(r.id).listen(events.add);

      final Future<VideoNormalizationResult> future = normalizer.normalize(r);
      unawaited(future.then<void>((_) {}, onError: (Object _) {}));
      await pumpEventQueue();
      expect(platform.runningJobs, <String>{'c2'});

      expect(await normalizer.cancel('c2'), isTrue);
      // cancel() only returns after normalize() has settled.
      await expectLater(future, throwsA(isA<NormalizationCancelled>()));
      expect(platform.cancelRequests, <String>['c2']);
      expect(platform.runningJobs, isEmpty);
      expect(normalizer.activeRequestIds, isEmpty);
      await pumpEventQueue();
      expect(events.last.stage, VideoProcessingStage.cancelled);
      expect(stagesOf(events), isNot(contains(VideoProcessingStage.completed)));
    });

    test('cancel() completes only after normalize() has settled', () async {
      platform.autoCompleteJobs = false;
      final List<String> order = <String>[];
      final Future<void> normalizing = normalizer
          .normalize(request(id: 'c3'))
          .then<void>((_) => order.add('normalize: completed'))
          .catchError((Object _) {
            order.add('normalize: cancelled');
          });
      await pumpEventQueue();
      final Future<void> cancelling = normalizer
          .cancel('c3')
          .then((bool _) => order.add('cancel: done'));
      await Future.wait(<Future<void>>[normalizing, cancelling]);
      expect(order, <String>['normalize: cancelled', 'cancel: done']);
    });

    test('a cancellation wins even when the engine finishes anyway', () async {
      platform
        ..autoCompleteJobs = false
        ..honourCancellation = false;
      final Future<VideoNormalizationResult> future = normalizer.normalize(
        request(id: 'c4'),
      );
      unawaited(future.then<void>((_) {}, onError: (Object _) {}));
      await pumpEventQueue();

      final Future<bool> cancelled = normalizer.cancel('c4');
      await pumpEventQueue();
      platform.completeJob('c4'); // the engine ignored the cancellation

      await expectLater(future, throwsA(isA<NormalizationCancelled>()));
      expect(await cancelled, isTrue);
      expect(platform.releasedPaths, <String>[
        '/cache/video_normalizer/c4.mp4',
      ], reason: 'the output nobody will receive must not be left behind');
    });

    test('cancelling twice is harmless', () async {
      platform.autoCompleteJobs = false;
      final Future<VideoNormalizationResult> future = normalizer.normalize(
        request(id: 'c5'),
      );
      unawaited(future.then<void>((_) {}, onError: (Object _) {}));
      await pumpEventQueue();
      final List<bool> results = await Future.wait(<Future<bool>>[
        normalizer.cancel('c5'),
        normalizer.cancel('c5'),
      ]);
      expect(results, <bool>[true, true]);
      await expectLater(future, throwsA(isA<NormalizationCancelled>()));
      expect(
        await normalizer.cancel('c5'),
        isFalse,
        reason: 'it has finished by now',
      );
    });

    test('concurrent cancels of different ids do not interfere', () async {
      platform.autoCompleteJobs = false;
      final Map<String, Future<VideoNormalizationResult>> futures =
          <String, Future<VideoNormalizationResult>>{
            for (final String id in <String>['a', 'b', 'c', 'd'])
              id: normalizer.normalize(request(id: id)),
          };
      for (final Future<VideoNormalizationResult> f in futures.values) {
        unawaited(f.then<void>((_) {}, onError: (Object _) {}));
      }
      await pumpEventQueue();
      expect(platform.runningJobs, <String>{'a', 'b', 'c', 'd'});

      // Cancel a and c at the same time; b and d must be untouched.
      final List<bool> cancelled = await Future.wait(<Future<bool>>[
        normalizer.cancel('a'),
        normalizer.cancel('c'),
      ]);
      expect(cancelled, <bool>[true, true]);
      expect(platform.cancelRequests.toSet(), <String>{'a', 'c'});
      await expectLater(futures['a'], throwsA(isA<NormalizationCancelled>()));
      await expectLater(futures['c'], throwsA(isA<NormalizationCancelled>()));
      expect(platform.runningJobs, <String>{'b', 'd'});
      expect(normalizer.activeRequestIds.toSet(), <String>{'b', 'd'});

      platform
        ..completeJob('b')
        ..completeJob('d');
      expect((await futures['b']!).action, VideoNormalizationAction.transcoded);
      expect((await futures['d']!).action, VideoNormalizationAction.transcoded);
      expect(normalizer.activeRequestIds, isEmpty);
    });
  });

  group('timeout', () {
    test(
      'an elapsed timeout cancels the job and reports NormalizationTimeout',
      () {
        fakeAsync((FakeAsync async) {
          final FakePlatform fake = FakePlatform()..autoCompleteJobs = false;
          final VideoNormalizer timed = VideoNormalizer.withPlatform(
            fake,
            clock: () => async.getClock(DateTime.utc(2026, 11, 29)).now(),
          );
          Object? error;
          VideoNormalizationResult? result;
          timed
              .normalize(
                VideoNormalizationRequest(
                  id: 't1',
                  input: const VideoInput.file('/a.mov'),
                  timeout: const Duration(seconds: 5),
                ),
              )
              .then<void>(
                (VideoNormalizationResult r) {
                  result = r;
                },
                onError: (Object e) {
                  error = e;
                },
              );

          async.elapse(const Duration(seconds: 4));
          expect(error, isNull);
          expect(fake.cancelRequests, isEmpty);

          async.elapse(const Duration(seconds: 2));
          expect(result, isNull);
          expect(fake.cancelRequests, <String>['t1']);
          expect(
            error,
            isA<NormalizationTimeout>()
                .having((NormalizationTimeout e) => e.code, 'code', 'timeout')
                .having(
                  (NormalizationTimeout e) => e.details,
                  'details',
                  containsPair('timeoutMilliseconds', 5000),
                ),
          );
          expect(timed.activeRequestIds, isEmpty);
        });
      },
    );

    test('a request that finishes in time leaves no timer behind', () {
      fakeAsync((FakeAsync async) {
        final FakePlatform fake = FakePlatform();
        final VideoNormalizer timed = VideoNormalizer.withPlatform(
          fake,
          clock: () => async.getClock(DateTime.utc(2026, 11, 29)).now(),
        );
        VideoNormalizationResult? result;
        timed
            .normalize(
              VideoNormalizationRequest(
                input: const VideoInput.file('/a.mov'),
                timeout: const Duration(minutes: 10),
              ),
            )
            .then<void>((VideoNormalizationResult r) {
              result = r;
            });
        async.flushMicrotasks();
        expect(result, isNotNull);
        expect(async.pendingTimers, isEmpty);
        async.elapse(const Duration(minutes: 11));
        expect(fake.cancelRequests, isEmpty);
      });
    });

    test('a user cancellation is not reported as a timeout', () async {
      platform.autoCompleteJobs = false;
      final Future<VideoNormalizationResult> future = normalizer.normalize(
        request(id: 'u1', timeout: const Duration(hours: 1)),
      );
      unawaited(future.then<void>((_) {}, onError: (Object _) {}));
      await pumpEventQueue();
      await normalizer.cancel('u1');
      await expectLater(future, throwsA(isA<NormalizationCancelled>()));
    });
  });

  group('order of concurrent requests', () {
    test(
      'jobs reach the engine in submission order, however long analysis takes',
      () async {
        platform.autoCompleteJobs = false;
        for (final String name in <String>['a', 'b', 'c']) {
          platform.inspectGateByInput['/videos/$name.mov'] = Completer<void>();
        }
        final List<Future<VideoNormalizationResult>> futures =
            <Future<VideoNormalizationResult>>[
              for (final String name in <String>['a', 'b', 'c'])
                normalizer.normalize(
                  request(
                    id: name,
                    input: VideoInput.file('/videos/$name.mov'),
                  ),
                ),
            ];
        await pumpEventQueue();

        // The analyses finish in reverse order.
        platform.inspectGateByInput['/videos/c.mov']!.complete();
        await pumpEventQueue();
        platform.inspectGateByInput['/videos/b.mov']!.complete();
        await pumpEventQueue();
        expect(platform.jobs, isEmpty, reason: 'b and c wait for a');
        platform.inspectGateByInput['/videos/a.mov']!.complete();
        await pumpEventQueue();

        expect(platform.jobs.map((EngineJob job) => job.requestId), <String>[
          'a',
          'b',
          'c',
        ]);
        platform
          ..completeJob('a')
          ..completeJob('b')
          ..completeJob('c');
        await Future.wait(futures);
      },
    );

    test('a request that needs no job does not hold back the next', () async {
      platform.autoCompleteJobs = false;
      platform.inspectGateByInput['/videos/a.mov'] = Completer<void>();
      platform.infoByInput['/videos/a.mov'] = makeInfo();
      final Future<VideoNormalizationResult> skipped = normalizer.normalize(
        request(id: 'a', input: const VideoInput.file('/videos/a.mov')),
      );
      final Future<VideoNormalizationResult> second = normalizer.normalize(
        request(id: 'b', input: const VideoInput.file('/videos/b.mov')),
      );
      await pumpEventQueue();
      expect(platform.jobs, isEmpty, reason: 'b waits for a to be decided');

      platform.inspectGateByInput['/videos/a.mov']!.complete();
      expect((await skipped).action, VideoNormalizationAction.skipped);
      await pumpEventQueue();
      expect(platform.jobs.single.requestId, 'b');
      platform.completeJob('b');
      await second;
    });

    test(
      'a request that fails in analysis does not hold back the next',
      () async {
        platform.autoCompleteJobs = false;
        final Future<VideoNormalizationResult> failing = normalizer.normalize(
          request(
            id: 'a',
            input: const VideoInput.file('/videos/a.mov'),
            configuration: null,
            targetSizeBytes: 1,
          ),
        );
        unawaited(failing.then<void>((_) {}, onError: (Object _) {}));
        final Future<VideoNormalizationResult> second = normalizer.normalize(
          request(id: 'b', input: const VideoInput.file('/videos/b.mov')),
        );
        await expectLater(failing, throwsA(isA<TargetSizeUnreachable>()));
        await pumpEventQueue();
        expect(platform.jobs.single.requestId, 'b');
        platform.completeJob('b');
        await second;
      },
    );
  });

  group('progress streams of concurrent requests', () {
    test('each request receives only its own events', () async {
      platform.autoCompleteJobs = false;
      final Map<String, List<VideoProcessingProgress>> received =
          <String, List<VideoProcessingProgress>>{};
      final List<Future<VideoNormalizationResult>> futures =
          <Future<VideoNormalizationResult>>[];
      for (final String id in <String>['one', 'two', 'three']) {
        received[id] = <VideoProcessingProgress>[];
        normalizer.progress(id).listen(received[id]!.add);
        futures.add(normalizer.normalize(request(id: id)));
      }
      await pumpEventQueue();

      // Interleave engine events of the three jobs.
      for (int step = 1; step <= 5; step++) {
        platform
          ..emit('one', VideoProcessingStage.transcoding, step / 10)
          ..emit('two', VideoProcessingStage.transcoding, step / 20)
          ..emit('three', VideoProcessingStage.remuxing, step / 5);
      }
      await pumpEventQueue();
      platform
        ..completeJob('two')
        ..completeJob('one')
        ..completeJob('three');
      await Future.wait(futures);
      await pumpEventQueue();

      for (final MapEntry<String, List<VideoProcessingProgress>> entry
          in received.entries) {
        expect(
          entry.value.every(
            (VideoProcessingProgress p) => p.requestId == entry.key,
          ),
          isTrue,
          reason: 'stream of ${entry.key} received a foreign event',
        );
        expect(entry.value.last.stage, VideoProcessingStage.completed);
      }
      List<double?> fractionsIn(String id, VideoProcessingStage stage) =>
          received[id]!
              .where((VideoProcessingProgress p) => p.stage == stage)
              .map((VideoProcessingProgress p) => p.fraction)
              .toList();
      expect(fractionsIn('one', VideoProcessingStage.transcoding), <double>[
        0.1,
        0.2,
        0.3,
        0.4,
        0.5,
      ]);
      expect(fractionsIn('two', VideoProcessingStage.transcoding), <double>[
        0.05,
        0.1,
        0.15,
        0.2,
        0.25,
      ]);
      expect(fractionsIn('three', VideoProcessingStage.remuxing), <double>[
        0.2,
        0.4,
        0.6,
        0.8,
        1.0,
      ]);
      expect(fractionsIn('three', VideoProcessingStage.transcoding), isEmpty);
    });

    test('the stream closes after the terminal event', () async {
      platform.info = makeInfo();
      final VideoNormalizationRequest r = request();
      bool done = false;
      normalizer.progress(r.id).listen((_) {}, onDone: () => done = true);
      await normalizer.normalize(r);
      await pumpEventQueue();
      expect(done, isTrue);
    });

    test('late or foreign engine events are ignored', () async {
      platform.info = makeInfo(<String, Object?>{'hasLocationMetadata': true});
      final VideoNormalizationRequest r = request(id: 'late');
      final List<VideoProcessingProgress> events = <VideoProcessingProgress>[];
      normalizer.progress(r.id).listen(events.add);
      await normalizer.normalize(r);
      await pumpEventQueue();
      final int count = events.length;

      platform
        ..emit('late', VideoProcessingStage.remuxing, 0.9) // after completion
        ..emit('unknown-id', VideoProcessingStage.transcoding, 0.5);
      await pumpEventQueue();
      expect(events, hasLength(count));
    });

    test('a failing engine event stream never fails a request', () async {
      platform.info = makeInfo();
      final VideoNormalizer n = VideoNormalizer.withPlatform(
        platform,
        clock: steppingClock(),
      );
      // The first request subscribes to the engine events.
      await n.normalize(request());
      await pumpEventQueue();
      expect(
        (await n.normalize(request())).action,
        VideoNormalizationAction.skipped,
      );
    });
  });

  group('other facade calls', () {
    test('inspect and capabilities are forwarded to the platform', () async {
      platform.info = makeInfo();
      expect(
        (await normalizer.inspect(const VideoInput.file('/a.mp4'))).videoCodec,
        VideoCodec.h264,
      );
      expect((await normalizer.capabilities()).platform, 'fake');
    });

    test('setMaxConcurrentJobs accepts 1 and 2 only', () async {
      await normalizer.setMaxConcurrentJobs(2);
      expect(platform.maxConcurrentJobs, 2);
      await normalizer.setMaxConcurrentJobs(1);
      expect(platform.maxConcurrentJobs, 1);
      expect(() => normalizer.setMaxConcurrentJobs(0), throwsRangeError);
      expect(() => normalizer.setMaxConcurrentJobs(3), throwsRangeError);
      expect(platform.maxConcurrentJobs, 1);
    });

    test('cleanupTemporaryFiles is forwarded', () async {
      await normalizer.cleanupTemporaryFiles();
      expect(platform.cleanupCalls, 1);
    });

    test('the shared instance exists', () {
      expect(VideoNormalizer.instance, same(VideoNormalizer.instance));
    });
  });
}

/// A compact view of the job the fake engine received.
class EngineJobView {
  EngineJobView(this._job);

  final EngineJob _job;

  VideoNormalizationAction get action => _job.action;
  bool get hasSettings => _job.settings != null;
  int get width => _job.settings!.width;
  int get height => _job.settings!.height;
  int get videoBitrate => _job.settings!.videoBitrate;
  bool get stripLocationMetadata => _job.stripLocationMetadata;
  String? get destination => _job.destination;
}
