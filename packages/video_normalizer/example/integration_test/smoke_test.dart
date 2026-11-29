// A small subset of normalize_test.dart for quick iteration and for checking
// another device or another consumer project: the example app's own screen,
// one transcode, one skip, one remux. See normalize_test.dart for the full
// suite.

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:video_normalizer/video_normalizer.dart';
import 'package:video_normalizer_example/main.dart' as example;

import 'support/harness.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final Harness harness = Harness();
  const Timeout long = Timeout(Duration(minutes: 15));

  tearDownAll(() => harness.uploadManifest('smoke_manifest.json'));

  testWidgets('capabilities', (WidgetTester tester) async {
    final VideoCapabilities capabilities = await harness.normalizer
        .capabilities();
    await harness.log('smoke capabilities: $capabilities');
    for (final VideoEncoderCapability encoder in capabilities.encoders) {
      await harness.log(
        '  encoder ${encoder.name} ${encoder.codec} hw=${encoder.isHardwareAccelerated} '
        'max=${encoder.maxWidth}x${encoder.maxHeight} levels=${encoder.maxLevelByProfile}',
      );
    }
    expect(capabilities.canEncodeH264, isTrue);
  });

  testWidgets('the example app starts and shows the capabilities', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const example.VideoNormalizerExampleApp());
    expect(find.text('Pick a video'), findsOneWidget);
    expect(find.text('Normalize'), findsOneWidget);

    // The dialog is filled from the real plugin, through the real channel.
    await tester.tap(find.byTooltip('Capabilities'));
    for (int i = 0; i < 100; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('Close').evaluate().isNotEmpty) {
        break;
      }
    }
    expect(find.textContaining('Backend: '), findsOneWidget);
    expect(find.textContaining('H.264 encoder: true'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.text('Close'), findsNothing);
  });

  testWidgets('transcode 1080p', (WidgetTester tester) async {
    await harness.run(
      'h264_1080p30_aac.mp4',
      const Expectation(
        action: VideoNormalizationAction.transcoded,
        width: 1280,
        height: 720,
        frameRate: 30,
      ),
      label: 'smoke_1080p',
    );
  }, timeout: long);

  testWidgets('skip compliant', (WidgetTester tester) async {
    await harness.run(
      'h264_720p30_aac_compliant.mp4',
      const Expectation(action: VideoNormalizationAction.skipped),
      label: 'smoke_compliant',
    );
  }, timeout: long);

  testWidgets('remux gps', (WidgetTester tester) async {
    await harness.run(
      'h264_720p30_aac_gps.mp4',
      const Expectation(
        action: VideoNormalizationAction.remuxed,
        width: 1280,
        height: 720,
        frameRate: 30,
      ),
      label: 'smoke_gps',
    );
  }, timeout: long);
}
