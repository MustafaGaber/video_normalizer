import 'package:flutter_test/flutter_test.dart';
import 'package:video_normalizer_platform_interface/video_normalizer_platform_interface.dart';

import 'support/info.dart';

void main() {
  const EncoderSettingsResolver resolver = EncoderSettingsResolver();
  final VideoNormalizationConfiguration compatibility =
      VideoNormalizationConfiguration.compatibility;
  final VideoNormalizationConfiguration balanced =
      VideoNormalizationConfiguration.balanced;
  final VideoNormalizationConfiguration highQuality =
      VideoNormalizationConfiguration.highQuality;

  group('bitrate table (docs/PRESETS.md)', () {
    // output size -> expected Mbps for [compatibility, balanced, highQuality]
    final Map<({int w, int h}), List<double>> table =
        <({int w, int h}), List<double>>{
          (w: 1280, h: 720): <double>[2.2, 2.8, 3.9],
          (w: 854, h: 480): <double>[1.0, 1.2, 1.7],
          (w: 640, h: 360): <double>[0.55, 0.7, 1.0],
        };
    final List<VideoNormalizationConfiguration> presets =
        <VideoNormalizationConfiguration>[compatibility, balanced, highQuality];
    const List<String> names = <String>[
      'compatibility',
      'balanced',
      'highQuality',
    ];

    table.forEach((({int w, int h}) size, List<double> expected) {
      for (int i = 0; i < presets.length; i++) {
        test(
          '${size.w}x${size.h}@30 ${names[i]} is about ${expected[i]} Mbps',
          () {
            final int bitrate = EncoderSettingsResolver.videoBitrate(
              width: size.w,
              height: size.h,
              frameRate: 30,
              configuration: presets[i],
            );
            expect(bitrate / 1e6, closeTo(expected[i], 0.05));
          },
        );
      }
    });

    test('1920x1080@30 highQuality is about 8.7 Mbps', () {
      final int bitrate = EncoderSettingsResolver.videoBitrate(
        width: 1920,
        height: 1080,
        frameRate: 30,
        configuration: highQuality,
      );
      expect(bitrate / 1e6, closeTo(8.7, 0.05));
    });

    test('is exactly bits-per-pixel x width x height x frame rate', () {
      expect(
        EncoderSettingsResolver.videoBitrate(
          width: 1280,
          height: 720,
          frameRate: 30,
          configuration: compatibility,
        ),
        2211840,
      );
      expect(
        EncoderSettingsResolver.videoBitrate(
          width: 1280,
          height: 720,
          frameRate: 25,
          configuration: balanced,
        ),
        2304000,
      );
    });
  });

  group('bitrate clamp', () {
    test('never goes above the source bitrate', () {
      expect(
        EncoderSettingsResolver.videoBitrate(
          width: 1280,
          height: 720,
          frameRate: 30,
          configuration: compatibility,
          sourceBitrate: 1500000,
        ),
        1500000,
      );
    });

    test('a source bitrate above the computed value changes nothing', () {
      expect(
        EncoderSettingsResolver.videoBitrate(
          width: 1280,
          height: 720,
          frameRate: 30,
          configuration: compatibility,
          sourceBitrate: 45000000,
        ),
        2211840,
      );
    });

    test('small pictures are raised to the 300 kbps floor', () {
      // 320x240 @ 15 fps would be 92 kbps.
      expect(
        EncoderSettingsResolver.videoBitrate(
          width: 320,
          height: 240,
          frameRate: 15,
          configuration: compatibility,
        ),
        300000,
      );
    });

    test('the source cap is applied after the floor, so it always wins', () {
      expect(
        EncoderSettingsResolver.videoBitrate(
          width: 320,
          height: 240,
          frameRate: 15,
          configuration: compatibility,
          sourceBitrate: 150000,
        ),
        150000,
      );
    });

    test('an unknown or nonsensical source bitrate is ignored', () {
      for (final int? source in <int?>[null, 0, -1]) {
        expect(
          EncoderSettingsResolver.videoBitrate(
            width: 1280,
            height: 720,
            frameRate: 30,
            configuration: compatibility,
            sourceBitrate: source,
          ),
          2211840,
          reason: 'sourceBitrate: $source',
        );
      }
    });

    test('is limited by the H.264 level', () {
      final VideoNormalizationConfiguration generous = compatibility.copyWith(
        bitsPerPixel: 1,
      );
      // Main Level 3.1 allows 14 Mbps.
      expect(
        EncoderSettingsResolver.videoBitrate(
          width: 1280,
          height: 720,
          frameRate: 30,
          configuration: generous,
        ),
        14000000,
      );
    });
  });

  group('resolution rule', () {
    ({int width, int height}) fit(
      int w,
      int h, {
      int long = 1280,
      int short = 720,
    }) => EncoderSettingsResolver.fitDimensions(
      width: w,
      height: h,
      maxLongEdge: long,
      maxShortEdge: short,
    );

    test('1080p landscape becomes 720p', () {
      expect(fit(1920, 1080), (width: 1280, height: 720));
    });

    test('1080x1920 portrait becomes 720x1280', () {
      expect(fit(1080, 1920), (width: 720, height: 1280));
    });

    test('4K becomes 720p', () {
      expect(fit(3840, 2160), (width: 1280, height: 720));
    });

    test('4:3 is bound by the short edge', () {
      expect(fit(1440, 1080), (width: 960, height: 720));
    });

    test('21:9 is bound by the long edge', () {
      expect(fit(2560, 1080), (width: 1280, height: 540));
    });

    test('a square picture is bound by the short edge', () {
      expect(fit(1000, 1000), (width: 720, height: 720));
    });

    test('sources within the limits keep their dimensions', () {
      expect(fit(1280, 720), (width: 1280, height: 720));
      expect(fit(720, 1280), (width: 720, height: 1280));
      expect(fit(854, 480), (width: 854, height: 480));
      expect(fit(640, 480), (width: 640, height: 480));
    });

    test('never upscales', () {
      expect(fit(320, 240), (width: 320, height: 240));
      expect(fit(320, 240, long: 1920, short: 1080), (width: 320, height: 240));
    });

    test('rounds down to even numbers', () {
      expect(fit(853, 481), (width: 852, height: 480));
      // 1920x817 scales to 1280x544.67, which must become 544, not 546.
      expect(fit(1920, 817), (width: 1280, height: 544));
    });

    test('extreme aspect ratios stay within both limits', () {
      expect(fit(4000, 100), (width: 1280, height: 32));
      expect(fit(100, 4000), (width: 32, height: 1280));
    });

    test('high quality limits', () {
      expect(fit(3840, 2160, long: 1920, short: 1080), (
        width: 1920,
        height: 1080,
      ));
      expect(fit(2160, 3840, long: 1920, short: 1080), (
        width: 1080,
        height: 1920,
      ));
      expect(fit(1920, 1080, long: 1920, short: 1080), (
        width: 1920,
        height: 1080,
      ));
    });

    test('the result always fits and never exceeds the source', () {
      for (final (int w, int h) in <(int, int)>[
        (1920, 1080),
        (1080, 1920),
        (3840, 1600),
        (1281, 721),
        (721, 1281),
        (7680, 4320),
        (1279, 719),
        (17, 9000),
      ]) {
        final ({int width, int height}) out = fit(w, h);
        final int long = out.width > out.height ? out.width : out.height;
        final int short = out.width > out.height ? out.height : out.width;
        expect(long, lessThanOrEqualTo(1280), reason: '$w x $h');
        expect(short, lessThanOrEqualTo(720), reason: '$w x $h');
        expect(out.width, lessThanOrEqualTo(w), reason: '$w x $h');
        expect(out.height, lessThanOrEqualTo(h), reason: '$w x $h');
        expect(
          out.width.isEven && out.height.isEven,
          isTrue,
          reason: '$w x $h',
        );
        expect(
          w >= h,
          out.width >= out.height,
          reason: 'orientation of $w x $h',
        );
      }
    });

    test('rotation metadata is applied before fitting', () {
      // A phone held upright records 1920x1080 with a 90 degree rotation.
      final ResolvedEncoderSettings settings = resolver.resolve(
        info: makeInfo(<String, Object?>{
          'width': 1920,
          'height': 1080,
          'rotationDegrees': 90,
        }),
        configuration: compatibility,
      );
      expect((settings.width, settings.height), (720, 1280));
    });

    test('unknown dimensions are an InvalidInput, never a guess', () {
      expect(
        () => resolver.resolve(
          info: makeInfo(<String, Object?>{'width': null}),
          configuration: compatibility,
        ),
        throwsA(isA<InvalidInput>()),
      );
      expect(
        () => resolver.resolve(
          info: makeInfo(<String, Object?>{'rotationDegrees': null}),
          configuration: compatibility,
        ),
        throwsA(isA<InvalidInput>()),
      );
    });
  });

  group('frame-rate rule', () {
    FrameRatePlan plan(double? nominal, {double? average, double max = 30}) =>
        EncoderSettingsResolver.planFrameRate(
          info: makeInfo(<String, Object?>{
            'frameRate': nominal,
            'averageFrameRate': average ?? nominal,
          }),
          maxFrameRate: max,
        );

    test('rates at or below the maximum are kept', () {
      for (final double rate in <double>[30, 29.97, 25, 24, 23.976, 15]) {
        final FrameRatePlan p = plan(rate);
        expect(p.mode, FrameRateMode.keep, reason: '$rate');
        expect(p.outputFrameRate, rate);
        expect(p.decimationFactor, 1);
      }
    });

    test('container rounding just above the maximum is tolerated', () {
      expect(plan(30.01).mode, FrameRateMode.keep);
      expect(plan(30.1).mode, FrameRateMode.keep);
    });

    test('60 fps is halved to exactly 30', () {
      final FrameRatePlan p = plan(60);
      expect(p.mode, FrameRateMode.decimate);
      expect(p.decimationFactor, 2);
      expect(p.outputFrameRate, 30);
    });

    test('59.94 fps is halved to exactly 29.97', () {
      final FrameRatePlan p = plan(59.94);
      expect(p.mode, FrameRateMode.decimate);
      expect(p.decimationFactor, 2);
      expect(p.outputFrameRate, closeTo(29.97, 1e-9));
    });

    test('other rates use the smallest integer factor that fits', () {
      expect((plan(50).decimationFactor, plan(50).outputFrameRate), (2, 25.0));
      expect((plan(48).decimationFactor, plan(48).outputFrameRate), (2, 24.0));
      expect((plan(90).decimationFactor, plan(90).outputFrameRate), (3, 30.0));
      expect(
        (plan(120).decimationFactor, plan(120).outputFrameRate),
        (4, 30.0),
      );
      expect(
        (plan(240).decimationFactor, plan(240).outputFrameRate),
        (8, 30.0),
      );
    });

    test('when halving would be too slow, frames are dropped by timestamp', () {
      // 40 / 2 = 20 fps is below 24, so cap at 30 instead.
      final FrameRatePlan p = plan(40);
      expect(p.mode, FrameRateMode.cap);
      expect(p.cap, 30);
      expect(p.outputFrameRate, 30);
      expect(plan(31).mode, FrameRateMode.cap);
    });

    test('variable frame rate above the maximum is capped by timestamp', () {
      final FrameRatePlan p = plan(60, average: 45);
      expect(p.mode, FrameRateMode.cap);
      expect(p.cap, 30);
      expect(
        p.outputFrameRate,
        isNull,
        reason: 'the resulting rate cannot be predicted',
      );
    });

    test('variable frame rate within the maximum is kept untouched', () {
      final FrameRatePlan p = plan(30, average: 24);
      expect(p.mode, FrameRateMode.keep);
    });

    test('a high average rate counts even when the nominal one is low', () {
      expect(plan(30, average: 58).mode, isNot(FrameRateMode.keep));
    });

    test('an unknown rate is capped by timestamp and predicted as unknown', () {
      final FrameRatePlan p = EncoderSettingsResolver.planFrameRate(
        info: makeInfo(<String, Object?>{
          'frameRate': null,
          'averageFrameRate': null,
        }),
        maxFrameRate: 30,
      );
      expect(p.mode, FrameRateMode.cap);
      expect(p.cap, 30);
      expect(p.sourceFrameRate, isNull);
      expect(p.outputFrameRate, isNull);
    });

    test('the average rate is used when no nominal rate is declared', () {
      final FrameRatePlan p = EncoderSettingsResolver.planFrameRate(
        info: makeInfo(<String, Object?>{
          'frameRate': null,
          'averageFrameRate': 60.0,
        }),
        maxFrameRate: 30,
      );
      expect(p.mode, FrameRateMode.decimate);
      expect(p.decimationFactor, 2);
    });

    test('a custom maximum is honoured', () {
      expect(
        (plan(50, max: 25).decimationFactor, plan(50, max: 25).outputFrameRate),
        (2, 25.0),
      );
      // 60 / 3 = 20 >= 0.8 * 25
      expect(
        (plan(60, max: 25).decimationFactor, plan(60, max: 25).outputFrameRate),
        (3, 20.0),
      );
      expect(plan(60, max: 60).mode, FrameRateMode.keep);
    });

    test('the output never exceeds the maximum', () {
      for (double rate = 1; rate <= 240; rate += 0.5) {
        final FrameRatePlan p = plan(rate);
        final double? out = p.outputFrameRate;
        if (out != null) {
          expect(out, lessThanOrEqualTo(30 * 1.005), reason: 'source $rate');
        }
      }
    });
  });

  group('audio plan', () {
    AudioPlan audio(
      Map<String, Object?> overrides, {
      VideoNormalizationConfiguration? config,
    }) => EncoderSettingsResolver.planAudio(
      info: makeInfo(overrides),
      configuration: config ?? compatibility,
    );

    test('no audio stays no audio', () {
      expect(
        audio(<String, Object?>{'hasAudio': false}),
        const AudioPlan.none(),
      );
    });

    test('AAC-LC stereo 48 kHz is passed through', () {
      final AudioPlan plan = audio(<String, Object?>{});
      expect(plan.mode, AudioMode.passthrough);
      expect(
        (plan.sampleRate, plan.channels, plan.bitrate),
        (48000, 2, 128000),
      );
    });

    test('AAC-LC mono 44.1 kHz is passed through', () {
      final AudioPlan plan = audio(<String, Object?>{
        'audioSampleRate': 44100,
        'audioChannels': 1,
        'audioBitrate': 64000,
      });
      expect(plan.mode, AudioMode.passthrough);
      expect((plan.sampleRate, plan.channels), (44100, 1));
    });

    test('AAC-LC at a lower standard rate is passed through', () {
      expect(
        audio(<String, Object?>{'audioSampleRate': 22050}).mode,
        AudioMode.passthrough,
      );
    });

    test('PCM stereo is encoded at 48 kHz, 128 kbps', () {
      final AudioPlan plan = audio(<String, Object?>{
        'audioCodec': AudioCodec.pcm,
        'audioProfile': null,
      });
      expect(
        plan,
        const AudioPlan(
          mode: AudioMode.encode,
          sampleRate: 48000,
          channels: 2,
          bitrate: 128000,
        ),
      );
    });

    test('a 44.1 kHz source keeps 44.1 kHz when re-encoded', () {
      final AudioPlan plan = audio(<String, Object?>{
        'audioCodec': AudioCodec.mp3,
        'audioProfile': null,
        'audioSampleRate': 44100,
      });
      expect((plan.mode, plan.sampleRate), (AudioMode.encode, 44100));
    });

    test('other rates are re-encoded at 48 kHz', () {
      for (final int rate in <int>[8000, 16000, 32000, 96000]) {
        final AudioPlan plan = audio(<String, Object?>{
          'audioCodec': AudioCodec.pcm,
          'audioProfile': null,
          'audioSampleRate': rate,
        });
        expect(plan.sampleRate, 48000, reason: '$rate');
      }
    });

    test('mono stays mono at 96 kbps', () {
      final AudioPlan plan = audio(<String, Object?>{
        'audioCodec': AudioCodec.opus,
        'audioProfile': null,
        'audioChannels': 1,
      });
      expect(
        (plan.mode, plan.channels, plan.bitrate),
        (AudioMode.encode, 1, 96000),
      );
    });

    test('more than two channels are mixed down to stereo', () {
      final AudioPlan plan = audio(<String, Object?>{'audioChannels': 6});
      expect(
        (plan.mode, plan.channels, plan.bitrate),
        (AudioMode.encode, 2, 128000),
      );
    });

    test('HE-AAC is not AAC-LC and is re-encoded', () {
      expect(
        audio(<String, Object?>{'audioProfile': 'he'}).mode,
        AudioMode.encode,
      );
      expect(
        audio(<String, Object?>{'audioProfile': 'he_v2'}).mode,
        AudioMode.encode,
      );
    });

    test('AAC above 48 kHz is re-encoded at 48 kHz', () {
      final AudioPlan plan = audio(<String, Object?>{'audioSampleRate': 96000});
      expect((plan.mode, plan.sampleRate), (AudioMode.encode, 48000));
    });

    test('an unknown AAC profile is not assumed to be LC', () {
      expect(
        audio(<String, Object?>{'audioProfile': null}).mode,
        AudioMode.encode,
      );
    });

    test('high quality encodes stereo at 160 kbps', () {
      final AudioPlan plan = audio(<String, Object?>{
        'audioCodec': AudioCodec.pcm,
        'audioProfile': null,
      }, config: highQuality);
      expect(plan.bitrate, 160000);
    });

    test('audio of unknown presence is encoded rather than dropped', () {
      final AudioPlan plan = audio(<String, Object?>{
        'hasAudio': null,
        'audioCodec': null,
        'audioProfile': null,
        'audioChannels': null,
        'audioSampleRate': null,
      });
      expect(
        (plan.mode, plan.channels, plan.sampleRate),
        (AudioMode.encode, 2, 48000),
      );
    });
  });

  group('resolve', () {
    test('the dominant teacher input: 4K60 HEVC HLG', () {
      final ResolvedEncoderSettings settings = resolver.resolve(
        info: phoneRecording(),
        configuration: compatibility,
      );
      expect((settings.width, settings.height), (1280, 720));
      expect(settings.frameRate.mode, FrameRateMode.decimate);
      expect(settings.frameRate.outputFrameRate, 30);
      expect(settings.videoBitrate, 2211840);
      expect(settings.profile, H264Profile.main);
      expect(settings.level, H264Level.level31);
      expect(settings.keyframeIntervalSeconds, 2);
      expect(settings.maxBFrames, 0);
      expect(settings.audio.mode, AudioMode.passthrough);
      expect(settings.sourceIsHdr, isTrue);
      expect(settings.hdrFallback, HdrFallback.fail);
      expect(settings.downscaledForTargetSize, isFalse);
    });

    test('the bitrate follows the reduced frame rate, not the source rate', () {
      final ResolvedEncoderSettings at50 = resolver.resolve(
        info: makeInfo(<String, Object?>{
          'frameRate': 50.0,
          'averageFrameRate': 50.0,
          'videoBitrate': null,
        }),
        configuration: compatibility,
      );
      expect(at50.frameRate.outputFrameRate, 25);
      expect(at50.videoBitrate, (0.08 * 1280 * 720 * 25).round());
    });

    test(
      'high quality uses High profile, Level 4, encoder-default B-frames',
      () {
        final ResolvedEncoderSettings settings = resolver.resolve(
          info: phoneRecording(),
          configuration: highQuality,
        );
        expect((settings.width, settings.height), (1920, 1080));
        expect(settings.profile, H264Profile.high);
        expect(settings.level, H264Level.level4);
        expect(settings.maxBFrames, isNull);
        expect(settings.videoBitrate, 8709120);
      },
    );

    test('an SDR source is not marked for tone mapping', () {
      expect(
        resolver
            .resolve(info: makeInfo(), configuration: compatibility)
            .sourceIsHdr,
        isFalse,
      );
    });

    test('every preset output fits its own H.264 level', () {
      for (final VideoNormalizationConfiguration config
          in <VideoNormalizationConfiguration>[
            compatibility,
            balanced,
            highQuality,
          ]) {
        for (final (int w, int h) in <(int, int)>[
          (3840, 2160),
          (2160, 3840),
          (1440, 1080),
          (2560, 1080),
        ]) {
          final ResolvedEncoderSettings s = resolver.resolve(
            info: phoneRecording(<String, Object?>{'width': w, 'height': h}),
            configuration: config,
          );
          expect(
            s.level.supports(
              width: s.width,
              height: s.height,
              frameRate: s.nominalOutputFrameRate,
            ),
            isTrue,
            reason: '$config for $w x $h',
          );
          expect(
            s.videoBitrate,
            lessThanOrEqualTo(s.level.maxBitrateFor(s.profile)),
          );
        }
      }
    });

    test(
      'the size estimate is the bitrates times the duration plus overhead',
      () {
        final ResolvedEncoderSettings settings = resolver.resolve(
          info: phoneRecording(),
          configuration: compatibility,
        );
        const Duration tenSeconds = Duration(seconds: 10);
        final int estimate = settings.estimateOutputBytes(tenSeconds);
        final double media = (2211840 + 128000) * 10 / 8;
        expect(estimate, greaterThan(media.round()));
        expect(estimate, lessThan((media * 1.05).round()));
      },
    );
  });

  group('source bitrate cap when the track bitrate is unknown', () {
    test('the overall bitrate, less the audio, is used as the cap', () {
      // 2 MB in 10 s is 1.6 Mbps overall. The audio is passed through at its
      // 128 kbps, so the video may take what is left.
      final ResolvedEncoderSettings capped = resolver.resolve(
        info: makeInfo(<String, Object?>{
          'width': 1920,
          'height': 1080,
          'videoBitrate': null,
          'fileSize': 2000000,
        }),
        configuration: compatibility,
      );
      expect(capped.audio.mode, AudioMode.passthrough);
      expect(capped.videoBitrate, 1600000 - 128000);
    });

    test('re-encoded audio is budgeted at its output bitrate', () {
      // A WebM file: Opus audio, no per-track bitrates at all. The output
      // audio is AAC-LC stereo at 128 kbps.
      final ResolvedEncoderSettings settings = resolver.resolve(
        info: makeInfo(<String, Object?>{
          'container': VideoContainer.webm,
          'videoCodec': VideoCodec.vp9,
          'width': 1920,
          'height': 1080,
          'videoBitrate': null,
          'audioCodec': AudioCodec.opus,
          'audioProfile': null,
          'audioBitrate': null,
          'fileSize': 2606562,
          'duration': const Duration(microseconds: 10008000),
        }),
        configuration: compatibility,
      );
      expect(settings.audio.mode, AudioMode.encode);
      expect(settings.audio.bitrate, 128000);
      // 2 606 562 bytes in 10.008 s is 2 083 583 bps.
      expect(settings.videoBitrate, 2083583 - 128000);
      // So the file as a whole is planned at the source's bitrate.
      expect(settings.videoBitrate + settings.audio.bitrate!, 2083583);
    });

    test('without audio the whole overall bitrate is the cap', () {
      final ResolvedEncoderSettings settings = resolver.resolve(
        info: makeInfo(<String, Object?>{
          'width': 1920,
          'height': 1080,
          'videoBitrate': null,
          'hasAudio': false,
          'audioTrackCount': 0,
          'audioCodec': null,
          'audioBitrate': null,
          'fileSize': 2000000,
        }),
        configuration: compatibility,
      );
      expect(settings.audio.mode, AudioMode.none);
      expect(settings.videoBitrate, 1600000);
    });

    test('audio re-encoded at a higher rate lowers the video cap', () {
      // 1 Mbps video and 32 kbps HE-AAC: 1.05 Mbps overall. HE-AAC is not
      // compliant and becomes 128 kbps AAC-LC, so the video gives way.
      final ResolvedEncoderSettings settings = resolver.resolve(
        info: makeInfo(<String, Object?>{
          'videoBitrate': 1000000,
          'audioProfile': 'he',
          'audioBitrate': 32000,
          'fileSize': 1312500,
        }),
        configuration: compatibility,
      );
      expect(settings.audio.mode, AudioMode.encode);
      expect(settings.videoBitrate, 1050000 - 128000);
    });

    test(
      'with neither a track bitrate nor a size there is nothing to cap at',
      () {
        final ResolvedEncoderSettings uncapped = resolver.resolve(
          info: makeInfo(<String, Object?>{
            'width': 1920,
            'height': 1080,
            'videoBitrate': null,
            'fileSize': null,
          }),
          configuration: compatibility,
        );
        expect(uncapped.videoBitrate, 2211840);
      },
    );

    test('a known track bitrate takes precedence over the overall one', () {
      final ResolvedEncoderSettings settings = resolver.resolve(
        info: makeInfo(<String, Object?>{
          'width': 1920,
          'height': 1080,
          'videoBitrate': 1200000,
          'fileSize': 2000000,
        }),
        configuration: compatibility,
      );
      expect(settings.videoBitrate, 1200000);
    });
  });
}
