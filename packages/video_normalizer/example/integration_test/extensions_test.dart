// The extensions of milestone M4, end to end on a device, an emulator or in
// a browser: target file size, the Balanced and High Quality presets,
// metadata privacy, and the batch queue.
//
//   python tool/fixture_server.py                (on the development machine)
//   flutter drive --driver=test_driver/integration_test.dart \
//       --target=integration_test/extensions_test.dart -d <device>
//   python tool/validate_output.py test_outputs/<label> --manifest extensions_manifest.json
//
// What an encoder can do differs between machines. Where it matters, a test
// first asks `capabilities()` and then expects either the result or the
// documented typed error; which of the two happened is written to the log.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:video_normalizer/video_normalizer.dart';

import 'support/harness.dart';
import 'support/test_io.dart' as io;

const Timeout _long = Timeout(Duration(minutes: 20));
const VideoNormalizationAction _transcoded =
    VideoNormalizationAction.transcoded;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final Harness harness = Harness();
  final VideoNormalizer normalizer = VideoNormalizer.instance;
  late VideoCapabilities capabilities;

  setUpAll(() async {
    capabilities = await normalizer.capabilities();
    await harness.log('--- extensions run started: $capabilities ---');
  });

  tearDownAll(() async {
    await harness.uploadManifest('extensions_manifest.json');
    await harness.log('--- extensions run finished ---');
  });

  List<String> warningCodes(VideoNormalizationResult result) =>
      result.warnings.map((VideoNormalizationWarning w) => w.code).toList();

  /// An encoder's rate control is approximate. Either the output fits, or
  /// the result says that it does not; it never claims a fit it missed.
  Future<void> expectSizeOrWarning(
    String name,
    VideoNormalizationResult result,
    int target,
  ) async {
    final int size = result.output?.size ?? result.statistics.outputSize!;
    final bool warned = warningCodes(result)
        .contains(VideoNormalizationWarning.targetSizeExceeded);
    expect(
      warned,
      size > target,
      reason:
          '$name: $size bytes against a target of $target, warnings ${warningCodes(result)}',
    );
    await harness.log(
      '$name: target $target, output $size bytes '
      '(${(size * 100 / target).toStringAsFixed(1)} % of the target), '
      'video bitrate asked ${result.settings!.videoBitrate}, '
      '${result.settings!.width}x${result.settings!.height}, warnings ${warningCodes(result)}',
    );
  }

  group('target file size', () {
    // h264_1080p30_aac.mp4 is 10 s long. At 1280x720 the Compatibility
    // preset would spend 2 211 840 bit/s on it, about 2.9 MB.
    const String fixture = 'h264_1080p30_aac.mp4';

    testWidgets('a target the resolution can meet lowers only the bitrate', (
      WidgetTester tester,
    ) async {
      const int target = 2000000;
      final VideoNormalizationResult result = await harness.run(
        fixture,
        const Expectation(
          action: _transcoded,
          width: 1280,
          height: 720,
          frameRate: 30,
          reasons: <NormalizationReason>[
            NormalizationReason.targetSizeRequested,
          ],
        ),
        label: 'target_2000k',
        targetSizeBytes: target,
        release: false,
      );
      final ResolvedEncoderSettings settings = result.settings!;
      expect(settings.downscaledForTargetSize, isFalse);
      expect(settings.videoBitrate, lessThan(2211840));
      expect(settings.videoBitrate, greaterThan(1105920), reason: 'the floor');
      expect(
        warningCodes(result),
        isNot(contains(VideoNormalizationWarning.downscaledForTargetSize)),
      );
      await expectSizeOrWarning('target_2000k', result, target);
      await result.output!.release();
    }, timeout: _long);

    testWidgets('a smaller target steps down one resolution tier', (
      WidgetTester tester,
    ) async {
      const int target = 1200000;
      final VideoNormalizationResult result = await harness.run(
        fixture,
        // One tier down is 854x480; 16:9 with even numbers gives 852x480.
        const Expectation(
          action: _transcoded,
          width: 852,
          height: 480,
          frameRate: 30,
        ),
        label: 'target_1200k',
        targetSizeBytes: target,
        release: false,
      );
      expect(result.settings!.downscaledForTargetSize, isTrue);
      expect(
        warningCodes(result),
        contains(VideoNormalizationWarning.downscaledForTargetSize),
      );
      await expectSizeOrWarning('target_1200k', result, target);
      await result.output!.release();
    }, timeout: _long);

    testWidgets('an unreachable target fails and names the smallest size', (
      WidgetTester tester,
    ) async {
      final VideoNormalizationException error = await harness.runExpectingError(
        fixture,
        'target_size_unreachable',
        label: 'target_300k',
        targetSizeBytes: 300000,
      );
      final TargetSizeUnreachable unreachable = error as TargetSizeUnreachable;
      final int smallest = unreachable.smallestAchievableBytes!;
      expect(smallest, greaterThan(300000));
      await harness.log(
        'target_300k: unreachable; smallest achievable $smallest bytes',
      );

      // The size it names is accepted when asked for. No output is needed
      // to see that: analyzeOnly resolves the settings and stops.
      final VideoNormalizationResult plan = await normalizer.normalize(
        VideoNormalizationRequest(
          input: await io.loadFixture(fixtureServer, fixture),
          skipPolicy: SkipPolicy.analyzeOnly,
          targetSizeBytes: smallest,
        ),
      );
      expect(plan.output, isNull);
      expect(plan.action, _transcoded);
      expect(plan.settings!.downscaledForTargetSize, isTrue);
      expect((plan.settings!.width, plan.settings!.height), (852, 480));
    }, timeout: _long);

    testWidgets('a compliant source below the target is left alone', (
      WidgetTester tester,
    ) async {
      // The compliant fixture is about 3.9 MB.
      final VideoNormalizationResult result = await harness.run(
        'h264_720p30_aac_compliant.mp4',
        const Expectation(action: VideoNormalizationAction.skipped),
        label: 'target_above_source',
        targetSizeBytes: 5000000,
      );
      expect(
        result.decision.reasons,
        isNot(contains(NormalizationReason.targetSizeRequested)),
      );
    }, timeout: _long);

    testWidgets('a compliant source above the target is re-encoded', (
      WidgetTester tester,
    ) async {
      const int target = 2500000;
      final VideoNormalizationResult result = await harness.run(
        'h264_720p30_aac_compliant.mp4',
        const Expectation(
          action: _transcoded,
          width: 1280,
          height: 720,
          frameRate: 30,
          reasons: <NormalizationReason>[
            NormalizationReason.targetSizeRequested,
          ],
        ),
        label: 'target_below_compliant',
        targetSizeBytes: target,
        release: false,
      );
      await expectSizeOrWarning('target_below_compliant', result, target);
      await result.output!.release();
    }, timeout: _long);
  });

  group('presets', () {
    testWidgets('Balanced: 720p Main with more bits than Compatibility', (
      WidgetTester tester,
    ) async {
      final VideoNormalizationResult result = await harness.run(
        'h264_1080p30_aac.mp4',
        const Expectation(
          action: _transcoded,
          width: 1280,
          height: 720,
          frameRate: 30,
        ),
        label: 'balanced_1080p',
        preset: VideoPreset.balanced,
        release: false,
      );
      final ResolvedEncoderSettings settings = result.settings!;
      // 0.10 bit per pixel and frame: 1280 x 720 x 30 x 0.10.
      expect(settings.videoBitrate, closeTo(2764800, 2));
      expect(settings.profile, H264Profile.main);
      expect(settings.level, H264Level.level31);
      await harness.log(
        'balanced_1080p: asked ${settings.videoBitrate} bit/s, output '
        '${result.output!.size} bytes, measured ${result.outputInfo!.videoBitrate} bit/s',
      );
      await result.output!.release();
    }, timeout: _long);

    testWidgets('High Quality keeps a compliant 1080p source as it is', (
      WidgetTester tester,
    ) async {
      // H.264 High Level 4.0 at 1080p30 with AAC-LC: outside Compatibility,
      // inside High Quality.
      await harness.run(
        'h264_1080p30_aac.mp4',
        const Expectation(action: VideoNormalizationAction.skipped),
        label: 'high_quality_skip',
        preset: VideoPreset.highQuality,
      );
    }, timeout: _long);

    testWidgets('High Quality: 4K60 HEVC becomes 1080p30 High, or the '
        'encoder is reported as unable', (WidgetTester tester) async {
      final bool hasHigh = capabilities.maxLevelFor(H264Profile.high) != null;
      final bool knowsProfiles = capabilities.encoders.any(
        (VideoEncoderCapability e) =>
            e.codec == 'h264' && e.maxLevelByProfile.isNotEmpty,
      );
      if (knowsProfiles && !hasHigh) {
        // No encoder here produces the High profile (the Android emulator's
        // software encoders stop at Main). Nothing is substituted.
        final VideoNormalizationException error = await harness
            .runExpectingError(
              'android_hevc_4k60.mp4',
              'encoder_configuration_unsupported',
              label: 'high_quality_4k60',
              configuration: VideoNormalizationConfiguration.highQuality,
            );
        expect(error.details?['profile'], 'high');
        await harness.log(
          'high_quality_4k60: NOT VERIFIED here, no High profile encoder: ${error.message}',
        );
        return;
      }
      final VideoNormalizationResult result = await harness.run(
        'android_hevc_4k60.mp4',
        const Expectation(
          action: _transcoded,
          width: 1920,
          height: 1080,
          frameRate: 30,
          profile: 'high',
          maxLevel: 40,
          maxLongEdge: 1920,
          maxShortEdge: 1080,
        ),
        label: 'high_quality_4k60',
        preset: VideoPreset.highQuality,
        release: false,
      );
      final ResolvedEncoderSettings settings = result.settings!;
      // 0.14 bit per pixel and frame: 1920 x 1080 x 30 x 0.14, for the
      // 29.9994 fps that half of this source's measured rate comes to.
      expect(settings.videoBitrate, closeTo(8709120, 1000));
      expect(settings.maxBFrames, isNull, reason: 'the encoder decides');
      await harness.log(
        'high_quality_4k60: asked ${settings.videoBitrate} bit/s, output '
        '${result.output!.size} bytes, measured ${result.outputInfo!.videoBitrate} bit/s, '
        'warnings ${warningCodes(result)}',
      );
      await result.output!.release();
    }, timeout: _long);

    testWidgets('the High Quality limits with the Main profile: 1080p30', (
      WidgetTester tester,
    ) async {
      // A custom preset; on machines without a High profile encoder this is
      // the run that exercises 1920x1080 output.
      final VideoNormalizationResult result = await harness.run(
        'android_hevc_4k60.mp4',
        const Expectation(
          action: _transcoded,
          width: 1920,
          height: 1080,
          frameRate: 30,
          maxLevel: 40,
          maxLongEdge: 1920,
          maxShortEdge: 1080,
        ),
        label: 'main_1080p_4k60',
        preset: VideoPreset.custom,
        configuration: VideoNormalizationConfiguration.highQuality.copyWith(
          h264Profile: H264Profile.main,
        ),
        release: false,
      );
      await harness.log(
        'main_1080p_4k60: asked ${result.settings!.videoBitrate} bit/s, output '
        '${result.output!.size} bytes, measured ${result.outputInfo!.videoBitrate} bit/s, '
        'warnings ${warningCodes(result)}',
      );
      await result.output!.release();
    }, timeout: _long);
  });

  group('metadata privacy', () {
    // The compliant clip with device and location keys added: only the
    // metadata stands between it and being skipped.
    const String fixture = 'h264_720p30_aac_device_metadata.mp4';

    testWidgets('device and location keys are found in the source', (
      WidgetTester tester,
    ) async {
      final VideoInfo info = await normalizer.inspect(
        await io.loadFixture(fixtureServer, fixture),
      );
      expect(info.container, VideoContainer.mp4);
      expect(info.hasLocationMetadata, isTrue);
      expect(info.hasDeviceMetadata, isTrue);
    });

    testWidgets('a remux removes them', (WidgetTester tester) async {
      await harness.run(
        fixture,
        const Expectation(
          action: VideoNormalizationAction.remuxed,
          width: 1280,
          height: 720,
          frameRate: 30,
          reasons: <NormalizationReason>[NormalizationReason.metadataToStrip],
        ),
        label: 'metadata_remux',
      );
    }, timeout: _long);

    testWidgets('a transcode removes them', (WidgetTester tester) async {
      await harness.run(
        fixture,
        const Expectation(
          action: _transcoded,
          width: 1280,
          height: 720,
          frameRate: 30,
        ),
        label: 'metadata_transcode',
        skipPolicy: SkipPolicy.alwaysTranscode,
      );
    }, timeout: _long);

    testWidgets('MetadataPolicy.preserve leaves the source untouched', (
      WidgetTester tester,
    ) async {
      // With nothing to strip the file is compliant, so it is skipped and
      // every byte of its metadata stays where it is.
      final VideoNormalizationResult result = await harness.run(
        fixture,
        const Expectation(action: VideoNormalizationAction.skipped),
        label: 'metadata_preserve_skip',
        metadataPolicy: MetadataPolicy.preserve,
      );
      expect(result.outputInfo!.hasLocationMetadata, isTrue);
      expect(result.outputInfo!.hasDeviceMetadata, isTrue);
    }, timeout: _long);

    testWidgets('MetadataPolicy.preserve with a transcode: what this platform '
        'carries over is recorded', (WidgetTester tester) async {
      // "Preserve" keeps whatever the platform's engine carries over. What
      // that is differs per platform, so it is recorded here rather than
      // asserted; docs/PRESETS.md lists the outcome for each platform.
      final VideoNormalizationResult result = await normalizer.normalize(
        VideoNormalizationRequest(
          input: await io.loadFixture(fixtureServer, fixture),
          metadataPolicy: MetadataPolicy.preserve,
          skipPolicy: SkipPolicy.alwaysTranscode,
        ),
      );
      expect(result.action, _transcoded);
      final VideoInfo output = result.outputInfo!;
      await io.uploadOutput(
        fixtureServer,
        result.output!,
        'metadata_preserve_transcode.out.mp4',
      );
      await harness.log(
        'metadata_preserve_transcode: output has location metadata: '
        '${output.hasLocationMetadata}, device metadata: ${output.hasDeviceMetadata}',
      );
      await result.output!.release();
    }, timeout: _long);
  });

  group('batch', () {
    testWidgets('requests run in order; a bad file does not stop the batch', (
      WidgetTester tester,
    ) async {
      const List<String> fixtures = <String>[
        'h264_1080p30_aac.mp4',
        'h264_720p30_aac_compliant.mp4',
        'notavideo.mp4',
        'h264_720p30_aac_gps.mp4',
      ];
      final List<VideoNormalizationRequest> requests =
          <VideoNormalizationRequest>[
            for (final String fixture in fixtures)
              VideoNormalizationRequest(
                input: await io.loadFixture(fixtureServer, fixture),
              ),
          ];
      final VideoNormalizationBatch batch = normalizer.normalizeAll(requests);
      final List<VideoBatchProgress> progress = <VideoBatchProgress>[];
      final List<int> finishedOrder = <int>[];
      final StreamSubscription<VideoBatchProgress> progressSubscription = batch
          .progress
          .listen(progress.add);
      final StreamSubscription<VideoBatchItem> itemSubscription = batch.items
          .listen((VideoBatchItem item) => finishedOrder.add(item.index));
      int mostActive = 0;
      final Timer sampler = Timer.periodic(
        const Duration(milliseconds: 20),
        (_) => mostActive = normalizer.activeRequestIds.length > mostActive
            ? normalizer.activeRequestIds.length
            : mostActive,
      );

      final List<VideoBatchItem> items = await batch.done;
      sampler.cancel();
      await pumpEventQueue();
      await progressSubscription.cancel();
      await itemSubscription.cancel();

      expect(items, hasLength(4));
      expect(finishedOrder, <int>[0, 1, 2, 3]);
      expect(mostActive, 1, reason: 'one request at a time');
      expect(items[0].result!.action, _transcoded);
      expect(items[1].result!.action, VideoNormalizationAction.skipped);
      expect(items[2].isSuccess, isFalse);
      expect(items[2].error, isA<InvalidInput>());
      expect(items[2].error!.details?['reason'], 'not_a_video');
      expect(items[3].result!.action, VideoNormalizationAction.remuxed);

      // The batch's own progress: complete, and never backwards.
      expect(progress.last.finished, 4);
      expect(progress.last.fraction, 1.0);
      double previous = 0;
      for (final VideoBatchProgress p in progress) {
        expect(p.total, 4);
        expect(p.fraction, greaterThanOrEqualTo(previous));
        previous = p.fraction;
      }
      expect(
        progress.any(
          (VideoBatchProgress p) =>
              p.currentIndex == 0 &&
              p.current?.stage == VideoProcessingStage.transcoding &&
              (p.current?.fraction ?? 0) > 0,
        ),
        isTrue,
        reason: 'the engine progress of the first request reaches the batch',
      );

      // The two new files go to the host for the ffprobe checks.
      for (final (int index, String label, VideoNormalizationAction action)
          in <(int, String, VideoNormalizationAction)>[
            (0, 'batch_1080p', _transcoded),
            (3, 'batch_gps', VideoNormalizationAction.remuxed),
          ]) {
        final VideoNormalizationResult result = items[index].result!;
        final RunRecord record = RunRecord(label, fixtures[index])
          ..action = result.action.name
          ..output = '$label.out.mp4'
          ..expect = Expectation(
            action: action,
            width: 1280,
            height: 720,
            frameRate: 30,
          ).toManifest();
        harness.records.add(record);
        await io.uploadOutput(fixtureServer, result.output!, record.output!);
        await result.output!.release();
      }
      await harness.log(
        'batch: ${items.map((VideoBatchItem i) => i.isSuccess ? i.result!.action.name : i.error!.code).toList()}, '
        '${progress.length} progress events, at most $mostActive active request',
      );
    }, timeout: _long);

    testWidgets('cancelling a batch stops the running request and skips the '
        'rest', (WidgetTester tester) async {
      final List<VideoNormalizationRequest> requests =
          <VideoNormalizationRequest>[
            VideoNormalizationRequest(
              input: await io.loadFixture(fixtureServer, 'h264_1080p_2min.mp4'),
            ),
            VideoNormalizationRequest(
              input: await io.loadFixture(
                fixtureServer,
                'h264_1080p30_aac.mp4',
              ),
            ),
          ];
      final VideoNormalizationBatch batch = normalizer.normalizeAll(requests);
      final Completer<void> transcoding = Completer<void>();
      final StreamSubscription<VideoBatchProgress> subscription = batch.progress
          .listen((VideoBatchProgress p) {
            if (p.current?.stage == VideoProcessingStage.transcoding &&
                (p.current?.fraction ?? 0) > 0.01 &&
                !transcoding.isCompleted) {
              transcoding.complete();
            }
          });
      await transcoding.future.timeout(const Duration(minutes: 5));

      final Stopwatch stopwatch = Stopwatch()..start();
      await batch.cancel();
      stopwatch.stop();
      await subscription.cancel();
      final List<VideoBatchItem> items = await batch.done;

      expect(items[0].error, isA<NormalizationCancelled>());
      expect(items[1].error, isA<NormalizationCancelled>());
      expect(items[1].error!.details?['reason'], 'batch_cancelled');
      expect(normalizer.activeRequestIds, isEmpty);
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 5)));
      await harness.log(
        'batch cancel: stopped in ${stopwatch.elapsedMilliseconds} ms; '
        '${items.map((VideoBatchItem i) => i.error!.code).toList()}',
      );

      // The engine is free again.
      await harness.run(
        'h264_720p30_aac_gps.mp4',
        const Expectation(
          action: VideoNormalizationAction.remuxed,
          width: 1280,
          height: 720,
          frameRate: 30,
        ),
        label: 'after_batch_cancel',
      );
    }, timeout: _long);
  });
}
