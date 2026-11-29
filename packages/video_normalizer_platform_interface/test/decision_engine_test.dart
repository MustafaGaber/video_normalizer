import 'package:flutter_test/flutter_test.dart';
import 'package:video_normalizer_platform_interface/video_normalizer_platform_interface.dart';

import 'support/info.dart';

void main() {
  const DecisionEngine engine = DecisionEngine();
  final VideoNormalizationConfiguration compatibility =
      VideoNormalizationConfiguration.compatibility;
  final VideoNormalizationConfiguration highQuality =
      VideoNormalizationConfiguration.highQuality;

  VideoNormalizationDecision decide(
    Map<String, Object?> overrides, {
    VideoNormalizationConfiguration? configuration,
    SkipPolicy skipPolicy = SkipPolicy.skipWhenCompliant,
    MetadataPolicy metadataPolicy = MetadataPolicy.stripLocation,
    int? targetSizeBytes,
  }) => engine.decide(
    info: makeInfo(overrides),
    configuration: configuration ?? compatibility,
    skipPolicy: skipPolicy,
    metadataPolicy: metadataPolicy,
    targetSizeBytes: targetSizeBytes,
  );

  /// Expects a transcode whose reasons include [reason].
  void expectTranscode(
    VideoNormalizationDecision decision,
    NormalizationReason reason,
  ) {
    expect(
      decision.action,
      VideoNormalizationAction.transcoded,
      reason: '$decision',
    );
    expect(decision.reasons, contains(reason));
    expect(decision.isCompliant, isFalse);
  }

  group('skip', () {
    test('a fully compliant source is skipped with no reasons', () {
      final VideoNormalizationDecision decision = decide(<String, Object?>{});
      expect(decision.action, VideoNormalizationAction.skipped);
      expect(decision.reasons, isEmpty);
      expect(decision.isCompliant, isTrue);
    });

    test('lower profiles, levels, sizes and rates are compliant', () {
      expect(
        decide(<String, Object?>{
          'videoProfile': 'constrained_baseline',
          'videoLevel': 30,
          'width': 640,
          'height': 360,
          'frameRate': 24.0,
          'averageFrameRate': 24.0,
        }).action,
        VideoNormalizationAction.skipped,
      );
    });

    test('portrait 720x1280 is compliant', () {
      expect(
        decide(<String, Object?>{'width': 720, 'height': 1280}).action,
        VideoNormalizationAction.skipped,
      );
    });

    test(
      'rotation metadata is allowed: 1280x720 rotated by 90 is 720x1280',
      () {
        expect(
          decide(<String, Object?>{'rotationDegrees': 90}).action,
          VideoNormalizationAction.skipped,
        );
      },
    );

    test('no audio is compliant', () {
      expect(
        decide(<String, Object?>{
          'hasAudio': false,
          'audioTrackCount': 0,
          'audioCodec': null,
          'audioProfile': null,
          'audioSampleRate': null,
          'audioChannels': null,
        }).action,
        VideoNormalizationAction.skipped,
      );
    });

    test('29.97 fps and container rounding around 30 fps are compliant', () {
      for (final double rate in <double>[29.97, 30.0, 30.01, 30.1]) {
        expect(
          decide(<String, Object?>{'frameRate': rate, 'averageFrameRate': rate})
              .action,
          VideoNormalizationAction.skipped,
          reason: '$rate fps',
        );
      }
    });

    test('mono and 44.1 kHz AAC-LC are compliant', () {
      expect(
        decide(<String, Object?>{'audioChannels': 1, 'audioSampleRate': 44100})
            .action,
        VideoNormalizationAction.skipped,
      );
    });

    test('High profile Level 4 1080p is compliant under High Quality', () {
      expect(
        decide(<String, Object?>{
          'videoProfile': 'high',
          'videoLevel': 40,
          'width': 1920,
          'height': 1080,
        }, configuration: highQuality).action,
        VideoNormalizationAction.skipped,
      );
    });

    test('analyzeOnly yields the same decision as skipWhenCompliant', () {
      for (final Map<String, Object?> overrides in <Map<String, Object?>>[
        <String, Object?>{},
        <String, Object?>{'hasLocationMetadata': true},
        <String, Object?>{'videoCodec': VideoCodec.hevc},
      ]) {
        final VideoNormalizationDecision a = decide(overrides);
        final VideoNormalizationDecision b = decide(
          overrides,
          skipPolicy: SkipPolicy.analyzeOnly,
        );
        expect(b.action, a.action);
        expect(b.reasons, a.reasons);
      }
    });
  });

  group('remux', () {
    test('compliant streams with location metadata are remuxed', () {
      final VideoNormalizationDecision decision = decide(<String, Object?>{
        'hasLocationMetadata': true,
      });
      expect(decision.action, VideoNormalizationAction.remuxed);
      expect(decision.reasons, <NormalizationReason>[
        NormalizationReason.metadataToStrip,
      ]);
    });

    test('device identifiers alone also trigger a remux', () {
      expect(
        decide(<String, Object?>{'hasDeviceMetadata': true}).action,
        VideoNormalizationAction.remuxed,
      );
    });

    test('with MetadataPolicy.preserve the same source is skipped', () {
      expect(
        decide(<String, Object?>{
          'hasLocationMetadata': true,
          'hasDeviceMetadata': true,
        }, metadataPolicy: MetadataPolicy.preserve).action,
        VideoNormalizationAction.skipped,
      );
    });

    test('unknown metadata presence is treated as present', () {
      final VideoNormalizationDecision decision = decide(<String, Object?>{
        'hasLocationMetadata': null,
      });
      expect(decision.action, VideoNormalizationAction.remuxed);
      expect(decision.reasons, contains(NormalizationReason.metadataToStrip));
    });

    test('a compliant source whose moov is at the end is remuxed', () {
      final VideoNormalizationDecision decision = decide(<String, Object?>{
        'isFastStart': false,
      });
      expect(decision.action, VideoNormalizationAction.remuxed);
      expect(decision.reasons, <NormalizationReason>[
        NormalizationReason.notFastStart,
      ]);
    });

    test('unknown atom order is treated as not fast-start', () {
      final VideoNormalizationDecision decision = decide(<String, Object?>{
        'isFastStart': null,
      });
      expect(decision.action, VideoNormalizationAction.remuxed);
      expect(decision.reasons, <NormalizationReason>[
        NormalizationReason.fastStartUnknown,
      ]);
    });

    test('with ensureFastStart off the same source is skipped', () {
      expect(
        decide(
          <String, Object?>{'isFastStart': false},
          configuration: compatibility.copyWith(ensureFastStart: false),
        ).action,
        VideoNormalizationAction.skipped,
      );
    });

    test('container reasons never force a transcode', () {
      for (final NormalizationReason reason in <NormalizationReason>[
        NormalizationReason.metadataToStrip,
        NormalizationReason.notFastStart,
        NormalizationReason.fastStartUnknown,
      ]) {
        expect(reason.requiresTranscode, isFalse, reason: reason.name);
      }
    });
  });

  group('transcode: container and video', () {
    test('HEVC', () {
      expectTranscode(
        decide(<String, Object?>{'videoCodec': VideoCodec.hevc}),
        NormalizationReason.videoCodecNotH264,
      );
    });

    test('VP9 in WebM reports both the container and the codec', () {
      final VideoNormalizationDecision decision = decide(<String, Object?>{
        'container': VideoContainer.webm,
        'videoCodec': VideoCodec.vp9,
        'isFastStart': null,
      });
      expectTranscode(decision, NormalizationReason.containerNotMp4);
      expect(decision.reasons, contains(NormalizationReason.videoCodecNotH264));
      // Atom order is meaningless outside MP4 and must not be reported.
      expect(
        decision.reasons,
        isNot(contains(NormalizationReason.fastStartUnknown)),
      );
    });

    test('H.264 in a QuickTime container is transcoded', () {
      expectTranscode(
        decide(<String, Object?>{'container': VideoContainer.mov}),
        NormalizationReason.containerNotMp4,
      );
    });

    test('an unidentified container', () {
      expectTranscode(
        decide(<String, Object?>{'container': null}),
        NormalizationReason.containerUnknown,
      );
    });

    test('High profile under the Compatibility preset', () {
      expectTranscode(
        decide(<String, Object?>{'videoProfile': 'high'}),
        NormalizationReason.videoProfileNotAllowed,
      );
    });

    test('profiles this package cannot produce are never compliant', () {
      for (final String profile in <String>[
        'high10',
        'high422',
        'high444',
        'extended',
      ]) {
        expectTranscode(
          decide(<String, Object?>{
            'videoProfile': profile,
          }, configuration: highQuality),
          NormalizationReason.videoProfileNotAllowed,
        );
      }
    });

    test('a level above the preset', () {
      expectTranscode(
        decide(<String, Object?>{'videoLevel': 32}),
        NormalizationReason.videoLevelTooHigh,
      );
      expectTranscode(
        decide(<String, Object?>{'videoLevel': 40}),
        NormalizationReason.videoLevelTooHigh,
      );
    });

    test('1080p under a 720p preset', () {
      expectTranscode(
        decide(<String, Object?>{
          'width': 1920,
          'height': 1080,
          'videoLevel': 31,
        }),
        NormalizationReason.resolutionTooLarge,
      );
    });

    test('a picture that exceeds only the short edge', () {
      // 1000x1000: long edge within 1280, short edge above 720.
      expectTranscode(
        decide(<String, Object?>{'width': 1000, 'height': 1000}),
        NormalizationReason.resolutionTooLarge,
      );
    });

    test('60 fps', () {
      expectTranscode(
        decide(<String, Object?>{'frameRate': 60.0, 'averageFrameRate': 60.0}),
        NormalizationReason.frameRateTooHigh,
      );
    });

    test('a high average frame rate with a low nominal one', () {
      expectTranscode(
        decide(<String, Object?>{'frameRate': 30.0, 'averageFrameRate': 48.0}),
        NormalizationReason.frameRateTooHigh,
      );
    });

    test('HDR formats', () {
      for (final HdrFormat format in <HdrFormat>[
        HdrFormat.hlg,
        HdrFormat.hdr10,
        HdrFormat.hdr10Plus,
        HdrFormat.dolbyVision,
      ]) {
        expectTranscode(
          decide(<String, Object?>{'hdrFormat': format}),
          NormalizationReason.hdr,
        );
      }
    });

    test('10-bit SDR', () {
      expectTranscode(
        decide(<String, Object?>{'bitDepth': 10}),
        NormalizationReason.bitDepthNot8,
      );
    });

    test('alwaysTranscode forces a transcode of a compliant source', () {
      final VideoNormalizationDecision decision = decide(
        <String, Object?>{},
        skipPolicy: SkipPolicy.alwaysTranscode,
      );
      expect(decision.action, VideoNormalizationAction.transcoded);
      expect(decision.reasons, <NormalizationReason>[
        NormalizationReason.forcedByPolicy,
      ]);
    });

    test('a file without a video track', () {
      expectTranscode(
        decide(<String, Object?>{'videoTrackCount': 0}),
        NormalizationReason.noVideoTrack,
      );
    });
  });

  group('transcode: audio and tracks', () {
    test('non-AAC audio', () {
      for (final AudioCodec codec in <AudioCodec>[
        AudioCodec.pcm,
        AudioCodec.mp3,
        AudioCodec.opus,
        AudioCodec.vorbis,
        AudioCodec.ac3,
      ]) {
        expectTranscode(
          decide(<String, Object?>{'audioCodec': codec, 'audioProfile': null}),
          NormalizationReason.audioCodecNotAacLc,
        );
      }
    });

    test('HE-AAC', () {
      expectTranscode(
        decide(<String, Object?>{'audioProfile': 'he'}),
        NormalizationReason.audioCodecNotAacLc,
      );
    });

    test('5.1 audio', () {
      expectTranscode(
        decide(<String, Object?>{'audioChannels': 6}),
        NormalizationReason.audioChannelsNotAllowed,
      );
    });

    test('96 kHz audio', () {
      expectTranscode(
        decide(<String, Object?>{'audioSampleRate': 96000}),
        NormalizationReason.audioSampleRateNotAllowed,
      );
    });

    test('extra tracks of any kind', () {
      expectTranscode(
        decide(<String, Object?>{'otherTrackCount': 1}),
        NormalizationReason.extraTracks,
      );
      expectTranscode(
        decide(<String, Object?>{'audioTrackCount': 2}),
        NormalizationReason.extraTracks,
      );
      expectTranscode(
        decide(<String, Object?>{'videoTrackCount': 2}),
        NormalizationReason.extraTracks,
      );
    });
  });

  group('unknown properties are never assumed to be fine', () {
    final Map<String, NormalizationReason> cases =
        <String, NormalizationReason>{
          'videoProfile': NormalizationReason.videoProfileUnknown,
          'videoLevel': NormalizationReason.videoLevelUnknown,
          'width': NormalizationReason.resolutionUnknown,
          'height': NormalizationReason.resolutionUnknown,
          'rotationDegrees': NormalizationReason.resolutionUnknown,
          'hasAudio': NormalizationReason.audioPropertiesUnknown,
          'audioCodec': NormalizationReason.audioPropertiesUnknown,
          'audioProfile': NormalizationReason.audioPropertiesUnknown,
          'audioChannels': NormalizationReason.audioPropertiesUnknown,
          'audioSampleRate': NormalizationReason.audioPropertiesUnknown,
        };
    cases.forEach((String field, NormalizationReason reason) {
      test('$field unknown -> ${reason.name}', () {
        expectTranscode(decide(<String, Object?>{field: null}), reason);
      });
    });

    test('an unknown video codec is not H.264', () {
      expectTranscode(
        decide(<String, Object?>{'videoCodec': null}),
        NormalizationReason.videoCodecNotH264,
      );
    });

    test('frame rate unknown only when neither rate is known', () {
      expect(
        decide(<String, Object?>{'frameRate': null}).action,
        VideoNormalizationAction.skipped,
        reason: 'the average rate is still known',
      );
      expectTranscode(
        decide(<String, Object?>{'frameRate': null, 'averageFrameRate': null}),
        NormalizationReason.frameRateUnknown,
      );
    });

    test('dynamic range unknown only when neither HDR format nor bit depth is known', () {
      expect(
        decide(<String, Object?>{'hdrFormat': null}).action,
        VideoNormalizationAction.skipped,
        reason: '8-bit is still known',
      );
      expect(
        decide(<String, Object?>{'bitDepth': null}).action,
        VideoNormalizationAction.skipped,
        reason: 'SDR is still known',
      );
      expectTranscode(
        decide(<String, Object?>{'hdrFormat': null, 'bitDepth': null}),
        NormalizationReason.dynamicRangeUnknown,
      );
    });
  });

  group('target size', () {
    test('a compliant source within the target is still skipped', () {
      expect(
        decide(<String, Object?>{
          'fileSize': 3000000,
        }, targetSizeBytes: 5000000).action,
        VideoNormalizationAction.skipped,
      );
    });

    test('a compliant source above the target is transcoded', () {
      expectTranscode(
        decide(<String, Object?>{
          'fileSize': 3000000,
        }, targetSizeBytes: 2000000),
        NormalizationReason.targetSizeRequested,
      );
    });

    test('an unknown source size cannot satisfy a target', () {
      expectTranscode(
        decide(<String, Object?>{'fileSize': null}, targetSizeBytes: 2000000),
        NormalizationReason.targetSizeRequested,
      );
    });
  });

  group('precedence', () {
    test(
      'a stream reason wins over container reasons, and all are reported',
      () {
        final VideoNormalizationDecision decision = decide(<String, Object?>{
          'videoCodec': VideoCodec.hevc,
          'hasLocationMetadata': true,
          'isFastStart': false,
        });
        expect(decision.action, VideoNormalizationAction.transcoded);
        expect(
          decision.reasons,
          containsAll(<NormalizationReason>[
            NormalizationReason.videoCodecNotH264,
            NormalizationReason.metadataToStrip,
            NormalizationReason.notFastStart,
          ]),
        );
      },
    );

    test('the typical phone recording lists every violation', () {
      final VideoNormalizationDecision decision = engine.decide(
        info: phoneRecording(),
        configuration: compatibility,
      );
      expect(decision.action, VideoNormalizationAction.transcoded);
      expect(
        decision.reasons,
        containsAll(<NormalizationReason>[
          NormalizationReason.containerNotMp4,
          NormalizationReason.videoCodecNotH264,
          NormalizationReason.resolutionTooLarge,
          NormalizationReason.frameRateTooHigh,
          NormalizationReason.hdr,
          NormalizationReason.bitDepthNot8,
          NormalizationReason.metadataToStrip,
        ]),
      );
    });

    test('the reason list cannot be modified by the caller', () {
      final VideoNormalizationDecision decision = decide(<String, Object?>{
        'isFastStart': false,
      });
      expect(
        () => decision.reasons.add(NormalizationReason.hdr),
        throwsUnsupportedError,
      );
    });
  });

  group('helpers', () {
    test(
      'isAudioCompliant requires every property to be known and allowed',
      () {
        expect(DecisionEngine.isAudioCompliant(makeInfo()), isTrue);
        for (final Map<String, Object?> overrides in <Map<String, Object?>>[
          <String, Object?>{'hasAudio': false},
          <String, Object?>{'hasAudio': null},
          <String, Object?>{'audioCodec': AudioCodec.mp3},
          <String, Object?>{'audioProfile': 'he'},
          <String, Object?>{'audioProfile': null},
          <String, Object?>{'audioChannels': 6},
          <String, Object?>{'audioChannels': null},
          <String, Object?>{'audioSampleRate': 96000},
          <String, Object?>{'audioSampleRate': null},
        ]) {
          expect(
            DecisionEngine.isAudioCompliant(makeInfo(overrides)),
            isFalse,
            reason: '$overrides',
          );
        }
      },
    );

    test('every reason has a description', () {
      for (final NormalizationReason reason in NormalizationReason.values) {
        expect(reason.description, isNotEmpty, reason: reason.name);
      }
    });
  });
}
