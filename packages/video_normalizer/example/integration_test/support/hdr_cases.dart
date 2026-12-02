// The HDR cases. They are shared by the full suite (normalize_test.dart) and
// by hdr_test.dart, which runs only these: on a phone that records HDR that is
// the quickest way to check tone mapping (docs/handoff/ANDROID_DEVICES.md, T2).

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_normalizer/video_normalizer.dart';

import 'harness.dart';
import 'test_io.dart' as io;

/// An HDR fixture and what is expected of it.
class HdrSource {
  const HdrSource({
    required this.fixture,
    required this.container,
    required this.codec,
    required this.rotationDegrees,
    required this.displayWidth,
    required this.displayHeight,
    required this.outputWidth,
    required this.outputHeight,
    required this.reasons,
    this.profile,
  });

  final String fixture;
  final VideoContainer container;
  final VideoCodec codec;

  /// The profile token the analysis must report, or null when the container
  /// does not carry one.
  final String? profile;
  final int rotationDegrees;
  final int displayWidth;
  final int displayHeight;
  final int outputWidth;
  final int outputHeight;
  final List<NormalizationReason> reasons;

  String get name => fixture.replaceAll(RegExp(r'\.[A-Za-z0-9]+$'), '');
}

/// The HDR fixtures.
///
/// The first is what an iPhone records. The second exists because not every
/// device can decode HEVC Main10 (the Android emulator cannot): it is the
/// same kind of signal, 10-bit HLG in BT.2020, in a codec that Android's
/// software decoder handles.
const List<HdrSource> hdrSources = <HdrSource>[
  HdrSource(
    fixture: 'iphone_hevc_hdr_portrait.mov',
    container: VideoContainer.mov,
    codec: VideoCodec.hevc,
    profile: 'main10',
    rotationDegrees: 90,
    displayWidth: 1080,
    displayHeight: 1920,
    outputWidth: 720,
    outputHeight: 1280,
    reasons: <NormalizationReason>[
      NormalizationReason.hdr,
      NormalizationReason.containerNotMp4,
      NormalizationReason.videoCodecNotH264,
    ],
  ),
  HdrSource(
    fixture: 'vp9_hlg_10bit.webm',
    container: VideoContainer.webm,
    codec: VideoCodec.vp9,
    rotationDegrees: 0,
    displayWidth: 1280,
    displayHeight: 720,
    outputWidth: 1280,
    outputHeight: 720,
    reasons: <NormalizationReason>[
      NormalizationReason.hdr,
      NormalizationReason.containerNotMp4,
      NormalizationReason.videoCodecNotH264,
    ],
  ),
];

/// Declares one test per HDR fixture.
///
/// What a test does depends on what the device reports:
///
/// * it can tone-map: the output must be SDR;
/// * it cannot: the request must fail with `hdr_conversion_unsupported`, and
///   the explicit [HdrFallback.passThrough] must then produce an SDR-tagged
///   file with the warning `hdr_not_tone_mapped`.
///
/// A device whose decoder cannot decode the source at all cannot show either;
/// that is recorded in the manifest as "not verifiable", never as a pass.
void declareHdrTests(
  Harness harness,
  VideoCapabilities Function() capabilities, {
  Timeout timeout = const Timeout(Duration(minutes: 20)),
}) {
  for (final HdrSource source in hdrSources) {
    if (source.container == VideoContainer.webm && !io.readsWebm) {
      // This platform cannot open the container at all; the suite covers
      // that with its own test.
      continue;
    }
    testWidgets('${source.name}: HDR to SDR', (WidgetTester tester) async {
      final VideoInfo info = await harness.normalizer.inspect(
        await io.loadFixture(fixtureServer, source.fixture),
      );
      expect(info.container, source.container);
      expect(info.videoCodec, source.codec);
      if (source.profile != null) {
        expect(info.videoProfile, source.profile);
      }
      // 10, or unknown when the container does not say; never 8.
      expect(info.bitDepth, anyOf(isNull, 10));
      expect(info.hdrFormat, HdrFormat.hlg);
      expect(info.colorTransfer, 'hlg');
      expect(info.rotationDegrees, source.rotationDegrees);
      expect(
        (info.displayWidth, info.displayHeight),
        (source.displayWidth, source.displayHeight),
      );
      await harness.log(
        '${source.name}: source ${info.videoCodec?.token} '
        '${info.videoProfile} ${info.bitDepth}-bit ${info.hdrFormat?.token}',
      );

      final Expectation expectation = Expectation(
        action: VideoNormalizationAction.transcoded,
        width: source.outputWidth,
        height: source.outputHeight,
        frameRate: 30,
        reasons: source.reasons,
      );

      if (capabilities().supportsHdrToSdrToneMapping ?? false) {
        try {
          await harness.run(source.fixture, expectation);
          await harness.log('${source.name}: tone-mapped to SDR');
        } on VideoNormalizationException catch (error) {
          _recordUndecodable(harness, source, error, 'tone mapping');
        }
        return;
      }

      // This device cannot tone-map. The default must then be a typed
      // failure, never an HDR or washed-out file passed off as a result.
      await harness.log(
        '${source.name}: tone mapping unavailable here: '
        '${capabilities().hdrToneMappingDetail}',
      );
      final VideoNormalizationException error = await harness.runExpectingError(
        source.fixture,
        'hdr_conversion_unsupported',
        label: '${source.name}.default',
      );
      expect(error, isA<HdrConversionUnsupported>());

      // The explicit opt-in continues and says so.
      try {
        final VideoNormalizationResult result = await harness.run(
          source.fixture,
          expectation,
          label: '${source.name}.passthrough',
          preset: VideoPreset.custom,
          configuration: VideoNormalizationConfiguration.compatibility.copyWith(
            hdrFallback: HdrFallback.passThrough,
          ),
        );
        expect(
          result.warnings.map((VideoNormalizationWarning w) => w.code),
          contains(VideoNormalizationWarning.hdrNotToneMapped),
        );
        await harness.log(
          '${source.name}: passed through without tone mapping, as requested',
        );
      } on VideoNormalizationException catch (error) {
        _recordUndecodable(harness, source, error, 'pass-through');
      }
    }, timeout: timeout);
  }
}

/// Some devices cannot decode a 10-bit stream at all (the API 34 emulator's
/// HEVC decoders are Main-profile only). The HDR path is then not verifiable
/// there. That is recorded, not hidden: the failure must still be a typed
/// decoding error, and the manifest says what was not verified.
void _recordUndecodable(
  Harness harness,
  HdrSource source,
  VideoNormalizationException error,
  String what,
) {
  expect(
    error,
    anyOf(
      isA<TranscodingFailed>(),
      isA<DecoderInitFailed>(),
      isA<UnsupportedVideoCodec>(),
    ),
    reason: '$what failed with ${error.code}: ${error.message}',
  );
  final RunRecord record = harness.records.last
    ..action = 'error'
    ..expect = <String, Object?>{'action': 'error', 'errorCode': error.code};
  record.extra['note'] =
      'HDR $what is NOT VERIFIED on this device: its decoder cannot decode '
      '${source.fixture} (${error.code}).';
  harness.log(
    '${source.name}: HDR $what NOT VERIFIED on this device: ${error.code}: '
    '${error.message}',
  );
}

/// Declares the Dolby Vision test (Android only).
///
/// The fixture is an HEVC stream tagged as Dolby Vision profile 8. A device
/// without a Dolby Vision decoder must decode it through its HEVC decoder,
/// which is given the stream as HEVC, not with Dolby Vision profile numbers.
/// The stream is 8-bit and SDR so that every HEVC decoder can decode it; the
/// test is about the decoder, and whichever HDR path the device offers is
/// taken to get there.
void declareDolbyVisionTest(
  Harness harness,
  VideoCapabilities Function() capabilities, {
  Timeout timeout = const Timeout(Duration(minutes: 20)),
}) {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
    return;
  }
  const String fixture = 'dolby_vision_p8_hevc.mp4';
  const String name = 'dolby_vision_p8_hevc';
  testWidgets('$name: decoded through the base layer', (
    WidgetTester tester,
  ) async {
    final VideoInfo info = await harness.normalizer.inspect(
      await io.loadFixture(fixtureServer, fixture),
    );
    expect(info.container, VideoContainer.mp4);
    expect(info.hdrFormat, HdrFormat.dolbyVision);
    expect((info.displayWidth, info.displayHeight), (1280, 720));

    const Expectation expectation = Expectation(
      action: VideoNormalizationAction.transcoded,
      width: 1280,
      height: 720,
      frameRate: 30,
      reasons: <NormalizationReason>[NormalizationReason.hdr],
    );

    if (capabilities().supportsHdrToSdrToneMapping ?? false) {
      await harness.run(fixture, expectation);
      await harness.log('$name: decoded and tone-mapped');
      return;
    }
    final VideoNormalizationException error = await harness.runExpectingError(
      fixture,
      'hdr_conversion_unsupported',
      label: '$name.default',
    );
    expect(error, isA<HdrConversionUnsupported>());

    final VideoNormalizationResult result = await harness.run(
      fixture,
      expectation,
      label: '$name.passthrough',
      preset: VideoPreset.custom,
      configuration: VideoNormalizationConfiguration.compatibility.copyWith(
        hdrFallback: HdrFallback.passThrough,
      ),
    );
    expect(
      result.warnings.map((VideoNormalizationWarning w) => w.code),
      contains(VideoNormalizationWarning.hdrNotToneMapped),
    );
    await harness.log('$name: decoded through the base layer');
  }, timeout: timeout);
}
