import 'package:flutter_test/flutter_test.dart';
import 'package:video_normalizer_platform_interface/video_normalizer_platform_interface.dart';

import 'support/info.dart';

void main() {
  group('VideoNormalizationRequest', () {
    const VideoInput input = VideoInput.file('/videos/lesson.mov');

    test('defaults', () {
      final VideoNormalizationRequest request = VideoNormalizationRequest(
        input: input,
      );
      expect(request.preset, VideoPreset.compatibility);
      expect(
        request.configuration,
        VideoNormalizationConfiguration.compatibility,
      );
      expect(request.skipPolicy, SkipPolicy.skipWhenCompliant);
      expect(request.metadataPolicy, MetadataPolicy.stripLocation);
      expect(request.targetSizeBytes, isNull);
      expect(request.destination, isNull);
      expect(request.timeout, isNull);
      expect(request.id, isNotEmpty);
    });

    test('generated ids are unique and safe to use in file names', () {
      final Set<String> ids = <String>{
        for (int i = 0; i < 2000; i++)
          VideoNormalizationRequest(input: input).id,
      };
      expect(ids, hasLength(2000));
      for (final String id in ids) {
        expect(id, matches(RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$')));
      }
    });

    test('a preset resolves to its configuration', () {
      expect(
        VideoNormalizationRequest(
          input: input,
          preset: VideoPreset.highQuality,
        ).configuration,
        VideoNormalizationConfiguration.highQuality,
      );
      expect(
        VideoNormalizationRequest(
          input: input,
          preset: VideoPreset.balanced,
        ).configuration,
        VideoNormalizationConfiguration.balanced,
      );
    });

    test('custom requires a configuration, and only custom accepts one', () {
      final VideoNormalizationConfiguration custom =
          VideoNormalizationConfiguration.balanced.copyWith(maxFrameRate: 25);
      expect(
        VideoNormalizationRequest(
          input: input,
          preset: VideoPreset.custom,
          configuration: custom,
        ).configuration,
        custom,
      );
      expect(
        () =>
            VideoNormalizationRequest(input: input, preset: VideoPreset.custom),
        throwsArgumentError,
      );
      expect(
        () => VideoNormalizationRequest(input: input, configuration: custom),
        throwsArgumentError,
      );
    });

    test('ids that cannot be part of a file name are rejected', () {
      for (final String id in <String>[
        '',
        'a/b',
        '../x',
        'with space',
        '.hidden',
        'x' * 65,
        'a:b',
      ]) {
        expect(
          () => VideoNormalizationRequest(id: id, input: input),
          throwsArgumentError,
          reason: '"$id"',
        );
      }
      expect(
        VideoNormalizationRequest(id: 'upload-42_v1.final', input: input).id,
        'upload-42_v1.final',
      );
    });

    test('non-positive target sizes and timeouts and an empty destination are rejected', () {
      expect(
        () => VideoNormalizationRequest(input: input, targetSizeBytes: 0),
        throwsArgumentError,
      );
      expect(
        () => VideoNormalizationRequest(input: input, targetSizeBytes: -5),
        throwsArgumentError,
      );
      expect(
        () => VideoNormalizationRequest(input: input, timeout: Duration.zero),
        throwsArgumentError,
      );
      expect(
        () => VideoNormalizationRequest(input: input, destination: ''),
        throwsArgumentError,
      );
    });
  });

  group('VideoInput', () {
    test('value equality for path and URI inputs', () {
      expect(const VideoInput.file('/a.mp4'), const VideoInput.file('/a.mp4'));
      expect(
        const VideoInput.file('/a.mp4'),
        isNot(const VideoInput.file('/b.mp4')),
      );
      expect(
        const VideoInput.contentUri('content://media/1'),
        const VideoInput.contentUri('content://media/1'),
      );
      expect(
        const VideoInput.fileUrl('file:///a.mov'),
        const VideoInput.fileUrl('file:///a.mov'),
      );
      // Same string, different kind: not equal.
      expect(
        const VideoInput.file('x'),
        isNot(const VideoInput.contentUri('x')),
      );
      expect(
        const VideoInput.file('/a.mp4').hashCode,
        const VideoInput.file('/a.mp4').hashCode,
      );
    });

    test('descriptions name the source', () {
      expect(const VideoInput.file('/a.mp4').description, '/a.mp4');
      expect(
        const VideoInput.contentUri('content://media/1').description,
        'content://media/1',
      );
      expect(
        const VideoInput.fileUrl('file:///a.mov').description,
        'file:///a.mov',
      );
    });

    test('the hierarchy is sealed', () {
      String kind(VideoInput input) => switch (input) {
        FileVideoInput() => 'file',
        ContentUriVideoInput() => 'contentUri',
        FileUrlVideoInput() => 'fileUrl',
        BlobVideoInput() => 'blob',
      };
      expect(kind(const VideoInput.file('/a')), 'file');
      expect(kind(const VideoInput.contentUri('content://a')), 'contentUri');
      expect(kind(const VideoInput.fileUrl('file:///a')), 'fileUrl');
    });
  });

  group('VideoInfo', () {
    test('display dimensions follow the rotation', () {
      final VideoInfo upright = makeInfo(<String, Object?>{
        'width': 1920,
        'height': 1080,
      });
      expect((upright.displayWidth, upright.displayHeight), (1920, 1080));
      for (final int rotation in <int>[90, 270]) {
        final VideoInfo rotated = makeInfo(<String, Object?>{
          'width': 1920,
          'height': 1080,
          'rotationDegrees': rotation,
        });
        expect(
          (rotated.displayWidth, rotated.displayHeight),
          (1080, 1920),
          reason: '$rotation',
        );
      }
      final VideoInfo upsideDown = makeInfo(<String, Object?>{
        'width': 1920,
        'height': 1080,
        'rotationDegrees': 180,
      });
      expect((upsideDown.displayWidth, upsideDown.displayHeight), (1920, 1080));
    });

    test('an unknown rotation makes the display dimensions unknown', () {
      final VideoInfo info = makeInfo(<String, Object?>{
        'rotationDegrees': null,
      });
      expect(info.displayWidth, isNull);
      expect(info.displayHeight, isNull);
      expect(info.isRotatedSideways, isNull);
    });

    test('isHdr is unknown when the HDR format is unknown', () {
      expect(makeInfo().isHdr, isFalse);
      expect(
        makeInfo(<String, Object?>{'hdrFormat': HdrFormat.hlg}).isHdr,
        isTrue,
      );
      expect(makeInfo(<String, Object?>{'hdrFormat': null}).isHdr, isNull);
    });

    test('variable frame rate is detected from the two rates', () {
      expect(makeInfo().isVariableFrameRate, isFalse);
      expect(
        makeInfo(<String, Object?>{'frameRate': 30.0, 'averageFrameRate': 24.3})
            .isVariableFrameRate,
        isTrue,
      );
      expect(
        makeInfo(<String, Object?>{
          'frameRate': 30.0,
          'averageFrameRate': 29.97,
        }).isVariableFrameRate,
        isFalse,
      );
      expect(
        makeInfo(<String, Object?>{'averageFrameRate': null})
            .isVariableFrameRate,
        isNull,
      );
    });

    test('effectiveFrameRate prefers the nominal rate', () {
      expect(
        makeInfo(<String, Object?>{'frameRate': 30.0, 'averageFrameRate': 28.0})
            .effectiveFrameRate,
        30,
      );
      expect(
        makeInfo(<String, Object?>{'frameRate': null, 'averageFrameRate': 28.0})
            .effectiveFrameRate,
        28,
      );
      expect(
        makeInfo(<String, Object?>{'frameRate': null, 'averageFrameRate': null})
            .effectiveFrameRate,
        isNull,
      );
    });

    test('an empty VideoInfo has nothing but nulls: nothing is defaulted', () {
      expect(const VideoInfo().toMap().values, everyElement(isNull));
    });

    test('toMap lists every field', () {
      expect(makeInfo().toMap(), hasLength(32));
      expect(makeInfo().toMap()['durationMicroseconds'], 10000000);
    });
  });

  group('VideoNormalizationStatistics', () {
    test('ratio and reduction', () {
      const VideoNormalizationStatistics stats = VideoNormalizationStatistics(
        action: VideoNormalizationAction.transcoded,
        processingTime: Duration(seconds: 4),
        sourceSize: 60000000,
        outputSize: 3000000,
      );
      expect(stats.compressionRatio, closeTo(0.05, 1e-9));
      expect(stats.percentageReduction, closeTo(95, 1e-9));
    });

    test('a larger output yields a negative reduction', () {
      const VideoNormalizationStatistics stats = VideoNormalizationStatistics(
        action: VideoNormalizationAction.transcoded,
        processingTime: Duration.zero,
        sourceSize: 1000,
        outputSize: 1500,
      );
      expect(stats.percentageReduction, closeTo(-50, 1e-9));
    });

    test('unknown sizes yield null, never a guess', () {
      const VideoNormalizationStatistics noOutput =
          VideoNormalizationStatistics(
            action: VideoNormalizationAction.transcoded,
            processingTime: Duration.zero,
            sourceSize: 1000,
          );
      expect(noOutput.compressionRatio, isNull);
      expect(noOutput.percentageReduction, isNull);
      const VideoNormalizationStatistics emptySource =
          VideoNormalizationStatistics(
            action: VideoNormalizationAction.transcoded,
            processingTime: Duration.zero,
            sourceSize: 0,
            outputSize: 10,
          );
      expect(emptySource.compressionRatio, isNull);
    });
  });

  group('VideoCapabilities', () {
    const VideoCapabilities capabilities = VideoCapabilities(
      platform: 'android',
      canEncodeH264: true,
      canEncodeAac: true,
      encoders: <VideoEncoderCapability>[
        VideoEncoderCapability(
          name: 'c2.android.avc.encoder',
          codec: 'h264',
          maxLevelByProfile: <H264Profile, H264Level>{
            H264Profile.baseline: H264Level.level41,
            H264Profile.main: H264Level.level41,
          },
        ),
        VideoEncoderCapability(
          name: 'c2.vendor.avc.encoder',
          codec: 'h264',
          maxLevelByProfile: <H264Profile, H264Level>{
            H264Profile.main: H264Level.level51,
          },
        ),
      ],
    );

    test('maxLevelFor takes the best encoder per profile', () {
      expect(capabilities.maxLevelFor(H264Profile.main), H264Level.level51);
      expect(capabilities.maxLevelFor(H264Profile.baseline), H264Level.level41);
      expect(capabilities.maxLevelFor(H264Profile.high), isNull);
    });

    test('isSupported', () {
      expect(capabilities.isSupported, isTrue);
      expect(
        const VideoCapabilities(
          platform: 'web',
          missingCapabilities: <String>['VideoEncoder'],
        ).isSupported,
        isFalse,
      );
      expect(
        const VideoCapabilities(
          platform: 'android',
          canEncodeH264: false,
        ).isSupported,
        isFalse,
      );
    });
  });

  group('VideoInfo.overallBitrate', () {
    test('is size over duration, or null when either is unknown', () {
      expect(
        makeInfo(<String, Object?>{'fileSize': 3000000}).overallBitrate,
        2400000,
      );
      expect(
        makeInfo(<String, Object?>{'fileSize': null}).overallBitrate,
        isNull,
      );
      expect(
        makeInfo(<String, Object?>{'duration': null}).overallBitrate,
        isNull,
      );
      expect(
        makeInfo(<String, Object?>{'duration': Duration.zero}).overallBitrate,
        isNull,
      );
    });
  });
}
