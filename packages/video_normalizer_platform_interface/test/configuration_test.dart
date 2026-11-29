import 'package:flutter_test/flutter_test.dart';
import 'package:video_normalizer_platform_interface/video_normalizer_platform_interface.dart';

void main() {
  group('preset tables (docs/PRESETS.md)', () {
    test('compatibility', () {
      final VideoNormalizationConfiguration c =
          VideoNormalizationConfiguration.compatibility;
      expect((c.maxLongEdge, c.maxShortEdge), (1280, 720));
      expect(c.maxFrameRate, 30);
      expect(c.h264Profile, H264Profile.main);
      expect(c.h264Level, H264Level.level31);
      expect(c.bitsPerPixel, 0.08);
      expect(c.minVideoBitrate, 300000);
      expect(c.keyframeIntervalSeconds, 2);
      expect(c.maxBFrames, 0);
      expect((c.audioBitrateMono, c.audioBitrateStereo), (96000, 128000));
      expect(c.hdrFallback, HdrFallback.fail);
      expect(c.ensureFastStart, isTrue);
    });

    test('balanced differs from compatibility only in bits per pixel', () {
      final VideoNormalizationConfiguration b =
          VideoNormalizationConfiguration.balanced;
      expect(b.bitsPerPixel, 0.10);
      expect(
        b.copyWith(bitsPerPixel: 0.08),
        VideoNormalizationConfiguration.compatibility,
      );
    });

    test('high quality', () {
      final VideoNormalizationConfiguration c =
          VideoNormalizationConfiguration.highQuality;
      expect((c.maxLongEdge, c.maxShortEdge), (1920, 1080));
      expect(c.maxFrameRate, 30);
      expect(c.h264Profile, H264Profile.high);
      expect(c.h264Level, H264Level.level4);
      expect(c.bitsPerPixel, 0.14);
      expect(c.keyframeIntervalSeconds, 2);
      expect(c.maxBFrames, isNull, reason: 'B-frames are left to the encoder');
      expect(c.audioBitrateStereo, 160000);
    });

    test('forPreset returns the preset constants', () {
      expect(
        VideoNormalizationConfiguration.forPreset(VideoPreset.compatibility),
        same(VideoNormalizationConfiguration.compatibility),
      );
      expect(
        VideoNormalizationConfiguration.forPreset(VideoPreset.balanced),
        same(VideoNormalizationConfiguration.balanced),
      );
      expect(
        VideoNormalizationConfiguration.forPreset(VideoPreset.highQuality),
        same(VideoNormalizationConfiguration.highQuality),
      );
    });

    test('forPreset(custom) has nothing to return', () {
      expect(
        () => VideoNormalizationConfiguration.forPreset(VideoPreset.custom),
        throwsArgumentError,
      );
    });

    test('every built-in preset is valid', () {
      for (final VideoPreset preset in VideoPreset.values) {
        if (preset == VideoPreset.custom) {
          continue;
        }
        expect(
          VideoNormalizationConfiguration.forPreset(preset).validate(),
          isEmpty,
          reason: preset.name,
        );
      }
    });

    test('the default constructor equals the compatibility preset', () {
      expect(
        VideoNormalizationConfiguration(),
        VideoNormalizationConfiguration.compatibility,
      );
    });

    test('never upscale, 30 fps and 2 s keyframes hold for every preset', () {
      for (final VideoNormalizationConfiguration c
          in <VideoNormalizationConfiguration>[
            VideoNormalizationConfiguration.compatibility,
            VideoNormalizationConfiguration.balanced,
            VideoNormalizationConfiguration.highQuality,
          ]) {
        expect(c.maxFrameRate, 30);
        expect(c.keyframeIntervalSeconds, 2);
        expect(c.minVideoBitrate, 300000);
      }
    });
  });

  group('validation', () {
    void expectInvalid(
      VideoNormalizationConfiguration Function() build,
      String fragment,
    ) {
      expect(
        build,
        throwsA(
          isA<ArgumentError>().having(
            (ArgumentError e) => '${e.message}',
            'message',
            contains(fragment),
          ),
        ),
      );
    }

    test('dimension limits out of range', () {
      expectInvalid(
        () => VideoNormalizationConfiguration(maxLongEdge: 8),
        'maxLongEdge',
      );
      expectInvalid(
        () => VideoNormalizationConfiguration(maxShortEdge: 9000),
        'maxShortEdge',
      );
    });

    test('short edge above long edge', () {
      expectInvalid(
        () => VideoNormalizationConfiguration(
          maxLongEdge: 480,
          maxShortEdge: 640,
        ),
        'must not exceed maxLongEdge',
      );
    });

    test('frame rate out of range', () {
      expectInvalid(
        () => VideoNormalizationConfiguration(maxFrameRate: 0),
        'maxFrameRate',
      );
      expectInvalid(
        () => VideoNormalizationConfiguration(maxFrameRate: 500),
        'maxFrameRate',
      );
      expectInvalid(
        () => VideoNormalizationConfiguration(maxFrameRate: double.nan),
        'maxFrameRate',
      );
    });

    test('bits per pixel out of range', () {
      expectInvalid(
        () => VideoNormalizationConfiguration(bitsPerPixel: 0),
        'bitsPerPixel',
      );
      expectInvalid(
        () => VideoNormalizationConfiguration(bitsPerPixel: 1.5),
        'bitsPerPixel',
      );
    });

    test('bitrates, keyframes and B-frames out of range', () {
      expectInvalid(
        () => VideoNormalizationConfiguration(minVideoBitrate: 10),
        'minVideoBitrate',
      );
      expectInvalid(
        () => VideoNormalizationConfiguration(keyframeIntervalSeconds: 0),
        'keyframeIntervalSeconds',
      );
      expectInvalid(
        () => VideoNormalizationConfiguration(maxBFrames: -1),
        'maxBFrames',
      );
      expectInvalid(
        () => VideoNormalizationConfiguration(audioBitrateMono: 1),
        'audioBitrateMono',
      );
      expectInvalid(
        () => VideoNormalizationConfiguration(audioBitrateStereo: 999999),
        'audioBitrateStereo',
      );
    });

    test('Baseline profile with B-frames', () {
      expectInvalid(
        () => VideoNormalizationConfiguration(
          h264Profile: H264Profile.baseline,
          maxBFrames: 2,
        ),
        'Baseline',
      );
    });

    test('a level that cannot carry the configured picture', () {
      // 1080p needs Level 4; Level 3.1 stops at 720p30.
      expectInvalid(
        () => VideoNormalizationConfiguration(
          maxLongEdge: 1920,
          maxShortEdge: 1080,
        ),
        'Level 3.1 cannot carry',
      );
      // 720p60 exceeds Level 3.1's macroblock rate.
      expectInvalid(
        () => VideoNormalizationConfiguration(maxFrameRate: 60),
        'cannot carry',
      );
    });

    test('every problem is reported at once', () {
      expect(
        () => VideoNormalizationConfiguration(
          maxLongEdge: 1,
          bitsPerPixel: 5,
          maxBFrames: 99,
        ),
        throwsA(
          isA<ArgumentError>().having(
            (ArgumentError e) => '${e.message}',
            'message',
            allOf(
              contains('maxLongEdge'),
              contains('bitsPerPixel'),
              contains('maxBFrames'),
            ),
          ),
        ),
      );
    });

    test('a valid custom configuration is accepted', () {
      final VideoNormalizationConfiguration custom =
          VideoNormalizationConfiguration(
            maxLongEdge: 854,
            maxShortEdge: 480,
            maxFrameRate: 25,
            h264Profile: H264Profile.baseline,
            h264Level: H264Level.level3,
            bitsPerPixel: 0.06,
            maxBFrames: 0,
          );
      expect(custom.validate(), isEmpty);
    });
  });

  group('copyWith, equality', () {
    test('copyWith replaces only what is given', () {
      final VideoNormalizationConfiguration base =
          VideoNormalizationConfiguration.compatibility;
      final VideoNormalizationConfiguration copy = base.copyWith(
        maxFrameRate: 25,
        hdrFallback: HdrFallback.passThrough,
      );
      expect(copy.maxFrameRate, 25);
      expect(copy.hdrFallback, HdrFallback.passThrough);
      expect(copy.maxLongEdge, base.maxLongEdge);
      expect(copy.h264Level, base.h264Level);
      expect(copy.maxBFrames, 0);
    });

    test('copyWith can set maxBFrames to null and back', () {
      final VideoNormalizationConfiguration unset =
          VideoNormalizationConfiguration.compatibility.copyWith(
            maxBFrames: null,
          );
      expect(unset.maxBFrames, isNull);
      expect(unset.copyWith(maxBFrames: 2).maxBFrames, 2);
      expect(
        unset.copyWith().maxBFrames,
        isNull,
        reason: 'omitting keeps the current value',
      );
    });

    test('copyWith validates', () {
      expect(
        () => VideoNormalizationConfiguration.compatibility.copyWith(
          maxLongEdge: 1920,
          maxShortEdge: 1080,
        ),
        throwsArgumentError,
      );
      expect(
        () => VideoNormalizationConfiguration.compatibility.copyWith(
          maxBFrames: 'two',
        ),
        throwsArgumentError,
      );
    });

    test('equality and hashCode are value-based', () {
      final VideoNormalizationConfiguration a = VideoNormalizationConfiguration(
        bitsPerPixel: 0.09,
      );
      final VideoNormalizationConfiguration b = VideoNormalizationConfiguration(
        bitsPerPixel: 0.09,
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(VideoNormalizationConfiguration.compatibility));
    });

    test('audioBitrateFor picks mono or stereo', () {
      final VideoNormalizationConfiguration c =
          VideoNormalizationConfiguration.compatibility;
      expect(c.audioBitrateFor(1), 96000);
      expect(c.audioBitrateFor(2), 128000);
    });
  });

  group('H264Level', () {
    test('Level 3.1 carries exactly 1280x720 at 30 fps', () {
      expect(
        H264Level.level31.supports(width: 1280, height: 720, frameRate: 30),
        isTrue,
      );
      expect(
        H264Level.level31.supports(width: 720, height: 1280, frameRate: 30),
        isTrue,
      );
      expect(
        H264Level.level31.supports(width: 1280, height: 720, frameRate: 60),
        isFalse,
      );
      expect(
        H264Level.level31.supports(width: 1920, height: 1080, frameRate: 30),
        isFalse,
      );
    });

    test('Level 4 carries 1920x1080 at 30 fps', () {
      expect(
        H264Level.level4.supports(width: 1920, height: 1080, frameRate: 30),
        isTrue,
      );
      expect(
        H264Level.level4.supports(width: 1080, height: 1920, frameRate: 30),
        isTrue,
      );
      expect(
        H264Level.level4.supports(width: 3840, height: 2160, frameRate: 30),
        isFalse,
      );
    });

    test('labels and tenths', () {
      expect(H264Level.level31.label, '3.1');
      expect(H264Level.level4.label, '4');
      expect(H264Level.level31.tenths, 31);
      expect(H264Level.fromTenths(40), H264Level.level4);
      expect(H264Level.fromTenths(99), isNull);
      expect(H264Level.fromTenths(null), isNull);
    });

    test('levels are declared in ascending order', () {
      for (int i = 1; i < H264Level.values.length; i++) {
        expect(
          H264Level.values[i].tenths,
          greaterThan(H264Level.values[i - 1].tenths),
        );
      }
    });

    test('High profile allows 1.25 times the Main bitrate', () {
      expect(H264Level.level31.maxBitrateFor(H264Profile.main), 14000000);
      expect(H264Level.level31.maxBitrateFor(H264Profile.high), 17500000);
      expect(H264Level.level4.maxBitrateFor(H264Profile.high), 25000000);
    });
  });

  group('token parsing', () {
    test('H264Profile.tryParse', () {
      expect(H264Profile.tryParse('baseline'), H264Profile.baseline);
      expect(
        H264Profile.tryParse('constrained_baseline'),
        H264Profile.baseline,
      );
      expect(H264Profile.tryParse('main'), H264Profile.main);
      expect(H264Profile.tryParse('high'), H264Profile.high);
      expect(H264Profile.tryParse('high10'), isNull);
      expect(H264Profile.tryParse(null), isNull);
      expect(H264Profile.baseline.index, lessThan(H264Profile.main.index));
      expect(H264Profile.main.index, lessThan(H264Profile.high.index));
    });

    test(
      'unknown codec and container tokens become "other", null stays null',
      () {
        expect(VideoCodec.parse('h264'), VideoCodec.h264);
        expect(VideoCodec.parse('theora'), VideoCodec.other);
        expect(VideoCodec.parse(null), isNull);
        expect(AudioCodec.parse('aac'), AudioCodec.aac);
        expect(AudioCodec.parse('wma'), AudioCodec.other);
        expect(AudioCodec.parse(null), isNull);
        expect(VideoContainer.parse('mp4'), VideoContainer.mp4);
        expect(VideoContainer.parse('3gp'), VideoContainer.threeGp);
        expect(VideoContainer.parse('avi'), VideoContainer.other);
        expect(VideoContainer.parse(null), isNull);
      },
    );

    test('an unknown HDR token is unknown, never SDR', () {
      expect(HdrFormat.parse('hlg'), HdrFormat.hlg);
      expect(HdrFormat.parse('sdr'), HdrFormat.sdr);
      expect(HdrFormat.parse('something_new'), isNull);
      expect(HdrFormat.parse(null), isNull);
      expect(HdrFormat.sdr.isHdr, isFalse);
      expect(HdrFormat.dolbyVision.isHdr, isTrue);
    });

    test('stage tokens round-trip and terminal stages are flagged', () {
      for (final VideoProcessingStage stage in VideoProcessingStage.values) {
        expect(VideoProcessingStage.tryParse(stage.name), stage);
      }
      expect(VideoProcessingStage.tryParse('queued'), isNull);
      expect(
        VideoProcessingStage.values.where(
          (VideoProcessingStage s) => s.isTerminal,
        ),
        <VideoProcessingStage>[
          VideoProcessingStage.completed,
          VideoProcessingStage.cancelled,
          VideoProcessingStage.failed,
        ],
      );
    });
  });
}
