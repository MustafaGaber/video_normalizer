// What only the web implementation has: the capability gate, the dedicated
// worker and its lifetime, the encoder configuration, frame accounting.
//
//   python tool/fixture_server.py                (on the development machine)
//   chromedriver --port=4444
//   flutter drive -d chrome --driver=test_driver/integration_test.dart \
//       --target=integration_test/web_test.dart
//   python tool/validate_output.py test_outputs/web --manifest web_manifest.json
//
// See docs/WEB_BROWSERS.md.

import 'dart:async';
import 'dart:js_interop';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:video_normalizer/video_normalizer.dart';
import 'package:video_normalizer_platform_interface/video_normalizer_platform_interface.dart'
    show VideoNormalizerPlatform;
import 'package:video_normalizer_web/video_normalizer_web.dart';
import 'package:web/web.dart' as web;

import 'support/harness.dart';
import 'support/test_io.dart' as io;

extension type _Performance._(JSObject _) implements JSObject {
  external _Memory? get memory;
}

extension type _Memory._(JSObject _) implements JSObject {
  external double get usedJSHeapSize;
}

/// The page's JavaScript heap in bytes, or null where the browser does not
/// report it. Workers do not expose `performance.memory`.
int? pageHeapBytes() =>
    _Performance._(web.window.performance).memory?.usedJSHeapSize.round();

/// A browser without the WebCodecs classes, as Firefox ESR or Safari 15.
class _BrowserWithoutWebCodecs implements BrowserEnvironment {
  int encoderQueries = 0;

  @override
  bool get isSecureContext => true;
  @override
  bool get hasWorker => true;
  @override
  bool get hasVideoDecoder => false;
  @override
  bool get hasVideoEncoder => false;
  @override
  bool get hasAudioEncoder => false;
  @override
  bool get hasOffscreenCanvas => true;
  @override
  bool get isChromium => false;
  @override
  String? get browserDescription => 'Mozilla/5.0 Gecko/20100101 Firefox/115.0';

  @override
  Future<bool> supportsVideoEncoder(Map<String, Object?> config) async {
    encoderQueries++;
    return false;
  }

  @override
  Future<bool> supportsAudioEncoder(Map<String, Object?> config) async {
    encoderQueries++;
    return false;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  if (!kIsWeb) {
    testWidgets('web-only suite', (WidgetTester tester) async {}, skip: true);
    return;
  }

  final Harness harness = Harness();
  const Timeout long = Timeout(Duration(minutes: 20));
  final VideoNormalizerWeb platform =
      VideoNormalizerPlatform.instance as VideoNormalizerWeb;

  setUpAll(() => harness.log('--- web run started ---'));
  tearDownAll(() async {
    await harness.uploadManifest('web_manifest.json');
    await harness.log('--- web run finished ---');
  });

  testWidgets(
    'a browser without WebCodecs gets browser_capability_missing before any work starts',
    (WidgetTester tester) async {
      final _BrowserWithoutWebCodecs browser = _BrowserWithoutWebCodecs();
      final VideoNormalizer normalizer = VideoNormalizer.withPlatform(
        VideoNormalizerWeb(environment: browser),
      );
      final VideoCapabilities capabilities = await normalizer.capabilities();
      expect(capabilities.isSupported, isFalse);
      expect(capabilities.isChromium, isFalse);

      final VideoNormalizationRequest request = VideoNormalizationRequest(
        input: await io.loadFixture(fixtureServer, 'h264_1080p30_aac.mp4'),
      );
      final List<VideoProcessingStage> stages = <VideoProcessingStage>[];
      final StreamSubscription<VideoProcessingProgress> subscription =
          normalizer
              .progress(request.id)
              .listen((VideoProcessingProgress p) => stages.add(p.stage));
      final int workersBefore = VideoNormalizerWeb.activeWorkerCount;

      BrowserCapabilityError? error;
      try {
        await normalizer.normalize(request);
      } on BrowserCapabilityError catch (e) {
        error = e;
      }
      await pumpEventQueue();
      await subscription.cancel();

      expect(error, isNotNull, reason: 'normalize() must fail');
      expect(error!.code, 'browser_capability_missing');
      expect(error.platform, 'web');
      expect(
        error.missing,
        containsAll(<String>['VideoDecoder', 'VideoEncoder', 'AudioEncoder']),
      );
      expect(error.message, contains('VideoEncoder'));
      // Nothing was analyzed, no worker was started, no encoder was asked.
      expect(stages, <VideoProcessingStage>[
        VideoProcessingStage.initializing,
        VideoProcessingStage.failed,
      ]);
      expect(VideoNormalizerWeb.activeWorkerCount, workersBefore);
      expect(browser.encoderQueries, 0);
      await harness.log(
        'no-webcodecs browser: ${error.code}, missing ${error.missing}',
      );
    },
  );

  testWidgets(
    'a transcode runs in one worker, which is terminated; every frame is closed',
    (WidgetTester tester) async {
      expect(VideoNormalizerWeb.activeWorkerCount, 0);
      final List<WebJobReport> reports = <WebJobReport>[];
      final StreamSubscription<WebJobReport> subscription = platform.jobReports
          .listen(reports.add);
      int peakWorkers = 0;
      final Timer sampler = Timer.periodic(
        const Duration(milliseconds: 50),
        (_) => peakWorkers = VideoNormalizerWeb.activeWorkerCount > peakWorkers
            ? VideoNormalizerWeb.activeWorkerCount
            : peakWorkers,
      );

      final VideoNormalizationResult result = await harness.run(
        'h264_1080p30_aac.mp4',
        const Expectation(
          action: VideoNormalizationAction.transcoded,
          width: 1280,
          height: 720,
          frameRate: 30,
        ),
        label: 'web_worker_1080p',
      );
      sampler.cancel();
      await pumpEventQueue();
      await subscription.cancel();

      expect(peakWorkers, 1, reason: 'exactly one worker at a time');
      expect(VideoNormalizerWeb.activeWorkerCount, 0);
      expect(reports, hasLength(1));
      final WebJobReport report = reports.single;
      expect(report.requestId, result.requestId);
      expect(report.workerTerminated, isTrue);

      final Map<String, Object?> statistics = report.statistics;
      await harness.log('web_worker_1080p statistics: $statistics');
      expect(statistics['videoFramesDecoded'], 300);
      expect(statistics['videoFramesEncoded'], 300);
      expect(statistics['videoFramesDropped'], 0);
      expect(statistics['videoPacketsWritten'], 300);
      expect(statistics['openVideoFrames'], 0);
      expect(statistics['openAudioSamples'], 0);
      expect(statistics['usedCanvas'], isTrue, reason: '1080p is scaled');
      expect(
        statistics['mediabunnyVersion'],
        VideoNormalizerWeb.mediabunnyVersion,
      );

      // The encoder was configured exactly as documented.
      final Map<String, Object?> config =
          statistics['videoEncoderConfig']! as Map<String, Object?>;
      expect(config['codec'], 'avc1.4D001F');
      expect(config['width'], 1280);
      expect(config['height'], 720);
      expect(config['latencyMode'], 'quality');
      expect(config['hardwareAcceleration'], 'no-preference');
      expect(config['avc'], <String, Object?>{'format': 'avc'});
      expect(config['bitrate'], result.settings!.videoBitrate);
      expect(config['framerate'], closeTo(30, 0.01));
      // Audio was copied, so no audio encoder was configured.
      expect(statistics['audioEncoderConfig'], isNull);
    },
    timeout: long,
  );

  testWidgets('audio that is re-encoded uses AAC-LC as configured', (
    WidgetTester tester,
  ) async {
    await harness.run(
      'h264_720p_pcm_audio.mov',
      const Expectation(
        action: VideoNormalizationAction.transcoded,
        width: 1280,
        height: 720,
        frameRate: 30,
      ),
      label: 'web_pcm_audio',
    );
    final Map<String, Object?> statistics = platform.lastJobReport!.statistics;
    final Map<String, Object?> config =
        statistics['audioEncoderConfig']! as Map<String, Object?>;
    await harness.log('web_pcm_audio audio encoder: $config');
    expect(config['codec'], 'mp4a.40.2');
    expect(config['sampleRate'], 48000);
    expect(config['numberOfChannels'], 2);
    expect(config['bitrate'], 128000);
    expect(statistics['openAudioSamples'], 0);
    expect(statistics['openVideoFrames'], 0);
    expect(
      statistics['usedCanvas'],
      isFalse,
      reason: '720p BT.709 goes straight from the decoder to the encoder',
    );
  }, timeout: long);

  testWidgets(
    'a 2-minute 1080p source: no frame is left open and the page heap stays under the ceiling',
    (WidgetTester tester) async {
      const int ceilingBytes = 96 * 1024 * 1024;
      final int? before = pageHeapBytes();
      int? peak = before;
      int samples = 0;
      final Timer sampler = Timer.periodic(const Duration(milliseconds: 500), (
        _,
      ) {
        final int? now = pageHeapBytes();
        samples++;
        if (now != null && (peak == null || now > peak!)) {
          peak = now;
        }
      });
      final Stopwatch stopwatch = Stopwatch()..start();
      await harness.run(
        'h264_1080p_2min.mp4',
        const Expectation(
          action: VideoNormalizationAction.transcoded,
          width: 1280,
          height: 720,
          frameRate: 30,
        ),
        label: 'web_2min',
        play: false,
      );
      stopwatch.stop();
      sampler.cancel();

      final Map<String, Object?> statistics =
          platform.lastJobReport!.statistics;
      await harness.log(
        'web_2min: ${stopwatch.elapsedMilliseconds} ms, page heap before $before, '
        'peak $peak ($samples samples), statistics $statistics',
      );
      expect(statistics['videoFramesDecoded'], 3600);
      expect(statistics['videoFramesEncoded'], 3600);
      expect(statistics['openVideoFrames'], 0);
      expect(statistics['openAudioSamples'], 0);
      expect(VideoNormalizerWeb.activeWorkerCount, 0);
      expect(before, isNotNull, reason: 'Chromium reports performance.memory');
      expect(
        peak! - before!,
        lessThan(ceilingBytes),
        reason: 'the page heap grew by ${peak! - before} bytes',
      );
    },
    timeout: long,
  );

  testWidgets('cancelling terminates the worker', (WidgetTester tester) async {
    final VideoNormalizationRequest request = VideoNormalizationRequest(
      input: await io.loadFixture(fixtureServer, 'h264_1080p_2min.mp4'),
    );
    final Completer<void> transcoding = Completer<void>();
    final StreamSubscription<VideoProcessingProgress> subscription = harness
        .normalizer
        .progress(request.id)
        .listen((VideoProcessingProgress p) {
          if (p.stage == VideoProcessingStage.transcoding &&
              (p.fraction ?? 0) > 0.02 &&
              !transcoding.isCompleted) {
            transcoding.complete();
          }
        });
    final Future<VideoNormalizationResult> running = harness.normalizer
        .normalize(request);
    Object? outcome;
    unawaited(
      running.then<void>(
        (VideoNormalizationResult r) => outcome = r,
        onError: (Object e) => outcome = e,
      ),
    );
    await transcoding.future.timeout(const Duration(minutes: 2));
    expect(VideoNormalizerWeb.activeWorkerCount, 1);

    final Stopwatch stopwatch = Stopwatch()..start();
    expect(await harness.normalizer.cancel(request.id), isTrue);
    stopwatch.stop();
    await pumpEventQueue();
    await subscription.cancel();

    await harness.log(
      'web cancel: stopped in ${stopwatch.elapsedMilliseconds} ms',
    );
    expect(outcome, isA<NormalizationCancelled>());
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 3)));
    expect(VideoNormalizerWeb.activeWorkerCount, 0);
  }, timeout: long);

  testWidgets('a destination path is refused: the output is a Blob', (
    WidgetTester tester,
  ) async {
    final VideoNormalizationException error = await harness.runExpectingError(
      'h264_1080p30_aac.mp4',
      'invalid_input',
      label: 'web_destination',
      destination: '/tmp/out.mp4',
    );
    expect(error.details?['reason'], 'destination_unsupported');
    expect(VideoNormalizerWeb.activeWorkerCount, 0);
  });
}
