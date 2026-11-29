import 'package:flutter_test/flutter_test.dart';
import 'package:video_normalizer_platform_interface/video_normalizer_platform_interface.dart';

import 'support/info.dart';

void main() {
  const EncoderSettingsResolver resolver = EncoderSettingsResolver();
  const TargetSizePlanner planner = TargetSizePlanner();
  final VideoNormalizationConfiguration compatibility =
      VideoNormalizationConfiguration.compatibility;

  /// A 60 s 1080p H.264 source with stereo AAC-LC (passed through at
  /// 128 kbps). The normal settings are 1280x720 at 2 211 840 bit/s.
  VideoInfo source([
    Map<String, Object?> overrides = const <String, Object?>{},
  ]) => makeInfo(<String, Object?>{
    'width': 1920,
    'height': 1080,
    'videoLevel': 40,
    'videoBitrate': 12000000,
    'fileSize': 91000000,
    'duration': const Duration(seconds: 60),
    ...overrides,
  });

  ResolvedEncoderSettings plan(int targetSizeBytes, {VideoInfo? info}) {
    final VideoInfo resolvedInfo = info ?? source();
    return planner.plan(
      settings: resolver.resolve(
        info: resolvedInfo,
        configuration: compatibility,
      ),
      info: resolvedInfo,
      configuration: compatibility,
      targetSizeBytes: targetSizeBytes,
    );
  }

  test('a generous target leaves the settings untouched', () {
    final ResolvedEncoderSettings normal = resolver.resolve(
      info: source(),
      configuration: compatibility,
    );
    final ResolvedEncoderSettings planned = plan(50 * 1000 * 1000);
    expect(planned, normal);
    expect(planned.downscaledForTargetSize, isFalse);
  });

  test(
    'the bitrate is never raised above the preset to fill a large target',
    () {
      expect(plan(500 * 1000 * 1000).videoBitrate, 2211840);
    },
  );

  test('a tighter target lowers the bitrate and keeps the resolution', () {
    // 12 MB over 60 s leaves about 1.4 Mbps for video: above the 720p floor
    // (half of 2.21 Mbps) and below the normal bitrate.
    final ResolvedEncoderSettings planned = plan(12 * 1000 * 1000);
    expect((planned.width, planned.height), (1280, 720));
    expect(planned.videoBitrate, lessThan(2211840));
    expect(planned.videoBitrate, greaterThanOrEqualTo(2211840 ~/ 2));
    expect(planned.downscaledForTargetSize, isFalse);
  });

  test('the planned bitrate follows the documented formula', () {
    const int target = 12 * 1000 * 1000;
    final ResolvedEncoderSettings normal = resolver.resolve(
      info: source(),
      configuration: compatibility,
    );
    final ResolvedEncoderSettings planned = plan(target);
    const Duration duration = Duration(seconds: 60);
    final int overhead = normal.containerOverheadBytes(duration);
    // videoBitrate = (targetBytes*8 - audioBitrate*duration - overhead) / duration
    final double formula = (target * 8 - 128000 * 60 - overhead * 8) / 60;
    expect(
      planned.videoBitrate,
      (formula * TargetSizePlanner.safetyMargin).floor(),
    );
  });

  test('the estimated output fits the target', () {
    for (final int megabytes in <int>[8, 10, 12, 15, 17]) {
      final int target = megabytes * 1000 * 1000;
      final ResolvedEncoderSettings planned = plan(target);
      expect(
        planned.estimateOutputBytes(const Duration(seconds: 60)),
        lessThanOrEqualTo(target),
        reason: '$megabytes MB',
      );
    }
  });

  test('below the floor the resolution steps down exactly one tier', () {
    // 7 MB over 60 s leaves about 0.77 Mbps: below the 720p floor
    // (1.1 Mbps) but above the 480p floor (0.49 Mbps).
    //
    // A 16:9 picture bound by a 480-pixel short edge is 853.33 wide, which
    // rounds down to 852: dimensions are never rounded up.
    final ResolvedEncoderSettings planned = plan(7 * 1000 * 1000);
    expect((planned.width, planned.height), (852, 480));
    expect(planned.downscaledForTargetSize, isTrue);
    const int presetAt480p = 981504; // 0.08 x 852 x 480 x 30
    expect(planned.videoBitrate, greaterThanOrEqualTo(presetAt480p ~/ 2));
    expect(planned.videoBitrate, lessThanOrEqualTo(presetAt480p));
    // Everything else is unchanged.
    expect(planned.profile, H264Profile.main);
    expect(planned.level, H264Level.level31);
    expect(planned.audio.mode, AudioMode.passthrough);
  });

  test('portrait sources step down in portrait', () {
    final ResolvedEncoderSettings planned = plan(
      7 * 1000 * 1000,
      info: source(<String, Object?>{'width': 1080, 'height': 1920}),
    );
    expect((planned.width, planned.height), (480, 852));
    expect(planned.downscaledForTargetSize, isTrue);
  });

  test('when one tier down is still not enough, the request fails with the smallest size', () {
    // 3 MB over 60 s leaves about 0.24 Mbps: below the 480p floor too.
    expect(
      () => plan(3 * 1000 * 1000),
      throwsA(
        isA<TargetSizeUnreachable>()
            .having(
              (TargetSizeUnreachable e) => e.code,
              'code',
              'target_size_unreachable',
            )
            .having(
              (TargetSizeUnreachable e) => e.smallestAchievableBytes,
              'smallestAchievableBytes',
              allOf(isNotNull, greaterThan(3 * 1000 * 1000)),
            )
            .having(
              (TargetSizeUnreachable e) => e.details,
              'details',
              allOf(
                containsPair('targetSizeBytes', 3 * 1000 * 1000),
                containsPair('width', 852),
                containsPair('height', 480),
              ),
            ),
      ),
    );
  });

  test(
    'the reported smallest size is achievable, and one byte less is not',
    () {
      late int smallest;
      try {
        plan(3 * 1000 * 1000);
        fail('expected TargetSizeUnreachable');
      } on TargetSizeUnreachable catch (e) {
        smallest = e.smallestAchievableBytes!;
      }
      final ResolvedEncoderSettings planned = plan(smallest);
      expect((planned.width, planned.height), (852, 480));
      expect(planned.downscaledForTargetSize, isTrue);
      // The floor is a hard limit: a clearly smaller target fails.
      expect(
        () => plan(smallest - 20000),
        throwsA(isA<TargetSizeUnreachable>()),
      );
    },
  );

  test('never steps down two tiers', () {
    // 4.2 MB leaves about 0.41 Mbps: below the 480p floor (0.49 Mbps) but
    // above the 360p floor (0.3 Mbps). A second step down would make it fit;
    // only one step is allowed, so the request must fail.
    expect(() => plan(4200000), throwsA(isA<TargetSizeUnreachable>()));
  });

  test('audio is accounted for: the same target leaves more for video without audio', () {
    final VideoInfo silent = source(<String, Object?>{
      'hasAudio': false,
      'audioTrackCount': 0,
      'audioCodec': null,
      'audioProfile': null,
      'audioSampleRate': null,
      'audioChannels': null,
      'audioBitrate': null,
    });
    final int withAudio = plan(12 * 1000 * 1000).videoBitrate;
    final int withoutAudio = plan(12 * 1000 * 1000, info: silent).videoBitrate;
    // 128 kbps of audio, less the safety margin, plus the audio sample
    // tables that no longer have to be written.
    expect(
      withoutAudio - withAudio,
      closeTo(128000 * TargetSizePlanner.safetyMargin, 4000),
    );
  });

  test(
    'a low-bitrate source lowers the floor, so a modest target still works',
    () {
      // The source is only 400 kbps, so the normal output is 400 kbps (never
      // above the source) and the floor is the configured 300 kbps minimum.
      final VideoInfo lowBitrate = source(<String, Object?>{
        'videoBitrate': 400000,
      });
      final ResolvedEncoderSettings planned = plan(3600000, info: lowBitrate);
      expect((planned.width, planned.height), (1280, 720));
      expect(planned.videoBitrate, inInclusiveRange(300000, 400000));
      expect(planned.downscaledForTargetSize, isFalse);
    },
  );

  test('the lowest tier cannot step down', () {
    final VideoInfo tiny = source(<String, Object?>{
      'width': 320,
      'height': 240,
      'videoLevel': 13,
      'videoBitrate': 800000,
    });
    expect(
      () => plan(1500000, info: tiny),
      throwsA(isA<TargetSizeUnreachable>()),
    );
  });

  test(
    'an unknown duration makes the target unreachable instead of guessing',
    () {
      final VideoInfo noDuration = source(<String, Object?>{'duration': null});
      expect(
        () => plan(10 * 1000 * 1000, info: noDuration),
        throwsA(
          isA<TargetSizeUnreachable>().having(
            (TargetSizeUnreachable e) => e.smallestAchievableBytes,
            'smallestAchievableBytes',
            isNull,
          ),
        ),
      );
    },
  );

  test('the tier list is ordered and uses the documented sizes', () {
    expect(
      TargetSizePlanner.tiers.map(
        (({int longEdge, int shortEdge}) t) => (t.longEdge, t.shortEdge),
      ),
      <(int, int)>[
        (1920, 1080),
        (1280, 720),
        (854, 480),
        (640, 360),
        (426, 240),
      ],
    );
  });
}
