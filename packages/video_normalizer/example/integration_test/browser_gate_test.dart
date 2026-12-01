// The capability gate, in whatever browser this runs in: a browser is either
// able to normalize a video, or it is refused before any work starts.
//
//   flutter drive -d chrome --driver=test_driver/integration_test.dart \
//       --target=integration_test/browser_gate_test.dart
//   flutter drive -d web-server --browser-name=firefox --driver-port=4445 \
//       --driver=test_driver/integration_test.dart \
//       --target=integration_test/browser_gate_test.dart --dart-define=OUTPUT_LABEL=web-firefox
//
// See docs/WEB_BROWSERS.md and docs/handoff/BROWSERS.md.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:video_normalizer/video_normalizer.dart';

import 'support/harness.dart';
import 'support/test_io.dart' as io;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  if (!kIsWeb) {
    testWidgets('web-only suite', (WidgetTester tester) async {}, skip: true);
    return;
  }

  final Harness harness = Harness();
  tearDownAll(() => harness.uploadManifest('gate_manifest.json'));

  testWidgets('this browser normalizes a video, or is refused up front', (
    WidgetTester tester,
  ) async {
    final VideoCapabilities capabilities = await harness.normalizer
        .capabilities();
    await harness.log(
      'gate: ${capabilities.osVersion}; chromium ${capabilities.isChromium}; '
      'secure ${capabilities.isSecureContext}; workers ${capabilities.supportsWorkers}; '
      'webcodecs ${capabilities.supportsWebCodecs}; h264 ${capabilities.canEncodeH264}; '
      'aac ${capabilities.canEncodeAac}; missing ${capabilities.missingCapabilities}',
    );
    expect(capabilities.platform, 'web');
    expect(capabilities.isSupported, capabilities.missingCapabilities.isEmpty);

    if (capabilities.isSupported) {
      await harness.run(
        'h264_1080p30_aac.mp4',
        const Expectation(
          action: VideoNormalizationAction.transcoded,
          width: 1280,
          height: 720,
          frameRate: 30,
        ),
        label: 'gate_1080p',
      );
      await harness.log('gate: supported; a 1080p source was normalized');
      return;
    }

    final VideoNormalizationRequest request = VideoNormalizationRequest(
      input: await io.loadFixture(fixtureServer, 'h264_1080p30_aac.mp4'),
    );
    final List<VideoProcessingStage> stages = <VideoProcessingStage>[];
    final StreamSubscription<VideoProcessingProgress> subscription = harness
        .normalizer
        .progress(request.id)
        .listen((VideoProcessingProgress p) => stages.add(p.stage));
    BrowserCapabilityError? error;
    try {
      await harness.normalizer.normalize(request);
    } on BrowserCapabilityError catch (e) {
      error = e;
    }
    await pumpEventQueue();
    await subscription.cancel();

    expect(error, isNotNull, reason: 'an unsupported browser must be refused');
    expect(error!.code, 'browser_capability_missing');
    expect(error.missing, capabilities.missingCapabilities);
    expect(error.missing, isNotEmpty);
    // Refused before anything was analyzed.
    expect(stages, <VideoProcessingStage>[
      VideoProcessingStage.initializing,
      VideoProcessingStage.failed,
    ]);
    await harness.log(
      'gate: refused with ${error.code} before any work: ${error.message}',
    );
  }, timeout: const Timeout(Duration(minutes: 10)));
}
