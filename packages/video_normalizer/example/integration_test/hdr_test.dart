// Only the HDR cases of the suite, for a quick check of tone mapping on a
// device that can do it.
//
//   python tool/fixture_server.py                (on the development machine)
//   flutter drive --driver=test_driver/integration_test.dart \
//       --target=integration_test/hdr_test.dart -d <device>
//   python tool/validate_output.py test_outputs/android --manifest hdr_manifest.json
//
// See docs/handoff/ANDROID_DEVICES.md, T2.

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:video_normalizer/video_normalizer.dart';

import 'support/harness.dart';
import 'support/hdr_cases.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final Harness harness = Harness();
  late VideoCapabilities capabilities;

  setUpAll(() async {
    capabilities = await harness.normalizer.capabilities();
    await harness.log(
      '--- HDR run started: tone mapping '
      '${capabilities.supportsHdrToSdrToneMapping} '
      '(${capabilities.hdrToneMappingDetail}) ---',
    );
  });

  tearDownAll(() async {
    await harness.uploadManifest('hdr_manifest.json');
    await harness.log('--- HDR run finished ---');
  });

  declareHdrTests(harness, () => capabilities);
  declareDolbyVisionTest(harness, () => capabilities);
}
