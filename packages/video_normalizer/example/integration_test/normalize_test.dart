// End-to-end tests that run the real native pipeline on a device or emulator.
//
//   python tool/fixture_server.py --clean        (on the development machine)
//   flutter drive --driver=test_driver/integration_test.dart \
//       --target=integration_test/normalize_test.dart -d emulator-5554
//   python tool/validate_output.py test_outputs/android
//
// Every output is checked twice: here, with the platform's own reader through
// the public API, and afterwards on the host with ffprobe.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:video_normalizer/video_normalizer.dart';

import 'support/harness.dart';
import 'support/hdr_cases.dart';
import 'support/test_io.dart' as io;

const String _applicationId = 'com.kidgenix.video_normalizer_example';
const Timeout _long = Timeout(Duration(minutes: 20));

const VideoNormalizationAction _transcoded =
    VideoNormalizationAction.transcoded;
const VideoNormalizationAction _remuxed = VideoNormalizationAction.remuxed;
const VideoNormalizationAction _skipped = VideoNormalizationAction.skipped;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final Harness harness = Harness();
  final VideoNormalizer normalizer = VideoNormalizer.instance;
  late VideoCapabilities capabilities;

  setUpAll(() async {
    capabilities = await normalizer.capabilities();
    await harness.log(
      '--- run started: ${DateTime.now().toIso8601String()} ---',
    );
    await harness.log('capabilities: $capabilities');
    await io.uploadText(
      fixtureServer,
      'capabilities.json',
      const JsonEncoder.withIndent('  ').convert(<String, Object?>{
        'platform': capabilities.platform,
        'osVersion': capabilities.osVersion,
        'backend': capabilities.backend,
        'canEncodeH264': capabilities.canEncodeH264,
        'canEncodeAac': capabilities.canEncodeAac,
        'maxEncodeWidth': capabilities.maxEncodeWidth,
        'maxEncodeHeight': capabilities.maxEncodeHeight,
        'hasHardwareH264Encoder': capabilities.hasHardwareH264Encoder,
        'supportsHdrToSdrToneMapping': capabilities.supportsHdrToSdrToneMapping,
        'hdrToneMappingDetail': capabilities.hdrToneMappingDetail,
        'encoders': <Map<String, Object?>>[
          for (final VideoEncoderCapability e in capabilities.encoders)
            <String, Object?>{
              'name': e.name,
              'codec': e.codec,
              'hardware': e.isHardwareAccelerated,
              'maxWidth': e.maxWidth,
              'maxHeight': e.maxHeight,
              'maxBitrate': e.maxBitrate,
              'maxInstances': e.maxInstances,
              'levels': <String, String>{
                for (final MapEntry<H264Profile, H264Level> l
                    in e.maxLevelByProfile.entries)
                  l.key.token: l.value.label,
              },
            },
        ],
      }),
    );
  });

  tearDownAll(() async {
    await harness.uploadManifest('manifest.json');
    await harness.log(
      '--- run finished: ${harness.records.length} records ---',
    );
  });

  group('capabilities', () {
    testWidgets('the platform reports an H.264 and an AAC encoder', (
      WidgetTester tester,
    ) async {
      expect(capabilities.isSupported, isTrue);
      expect(capabilities.canEncodeH264, isTrue);
      expect(capabilities.canEncodeAac, isTrue);
      expect(
        capabilities.encoders.where(
          (VideoEncoderCapability e) => e.codec == 'h264',
        ),
        isNotEmpty,
      );
      expect(capabilities.maxEncodeWidth, greaterThanOrEqualTo(1280));
      expect(capabilities.backend, isNotEmpty);
      expect(capabilities.supportsHdrToSdrToneMapping, isNotNull);
    });
  });

  group('P0 fixtures, Compatibility preset', () {
    testWidgets('h264_1080p30_aac: resolution reduction only', (
      WidgetTester tester,
    ) async {
      await harness.run(
        'h264_1080p30_aac.mp4',
        const Expectation(
          action: _transcoded,
          width: 1280,
          height: 720,
          frameRate: 30,
          reasons: <NormalizationReason>[
            NormalizationReason.resolutionTooLarge,
          ],
        ),
      );
    }, timeout: _long);

    testWidgets('android_hevc_4k60: 4K and frame-rate reduction', (
      WidgetTester tester,
    ) async {
      await harness.run(
        'android_hevc_4k60.mp4',
        const Expectation(
          action: _transcoded,
          width: 1280,
          height: 720,
          frameRate: 30,
          reasons: <NormalizationReason>[
            NormalizationReason.videoCodecNotH264,
            NormalizationReason.resolutionTooLarge,
            NormalizationReason.frameRateTooHigh,
          ],
        ),
      );
    }, timeout: _long);

    // iphone_hevc_hdr_portrait and vp9_hlg_10bit: HDR to SDR.
    declareHdrTests(harness, () => capabilities, timeout: _long);

    // dolby_vision_p8_hevc: the base layer goes to an HEVC decoder (Android).
    declareDolbyVisionTest(harness, () => capabilities, timeout: _long);

    testWidgets('h264_720p30_aac_compliant: Smart Skip skips', (
      WidgetTester tester,
    ) async {
      final VideoInput input = await io.loadFixture(
        fixtureServer,
        'h264_720p30_aac_compliant.mp4',
      );
      final VideoNormalizationResult result = await harness.run(
        'h264_720p30_aac_compliant.mp4',
        const Expectation(action: _skipped),
        input: input,
      );
      expect(result.decision.reasons, isEmpty);
      expect(result.output!.isSourceFile, isTrue);
      expect(result.settings, isNull);
      expect(result.outputInfo!.toMap(), result.sourceInfo.toMap());
      if (input is FileVideoInput) {
        expect(result.output!.path, input.path);
        // Releasing a skipped output must never delete the source.
        await result.output!.release();
        expect(io.fileExists(input.path), isTrue);
      }
    }, timeout: _long);

    testWidgets('h264_720p30_aac_gps: remuxed without the location atom', (
      WidgetTester tester,
    ) async {
      final VideoInput input = await io.loadFixture(
        fixtureServer,
        'h264_720p30_aac_gps.mp4',
      );
      final VideoInfo source = await normalizer.inspect(input);
      expect(
        source.hasLocationMetadata,
        isTrue,
        reason: 'the fixture carries a location',
      );

      final VideoNormalizationResult result = await harness.run(
        'h264_720p30_aac_gps.mp4',
        const Expectation(
          action: _remuxed,
          width: 1280,
          height: 720,
          frameRate: 30,
          reasons: <NormalizationReason>[NormalizationReason.metadataToStrip],
        ),
        input: input,
      );
      expect(result.decision.reasons, <NormalizationReason>[
        NormalizationReason.metadataToStrip,
      ]);
      expect(
        result.settings,
        isNull,
        reason: 'nothing is encoded when remuxing',
      );
      expect(result.outputInfo!.hasLocationMetadata, isFalse);
      // A remux copies the streams: the video is bit-for-bit the same size.
      expect(
        result.outputInfo!.videoBitrate,
        closeTo(source.videoBitrate!, source.videoBitrate! * 0.01),
      );
      expect(result.outputInfo!.videoLevel, source.videoLevel);
    }, timeout: _long);

    testWidgets('h264_720p30_aac_gps with MetadataPolicy.preserve is skipped', (
      WidgetTester tester,
    ) async {
      await harness.run(
        'h264_720p30_aac_gps.mp4',
        const Expectation(action: _skipped),
        label: 'h264_720p30_aac_gps.preserve',
        metadataPolicy: MetadataPolicy.preserve,
      );
    }, timeout: _long);
  });

  group('P1 fixtures, Compatibility preset', () {
    // AVFoundation does not read WebM. There, the same fixtures must fail
    // with a typed error instead of being transcoded.
    if (!io.readsWebm) {
      for (final String fixture in <String>[
        'vp9_1080p.webm',
        'vp8_720p.webm',
      ]) {
        testWidgets('$fixture is refused as an unsupported container', (
          WidgetTester tester,
        ) async {
          final VideoNormalizationException error = await harness
              .runExpectingError(fixture, 'unsupported_container');
          expect(error, isA<UnsupportedContainer>());
        }, timeout: _long);
      }
    }

    testWidgets('vp9_1080p.webm', skip: !io.readsWebm, (
      WidgetTester tester,
    ) async {
      await harness.run(
        'vp9_1080p.webm',
        const Expectation(
          action: _transcoded,
          width: 1280,
          height: 720,
          frameRate: 30,
          reasons: <NormalizationReason>[
            NormalizationReason.containerNotMp4,
            NormalizationReason.videoCodecNotH264,
            NormalizationReason.audioCodecNotAacLc,
          ],
        ),
      );
    }, timeout: _long);

    testWidgets('vp8_720p.webm', skip: !io.readsWebm, (
      WidgetTester tester,
    ) async {
      await harness.run(
        'vp8_720p.webm',
        const Expectation(
          action: _transcoded,
          width: 1280,
          height: 720,
          frameRate: 30,
        ),
      );
    }, timeout: _long);

    testWidgets('h264_720p_no_audio: stays without audio', (
      WidgetTester tester,
    ) async {
      await harness.run(
        'h264_720p_no_audio.mp4',
        const Expectation(
          action: _transcoded,
          width: 1280,
          height: 720,
          frameRate: 30,
          audio: 'none',
        ),
      );
    }, timeout: _long);

    testWidgets('h264_720p_pcm_audio.mov: PCM becomes AAC-LC', (
      WidgetTester tester,
    ) async {
      await harness.run(
        'h264_720p_pcm_audio.mov',
        const Expectation(
          action: _transcoded,
          width: 1280,
          height: 720,
          frameRate: 30,
          reasons: <NormalizationReason>[
            NormalizationReason.audioCodecNotAacLc,
          ],
        ),
      );
    }, timeout: _long);

    testWidgets('h264_720p_mono_44k1: mono 44.1 kHz is kept', (
      WidgetTester tester,
    ) async {
      await harness.run(
        'h264_720p_mono_44k1.mp4',
        const Expectation(
          action: _transcoded,
          width: 1280,
          height: 720,
          frameRate: 30,
          audioSampleRate: 44100,
          audioChannels: 1,
        ),
      );
    }, timeout: _long);

    testWidgets('h264_720p_aac51: 5.1 is mixed down to stereo', (
      WidgetTester tester,
    ) async {
      await harness.run(
        'h264_720p_aac51.mp4',
        const Expectation(
          action: _transcoded,
          width: 1280,
          height: 720,
          frameRate: 30,
          reasons: <NormalizationReason>[
            NormalizationReason.audioChannelsNotAllowed,
          ],
        ),
      );
    }, timeout: _long);

    testWidgets('h264_vfr: variable frame rate keeps its timing', (
      WidgetTester tester,
    ) async {
      final VideoNormalizationResult result = await harness.run(
        'h264_vfr.mp4',
        const Expectation(action: _transcoded, width: 1280, height: 720),
      );
      // 5 s at 30 fps plus 5 s at 15 fps: about 22.5 fps on average.
      expect(result.sourceInfo.isVariableFrameRate, isTrue);
      expect(
        result.outputInfo!.averageFrameRate,
        closeTo(result.sourceInfo.averageFrameRate!, 0.5),
      );
    }, timeout: _long);

    testWidgets('h264_4x3: 1440x1080 becomes 960x720', (
      WidgetTester tester,
    ) async {
      await harness.run(
        'h264_4x3.mp4',
        const Expectation(
          action: _transcoded,
          width: 960,
          height: 720,
          frameRate: 30,
        ),
      );
    }, timeout: _long);

    testWidgets('h264_21x9: 2560x1080 becomes 1280x540', (
      WidgetTester tester,
    ) async {
      await harness.run(
        'h264_21x9.mp4',
        const Expectation(
          action: _transcoded,
          width: 1280,
          height: 540,
          frameRate: 30,
        ),
      );
    }, timeout: _long);

    testWidgets('h264_1080p_rotate90: upright 720x1280', (
      WidgetTester tester,
    ) async {
      final VideoNormalizationResult result = await harness.run(
        'h264_1080p_rotate90.mp4',
        const Expectation(
          action: _transcoded,
          width: 720,
          height: 1280,
          frameRate: 30,
        ),
      );
      expect(result.sourceInfo.rotationDegrees, 90);
    }, timeout: _long);

    testWidgets('h264_1080p_rotate180: upright 1280x720', (
      WidgetTester tester,
    ) async {
      final VideoNormalizationResult result = await harness.run(
        'h264_1080p_rotate180.mp4',
        const Expectation(
          action: _transcoded,
          width: 1280,
          height: 720,
          frameRate: 30,
        ),
      );
      expect(result.sourceInfo.rotationDegrees, 180);
    }, timeout: _long);

    testWidgets('h264_720p30_aac_nofaststart: remuxed to fast-start', (
      WidgetTester tester,
    ) async {
      final VideoNormalizationResult result = await harness.run(
        'h264_720p30_aac_nofaststart.mp4',
        const Expectation(
          action: _remuxed,
          width: 1280,
          height: 720,
          frameRate: 30,
          reasons: <NormalizationReason>[NormalizationReason.notFastStart],
        ),
      );
      expect(result.sourceInfo.isFastStart, isFalse);
      expect(result.outputInfo!.isFastStart, isTrue);
    }, timeout: _long);
  });

  group('extra tracks', () {
    testWidgets(
      'h264_720p_extra_tracks: only the first video and audio track are kept',
      (WidgetTester tester) async {
        const String fixture = 'h264_720p_extra_tracks.mp4';
        final VideoInfo source = await normalizer.inspect(
          await io.loadFixture(fixtureServer, fixture),
        );
        await harness.log(
          'extra tracks: video ${source.videoTrackCount}, '
          'audio ${source.audioTrackCount}, other ${source.otherTrackCount}',
        );
        expect(source.videoTrackCount, 1);
        expect(source.audioTrackCount, 2);
        expect(source.otherTrackCount, greaterThanOrEqualTo(1));

        // Everything else about the file is compliant; the extra tracks
        // alone are the reason it is processed.
        final VideoNormalizationResult result = await harness.run(
          fixture,
          const Expectation(
            action: _transcoded,
            width: 1280,
            height: 720,
            frameRate: 30,
            reasons: <NormalizationReason>[NormalizationReason.extraTracks],
          ),
        );
        expect(result.decision.reasons, <NormalizationReason>[
          NormalizationReason.extraTracks,
        ]);
        expect(result.outputInfo!.videoTrackCount, 1);
        expect(result.outputInfo!.audioTrackCount, 1);
        expect(result.outputInfo!.otherTrackCount, 0);
      },
      timeout: _long,
    );
  });

  group('long recordings', () {
    // Media3's muxer can keep the index (moov) at the front of the file only
    // while it fits into 400 000 bytes, about seven minutes of video. The
    // plugin moves the index itself, so fast-start must hold for any length.
    // Eight minutes at 426x240 produce an index well beyond that limit.
    // Android: larger than the 400 000 bytes Media3 reserves for the index,
    // which is the case the relocation exists for. The web muxer writes a
    // more compact index (about 157 kB for these 14 400 frames); there the
    // check is that an index of that size sits in front of the media.
    const int largeIndex = kIsWeb ? 100000 : 400000;

    testWidgets('h264_240p_8min: remuxed, the large index is at the front', (
      WidgetTester tester,
    ) async {
      final VideoNormalizationResult result = await harness.run(
        'h264_240p_8min.mp4',
        const Expectation(
          action: _remuxed,
          width: 426,
          height: 240,
          frameRate: 30,
          minIndexBytes: largeIndex,
          reasons: <NormalizationReason>[NormalizationReason.notFastStart],
        ),
      );
      expect(result.sourceInfo.isFastStart, isFalse);
      expect(result.outputInfo!.isFastStart, isTrue);
      expect(result.outputInfo!.duration!.inSeconds, 480);
    }, timeout: _long);

    testWidgets('h264_240p_8min: transcoded, the large index is at the front', (
      WidgetTester tester,
    ) async {
      final VideoNormalizationResult result = await harness.run(
        'h264_240p_8min.mp4',
        const Expectation(
          action: _transcoded,
          width: 426,
          height: 240,
          frameRate: 30,
          minIndexBytes: largeIndex,
        ),
        label: 'h264_240p_8min.transcode',
        skipPolicy: SkipPolicy.alwaysTranscode,
      );
      expect(result.outputInfo!.isFastStart, isTrue);
      expect(result.outputInfo!.duration!.inSeconds, 480);
    }, timeout: _long);
  });

  group('error fixtures raise the documented typed error', () {
    Future<void> expectInvalid(String fixture, String reason) async {
      final VideoNormalizationException error = await harness.runExpectingError(
        fixture,
        'invalid_input',
      );
      expect(error, isA<InvalidInput>());
      expect(
        error.details?['reason'],
        reason,
        reason: '$fixture: ${error.message}',
      );
      expect(error.recoverable, isFalse);
    }

    testWidgets('empty.mp4 -> invalid_input (empty)', (
      WidgetTester tester,
    ) async {
      await expectInvalid('empty.mp4', 'empty');
    }, timeout: _long);

    testWidgets('notavideo.mp4 -> invalid_input (not_a_video)', (
      WidgetTester tester,
    ) async {
      await expectInvalid('notavideo.mp4', 'not_a_video');
    }, timeout: _long);

    testWidgets('truncated.mp4 -> invalid_input (truncated)', (
      WidgetTester tester,
    ) async {
      await expectInvalid('truncated.mp4', 'truncated');
    }, timeout: _long);

    testWidgets('truncated_faststart.mp4 -> invalid_input (truncated)', (
      WidgetTester tester,
    ) async {
      await expectInvalid('truncated_faststart.mp4', 'truncated');
    }, timeout: _long);

    testWidgets('a missing file -> invalid_input (not_found)', (
      WidgetTester tester,
    ) async {
      if (kIsWeb) {
        return;
      }
      final VideoNormalizationException error = await harness.runExpectingError(
        'does_not_exist.mp4',
        'invalid_input',
        input: const VideoInput.file(
          '/data/local/tmp/video_normalizer/does_not_exist.mp4',
        ),
      );
      expect(error.details?['reason'], 'not_found');
      // inspect() reports the same typed error.
      await expectLater(
        normalizer.inspect(
          const VideoInput.file(
            '/data/local/tmp/video_normalizer/does_not_exist.mp4',
          ),
        ),
        throwsA(isA<InvalidInput>()),
      );
    }, timeout: _long);

    testWidgets('a destination equal to the source is refused', (
      WidgetTester tester,
    ) async {
      if (kIsWeb) {
        return;
      }
      final String path = await io.downloadFixture(
        fixtureServer,
        'h264_1080p30_aac.mp4',
      );
      final int sizeBefore = io.fileSize(path);
      final VideoNormalizationException error = await harness.runExpectingError(
        'h264_1080p30_aac.mp4',
        'invalid_input',
        label: 'destination_is_source',
        input: VideoInput.file(path),
        destination: path,
      );
      expect(error.details?['reason'], 'destination_is_source');
      expect(
        io.fileSize(path),
        sizeBefore,
        reason: 'the source must be untouched',
      );
    }, timeout: _long);
  });

  group('skip policies', () {
    testWidgets('analyzeOnly decides and produces nothing', (
      WidgetTester tester,
    ) async {
      final VideoNormalizationResult result = await normalizer.normalize(
        VideoNormalizationRequest(
          input: await io.loadFixture(fixtureServer, 'android_hevc_4k60.mp4'),
          skipPolicy: SkipPolicy.analyzeOnly,
        ),
      );
      expect(result.output, isNull);
      expect(result.outputInfo, isNull);
      expect(result.action, _transcoded);
      expect((result.settings!.width, result.settings!.height), (1280, 720));
      expect(result.settings!.frameRate.decimationFactor, 2);
      expect(result.sourceInfo.videoCodec, VideoCodec.hevc);
      expect((result.sourceInfo.width, result.sourceInfo.height), (3840, 2160));
    }, timeout: _long);

    testWidgets('alwaysTranscode re-encodes a compliant source', (
      WidgetTester tester,
    ) async {
      await harness.run(
        'h264_720p30_aac_compliant.mp4',
        const Expectation(
          action: _transcoded,
          width: 1280,
          height: 720,
          frameRate: 30,
          reasons: <NormalizationReason>[NormalizationReason.forcedByPolicy],
        ),
        label: 'h264_720p30_aac_compliant.always',
        skipPolicy: SkipPolicy.alwaysTranscode,
      );
    }, timeout: _long);
  });

  group('files', () {
    testWidgets(
      'a caller-supplied destination is used and never deleted by release()',
      (WidgetTester tester) async {
        if (kIsWeb) {
          return;
        }
        final String source = await io.downloadFixture(
          fixtureServer,
          'h264_720p_no_audio.mp4',
        );
        final String destination =
            '${io.parentOf(source)}/custom_out/lesson.mp4';
        io.createFile(destination, bytes: 4); // An existing file is replaced.

        final VideoNormalizationResult result = await normalizer.normalize(
          VideoNormalizationRequest(
            input: VideoInput.file(source),
            destination: destination,
          ),
        );
        expect(result.action, _transcoded);
        expect(result.output!.path, destination);
        expect(io.fileExists(destination), isTrue);
        expect(io.fileSize(destination), result.output!.size);
        expect(io.fileSize(destination), greaterThan(1000));
        expect(
          io.fileExists('$destination.part'),
          isFalse,
          reason: 'no partial file is left behind',
        );

        await result.output!.release();
        expect(
          io.fileExists(destination),
          isTrue,
          reason: 'the destination belongs to the caller',
        );
        io.deleteFile(destination);
      },
      timeout: _long,
    );

    testWidgets(
      'cleanupTemporaryFiles removes leftovers but not live outputs',
      (WidgetTester tester) async {
        if (kIsWeb) {
          return;
        }
        final VideoNormalizationResult live = await normalizer.normalize(
          VideoNormalizationRequest(
            input: await io.loadFixture(
              fixtureServer,
              'h264_720p30_aac_gps.mp4',
            ),
          ),
        );
        final String livePath = live.output!.path!;
        final String directory = io.parentOf(livePath);
        io.createFile('$directory/killed-run.mp4.part');
        io.createFile('$directory/forgotten-output.mp4');

        final int removed = await normalizer.cleanupTemporaryFiles();
        expect(removed, 2);
        expect(io.fileExists('$directory/killed-run.mp4.part'), isFalse);
        expect(io.fileExists('$directory/forgotten-output.mp4'), isFalse);
        expect(
          io.fileExists(livePath),
          isTrue,
          reason: 'an output that was not released yet is kept',
        );

        await live.output!.release();
        expect(io.fileExists(livePath), isFalse);
        expect(await normalizer.cleanupTemporaryFiles(), 0);
      },
      timeout: _long,
    );

    testWidgets('content:// URIs are read without a path', (
      WidgetTester tester,
    ) async {
      if (!io.supportsContentUris) {
        return;
      }
      // Learn where the app's cache directory is from a real output.
      final VideoNormalizationResult probe = await normalizer.normalize(
        VideoNormalizationRequest(
          input: await io.loadFixture(fixtureServer, 'h264_720p30_aac_gps.mp4'),
        ),
      );
      final String cacheDirectory = io.parentOf(
        io.parentOf(probe.output!.path!),
      );
      await probe.output!.release();

      // 1. A source that needs transcoding.
      await io.downloadFixture(
        fixtureServer,
        'h264_1080p30_aac.mp4',
        intoDirectory: '$cacheDirectory/vn_content',
      );
      final VideoInput transcodeInput = VideoInput.contentUri(
        io.contentUriFor(_applicationId, 'vn_content/h264_1080p30_aac.mp4'),
      );
      final VideoInfo info = await normalizer.inspect(transcodeInput);
      expect(info.videoCodec, VideoCodec.h264);
      expect((info.width, info.height), (1920, 1080));
      expect(info.fileSize, isNotNull);
      expect(
        info.isFastStart,
        isTrue,
        reason: 'the box scan works through the file descriptor',
      );
      await harness.run(
        'h264_1080p30_aac.mp4',
        const Expectation(
          action: _transcoded,
          width: 1280,
          height: 720,
          frameRate: 30,
        ),
        label: 'h264_1080p30_aac.content_uri',
        input: transcodeInput,
        play: false,
      );

      // 2. A compliant source: skipped, and the output is the URI itself.
      await io.downloadFixture(
        fixtureServer,
        'h264_720p30_aac_compliant.mp4',
        intoDirectory: '$cacheDirectory/vn_content',
      );
      final VideoInput skipInput = VideoInput.contentUri(
        io.contentUriFor(
          _applicationId,
          'vn_content/h264_720p30_aac_compliant.mp4',
        ),
      );
      final VideoNormalizationResult skipped = await normalizer.normalize(
        VideoNormalizationRequest(input: skipInput),
      );
      expect(skipped.action, _skipped);
      expect(skipped.output!.isSourceFile, isTrue);
      expect(
        skipped.output!.path,
        isNull,
        reason: 'a content URI has no path, and none is invented',
      );
      expect((skipped.output! as FileVideoOutput).sourceInput, skipInput);

      // 3. A URI nobody serves.
      await expectLater(
        normalizer.inspect(
          VideoInput.contentUri(
            io.contentUriFor(_applicationId, 'vn_content/missing.mp4'),
          ),
        ),
        throwsA(isA<VideoNormalizationException>()),
      );
    }, timeout: _long);
  });

  group('cancellation', () {
    testWidgets('cancelling mid-transcode stops within 2 s and leaves no file', (
      WidgetTester tester,
    ) async {
      final VideoInput input = await io.loadFixture(
        fixtureServer,
        'h264_1080p_2min.mp4',
      );
      final VideoNormalizationRequest request = VideoNormalizationRequest(
        input: input,
      );
      final List<VideoProcessingProgress> events = <VideoProcessingProgress>[];
      final Completer<void> transcoding = Completer<void>();
      final StreamSubscription<VideoProcessingProgress> subscription =
          normalizer.progress(request.id).listen((
            VideoProcessingProgress progress,
          ) {
            events.add(progress);
            if (progress.stage == VideoProcessingStage.transcoding &&
                (progress.fraction ?? 0) > 0.03 &&
                !transcoding.isCompleted) {
              transcoding.complete();
            }
          });

      Object? failure;
      VideoNormalizationResult? result;
      final Future<void> running = normalizer
          .normalize(request)
          .then<void>(
            (VideoNormalizationResult r) {
              result = r;
            },
            onError: (Object e) {
              failure = e;
            },
          );

      await transcoding.future.timeout(const Duration(minutes: 5));
      expect(normalizer.activeRequestIds, contains(request.id));

      final Stopwatch stopwatch = Stopwatch()..start();
      final bool cancelled = await normalizer.cancel(request.id);
      stopwatch.stop();
      await running;
      await pumpEventQueue();
      await subscription.cancel();

      await harness.log(
        'cancellation: cancel() returned $cancelled after ${stopwatch.elapsedMilliseconds} ms '
        'at ${events.where((VideoProcessingProgress e) => e.fraction != null).last.fraction}',
      );
      expect(cancelled, isTrue);
      expect(result, isNull);
      expect(failure, isA<NormalizationCancelled>());
      expect(
        stopwatch.elapsed,
        lessThan(const Duration(seconds: 2)),
        reason: 'cancellation must complete within 2 s',
      );
      expect(events.last.stage, VideoProcessingStage.cancelled);
      expect(normalizer.activeRequestIds, isNot(contains(request.id)));

      // Nothing of the cancelled request may be left on disk.
      final String? directory = harness.managedDirectory;
      if (directory != null) {
        final List<String> leftovers = io
            .siblingsOf('$directory/x')
            .where((String name) => name.startsWith(request.id))
            .toList();
        expect(
          leftovers,
          isEmpty,
          reason: 'partial output of the cancelled request',
        );
      }

      // Cancelling again, or cancelling something unknown, is a no-op.
      expect(await normalizer.cancel(request.id), isFalse);
      expect(await normalizer.cancel('never-existed'), isFalse);

      // The engine is still usable afterwards.
      await harness.run(
        'h264_720p_no_audio.mp4',
        const Expectation(
          action: _transcoded,
          width: 1280,
          height: 720,
          frameRate: 30,
          audio: 'none',
        ),
        label: 'after_cancellation',
        play: false,
      );
    }, timeout: _long);
  });

  group('scheduling', () {
    testWidgets('two concurrent requests report separate progress', (
      WidgetTester tester,
    ) async {
      await normalizer.setMaxConcurrentJobs(2);
      try {
        final List<VideoNormalizationRequest> requests =
            <VideoNormalizationRequest>[
              VideoNormalizationRequest(
                input: await io.loadFixture(
                  fixtureServer,
                  'h264_1080p30_aac.mp4',
                ),
              ),
              VideoNormalizationRequest(
                input: await io.loadFixture(fixtureServer, 'h264_4x3.mp4'),
              ),
            ];
        final Map<String, List<VideoProcessingProgress>> events =
            <String, List<VideoProcessingProgress>>{};
        final Map<String, DateTime> firstTranscoding = <String, DateTime>{};
        final Map<String, DateTime> finished = <String, DateTime>{};
        for (final VideoNormalizationRequest request in requests) {
          events[request.id] = <VideoProcessingProgress>[];
          normalizer.progress(request.id).listen((
            VideoProcessingProgress progress,
          ) {
            events[request.id]!.add(progress);
            if (progress.stage == VideoProcessingStage.transcoding) {
              firstTranscoding.putIfAbsent(request.id, DateTime.now);
            }
          });
        }
        final List<VideoNormalizationResult> results = await Future.wait(
          <Future<VideoNormalizationResult>>[
            for (final VideoNormalizationRequest request in requests)
              normalizer.normalize(request).then((VideoNormalizationResult r) {
                finished[request.id] = DateTime.now();
                return r;
              }),
          ],
        );
        await pumpEventQueue();

        for (final VideoNormalizationRequest request in requests) {
          final List<VideoProcessingProgress> own = events[request.id]!;
          expect(
            own.every((VideoProcessingProgress p) => p.requestId == request.id),
            isTrue,
          );
          expect(
            own.where(
              (VideoProcessingProgress p) =>
                  p.stage == VideoProcessingStage.transcoding &&
                  p.fraction != null,
            ),
            isNotEmpty,
            reason: 'engine progress for ${request.id}',
          );
          expectProgress(own, request.id);
        }
        // With two slots the jobs overlap: each started before the other ended.
        final String a = requests[0].id;
        final String b = requests[1].id;
        expect(firstTranscoding[a]!.isBefore(finished[b]!), isTrue);
        expect(firstTranscoding[b]!.isBefore(finished[a]!), isTrue);

        expect(
          (results[0].outputInfo!.width, results[0].outputInfo!.height),
          (1280, 720),
        );
        expect(
          (results[1].outputInfo!.width, results[1].outputInfo!.height),
          (960, 720),
        );
        if (kIsWeb) {
          expect(results[0].output!.blob, isNot(same(results[1].output!.blob)));
        } else {
          expect(results[0].output!.path, isNot(results[1].output!.path));
        }
        for (final VideoNormalizationResult result in results) {
          await result.output!.release();
        }
        await harness.log(
          'concurrent: both jobs overlapped and reported their own progress',
        );
      } finally {
        await normalizer.setMaxConcurrentJobs(1);
      }
    }, timeout: _long);

    testWidgets('with one slot, requests run first-in first-out', (
      WidgetTester tester,
    ) async {
      await normalizer.setMaxConcurrentJobs(1);
      final VideoInput input = await io.loadFixture(
        fixtureServer,
        'h264_720p_no_audio.mp4',
      );
      final List<VideoNormalizationRequest> requests =
          <VideoNormalizationRequest>[
            for (int i = 0; i < 3; i++)
              VideoNormalizationRequest(id: 'fifo-$i', input: input),
          ];
      final List<String> order = <String>[];
      for (final VideoNormalizationRequest request in requests) {
        normalizer.progress(request.id).listen((
          VideoProcessingProgress progress,
        ) {
          if (progress.stage == VideoProcessingStage.transcoding &&
              !order.contains('start ${request.id}')) {
            order.add('start ${request.id}');
          }
        });
      }
      final List<VideoNormalizationResult> results = await Future.wait(
        <Future<VideoNormalizationResult>>[
          for (final VideoNormalizationRequest request in requests)
            normalizer.normalize(request).then((VideoNormalizationResult r) {
              order.add('end ${request.id}');
              return r;
            }),
        ],
      );
      await harness.log('fifo order: $order');
      expect(order, <String>[
        'start fifo-0',
        'end fifo-0',
        'start fifo-1',
        'end fifo-1',
        'start fifo-2',
        'end fifo-2',
      ]);
      for (final VideoNormalizationResult result in results) {
        await result.output!.release();
      }
    }, timeout: _long);
  });

  group('resources', () {
    testWidgets('20 sequential transcodes succeed and leave nothing behind', (
      WidgetTester tester,
    ) async {
      final VideoInput input = await io.loadFixture(
        fixtureServer,
        'h264_720p_no_audio.mp4',
      );
      final List<int> milliseconds = <int>[];
      String? directory;
      for (int i = 0; i < 20; i++) {
        final Stopwatch stopwatch = Stopwatch()..start();
        final VideoNormalizationResult result = await normalizer.normalize(
          VideoNormalizationRequest(id: 'seq-$i', input: input),
        );
        stopwatch.stop();
        milliseconds.add(stopwatch.elapsedMilliseconds);
        expect(result.action, _transcoded, reason: 'run $i');
        expect(
          (result.outputInfo!.width, result.outputInfo!.height),
          (1280, 720),
          reason: 'run $i',
        );
        final String? path = result.output!.path;
        if (path != null) {
          directory ??= io.parentOf(path);
        }
        await result.output!.release();
      }
      await harness.log('20 sequential transcodes, ms each: $milliseconds');
      if (directory != null) {
        expect(
          io.siblingsOf('$directory/x'),
          isEmpty,
          reason: 'no temp file may remain',
        );
      }
      expect(normalizer.activeRequestIds, isEmpty);
      // A leak of codec instances would make later runs fail or slow down
      // sharply. The host additionally inspects `dumpsys media.resource_manager`.
      final int firstHalf = milliseconds
          .take(10)
          .reduce((int a, int b) => a + b);
      final int secondHalf = milliseconds
          .skip(10)
          .reduce((int a, int b) => a + b);
      expect(
        secondHalf,
        lessThan(firstHalf * 2),
        reason: 'runs must not get progressively slower',
      );
    }, timeout: const Timeout(Duration(minutes: 40)));
  });
}
