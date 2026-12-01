import 'package:flutter_test/flutter_test.dart';
import 'package:video_normalizer_platform_interface/video_normalizer_platform_interface.dart';
import 'package:video_normalizer_web/src/output_validator.dart';
import 'package:video_normalizer_web/src/worker_messages.dart';

const VideoInfo source = VideoInfo(
  container: VideoContainer.mp4,
  duration: Duration(seconds: 10),
  videoCodec: VideoCodec.h264,
  videoProfile: 'high',
  videoLevel: 40,
  width: 1920,
  height: 1080,
  rotationDegrees: 0,
  frameRate: 30,
  averageFrameRate: 30,
  hasAudio: true,
  audioCodec: AudioCodec.aac,
  audioProfile: 'lc',
  audioSampleRate: 48000,
  audioChannels: 2,
);

ResolvedEncoderSettings settings({
  FrameRatePlan frameRate = const FrameRatePlan.keep(30),
  AudioPlan audio = const AudioPlan(
    mode: AudioMode.passthrough,
    sampleRate: 48000,
    channels: 2,
  ),
  H264Profile profile = H264Profile.main,
}) => ResolvedEncoderSettings(
  width: 1280,
  height: 720,
  frameRate: frameRate,
  videoBitrate: 2500000,
  profile: profile,
  level: H264Level.level31,
  keyframeIntervalSeconds: 2,
  maxBFrames: 0,
  audio: audio,
  sourceIsHdr: false,
  hdrFallback: HdrFallback.fail,
);

EngineJob transcode({
  ResolvedEncoderSettings? with_,
  VideoInfo info = source,
  bool strip = true,
}) => EngineJob(
  requestId: 'r1',
  input: const VideoInput.file('unused'),
  action: VideoNormalizationAction.transcoded,
  sourceInfo: info,
  settings: with_ ?? settings(),
  stripLocationMetadata: strip,
);

EngineJob remux({VideoInfo info = source}) => EngineJob(
  requestId: 'r2',
  input: const VideoInput.file('unused'),
  action: VideoNormalizationAction.remuxed,
  sourceInfo: info,
  stripLocationMetadata: true,
);

VideoInfo output({
  String? profile = 'main',
  int? level = 31,
  int? width = 1280,
  int? height = 720,
  int? rotation = 0,
  Duration duration = const Duration(seconds: 10),
  double? averageFrameRate = 30,
  bool? fastStart = true,
  bool hasAudio = true,
  int? sampleRate = 48000,
  int? channels = 2,
  HdrFormat? hdr = HdrFormat.sdr,
  int? bitDepth = 8,
  bool? location = false,
  int otherTracks = 0,
}) => VideoInfo(
  container: VideoContainer.mp4,
  isFastStart: fastStart,
  duration: duration,
  videoTrackCount: 1,
  audioTrackCount: hasAudio ? 1 : 0,
  otherTrackCount: otherTracks,
  videoCodec: VideoCodec.h264,
  videoProfile: profile,
  videoLevel: level,
  width: width,
  height: height,
  rotationDegrees: rotation,
  averageFrameRate: averageFrameRate,
  bitDepth: bitDepth,
  hdrFormat: hdr,
  hasAudio: hasAudio,
  audioCodec: hasAudio ? AudioCodec.aac : null,
  audioProfile: hasAudio ? 'lc' : null,
  audioSampleRate: hasAudio ? sampleRate : null,
  audioChannels: hasAudio ? channels : null,
  hasLocationMetadata: location,
  hasDeviceMetadata: false,
);

Map<String, Map<String, Object?>> compare(
  EngineJob job,
  VideoInfo info, {
  int? sourceFrames,
  int? outputFrames,
}) => OutputValidator.compare(
  job: job,
  output: info,
  sourceFrameCount: sourceFrames,
  outputFrameCount: outputFrames,
);

void main() {
  group('transcode', () {
    test('an output that matches has no mismatches', () {
      expect(
        compare(transcode(), output(), sourceFrames: 300, outputFrames: 300),
        isEmpty,
      );
    });

    test('a lower level is accepted, a higher one is not', () {
      expect(compare(transcode(), output(level: 30)), isEmpty);
      expect(compare(transcode(), output(level: 41)).keys, <String>[
        'videoLevel',
      ]);
      expect(compare(transcode(), output(level: null)).keys, <String>[
        'videoLevel',
      ]);
    });

    test('constrained baseline satisfies baseline, nothing else does', () {
      final EngineJob baseline = transcode(
        with_: settings(profile: H264Profile.baseline),
      );
      expect(
        compare(baseline, output(profile: 'constrained_baseline')),
        isEmpty,
      );
      expect(compare(baseline, output(profile: 'main')).keys, <String>[
        'videoProfile',
      ]);
      expect(compare(transcode(), output(profile: 'high')).keys, <String>[
        'videoProfile',
      ]);
    });

    test('every difference is reported at once', () {
      final Map<String, Map<String, Object?>> mismatches = compare(
        transcode(),
        output(
          width: 1920,
          height: 1080,
          rotation: 90,
          fastStart: false,
          hdr: HdrFormat.hlg,
          bitDepth: 10,
          location: true,
          otherTracks: 1,
        ),
      );
      expect(
        mismatches.keys,
        containsAll(<String>[
          'isFastStart',
          'otherTrackCount',
          'displayWidth',
          'displayHeight',
          'rotationDegrees',
          'bitDepth',
          'hdrFormat',
          'hasLocationMetadata',
        ]),
      );
      expect(mismatches['isFastStart'], <String, Object?>{
        'expected': true,
        'actual': false,
      });
    });

    test('the duration may differ by one frame, at least 40 ms', () {
      expect(
        compare(
          transcode(),
          output(duration: const Duration(milliseconds: 10040)),
        ),
        isEmpty,
      );
      expect(
        compare(
          transcode(),
          output(duration: const Duration(milliseconds: 10041)),
        ).keys,
        <String>['durationUs'],
      );
      // At 15 fps one frame is 66.7 ms.
      final EngineJob slow = transcode(
        with_: settings(frameRate: const FrameRatePlan.keep(15)),
      );
      expect(
        compare(
          slow,
          output(
            duration: const Duration(milliseconds: 10066),
            averageFrameRate: 15,
          ),
        ),
        isEmpty,
      );
    });

    test('frame counts: kept, decimated, capped', () {
      expect(
        compare(transcode(), output(), sourceFrames: 300, outputFrames: 290),
        contains('frameCount'),
      );
      expect(
        compare(transcode(), output(), sourceFrames: 300, outputFrames: 298),
        isEmpty,
      );
      final EngineJob halved = transcode(
        with_: settings(
          frameRate: const FrameRatePlan(
            mode: FrameRateMode.decimate,
            sourceFrameRate: 60,
            outputFrameRate: 30,
            decimationFactor: 2,
          ),
        ),
      );
      expect(
        compare(halved, output(), sourceFrames: 600, outputFrames: 300),
        isEmpty,
      );
      expect(
        compare(halved, output(), sourceFrames: 600, outputFrames: 600),
        contains('frameCount'),
      );
      final EngineJob capped = transcode(
        with_: settings(
          frameRate: const FrameRatePlan(
            mode: FrameRateMode.cap,
            sourceFrameRate: 50,
            outputFrameRate: null,
            cap: 30,
          ),
        ),
      );
      expect(
        compare(capped, output(averageFrameRate: 30.5), sourceFrames: 500),
        isEmpty,
      );
      expect(
        compare(capped, output(averageFrameRate: 31), sourceFrames: 500),
        contains('averageFrameRate'),
      );
    });

    test('audio: encoded to the plan, or absent', () {
      final EngineJob encoded = transcode(
        with_: settings(
          audio: const AudioPlan(
            mode: AudioMode.encode,
            sampleRate: 44100,
            channels: 1,
            bitrate: 96000,
          ),
        ),
      );
      expect(compare(encoded, output(sampleRate: 44100, channels: 1)), isEmpty);
      expect(
        compare(encoded, output()).keys,
        containsAll(<String>['audioSampleRate', 'audioChannels']),
      );
      final EngineJob silent = transcode(
        with_: settings(audio: const AudioPlan.none()),
      );
      expect(compare(silent, output(hasAudio: false)), isEmpty);
      expect(
        compare(silent, output()).keys,
        containsAll(<String>['hasAudio', 'audioTrackCount']),
      );
    });

    test('metadata is only checked when it was to be stripped', () {
      expect(compare(transcode(strip: false), output(location: true)), isEmpty);
    });
  });

  group('remux', () {
    test('the streams must be the source\'s', () {
      final VideoInfo same = output(
        profile: 'high',
        level: 40,
        width: 1920,
        height: 1080,
      );
      expect(
        compare(remux(), same, sourceFrames: 300, outputFrames: 300),
        isEmpty,
      );
      expect(
        compare(remux(), output()).keys,
        containsAll(<String>[
          'videoProfile',
          'videoLevel',
          'displayWidth',
          'displayHeight',
        ]),
      );
      expect(
        compare(remux(), same, sourceFrames: 300, outputFrames: 250),
        contains('frameCount'),
      );
    });
  });

  test('validate throws output_validation_failed with the mismatches', () {
    expect(
      () => OutputValidator.validate(
        job: transcode(),
        output: output(level: 41, fastStart: false),
      ),
      throwsA(
        isA<OutputValidationFailed>()
            .having((OutputValidationFailed e) => e.platform, 'platform', 'web')
            .having(
              (OutputValidationFailed e) => e.mismatches.keys,
              'mismatches',
              containsAll(<String>['videoLevel', 'isFastStart']),
            )
            .having(
              (OutputValidationFailed e) => e.message,
              'message',
              contains('videoLevel expected <= 31, was 41'),
            ),
      ),
    );
    OutputValidator.validate(job: transcode(), output: output());
  });

  group('worker messages', () {
    test('settings carry everything the worker needs', () {
      expect(WorkerMessages.settings(transcode()), <String, Object?>{
        'width': 1280,
        'height': 720,
        'videoBitrate': 2500000,
        'profile': 'main',
        'level': 31,
        'keyframeIntervalSeconds': 2.0,
        'frameRateMode': 'keep',
        'decimationFactor': 1,
        'frameRateCap': null,
        'expectedFrameRate': 30.0,
        'sourceIsHdr': false,
        'hdrFallback': 'fail',
      });
      expect(WorkerMessages.settings(remux()), isNull);
    });

    test('a remux copies compliant audio and has none otherwise', () {
      expect(WorkerMessages.audioPlan(remux()).mode, AudioMode.passthrough);
      expect(
        WorkerMessages.audioPlan(remux(info: const VideoInfo(hasAudio: false)))
            .mode,
        AudioMode.none,
      );
      expect(
        WorkerMessages.audio(
          const AudioPlan(
            mode: AudioMode.passthrough,
            sampleRate: 48000,
            channels: 2,
            bitrate: 128000,
          ),
        ),
        <String, Object?>{
          'mode': 'passthrough',
          'sampleRate': 48000,
          'channels': 2,
          'bitrate': null,
        },
      );
    });

    test('numbers from JavaScript are read whatever their Dart type', () {
      final VideoInfo info = WorkerMessages.videoInfo(<String, Object?>{
        'container': 'mp4',
        'durationUs': 10000000.0,
        'fileSize': 1234.0,
        'videoCodec': 'h264',
        'videoLevel': 31.0,
        'width': 1280,
        'height': 720.0,
        'rotationDegrees': 0,
        'frameRate': 30,
        'averageFrameRate': 29.97,
        'hdrFormat': 'sdr',
        'hasAudio': false,
        'isFastStart': true,
        'somethingNew': 'ignored',
      });
      expect(info.duration, const Duration(seconds: 10));
      expect(info.fileSize, 1234);
      expect(info.videoLevel, 31);
      expect(info.height, 720);
      expect(info.frameRate, 30.0);
      expect(info.averageFrameRate, 29.97);
      expect(info.container, VideoContainer.mp4);
      expect(info.hdrFormat, HdrFormat.sdr);
      expect(info.audioCodec, isNull);
      expect(WorkerMessages.asInt(double.nan), isNull);
      expect(WorkerMessages.asInt('7'), isNull);
    });

    test('errors and warnings', () {
      final VideoNormalizationException error = WorkerMessages.exception(
        'unsupported_audio_codec',
        'no',
        <String, Object?>{'codec': 'ac3'},
      );
      expect(error, isA<UnsupportedAudioCodec>());
      expect(error.platform, 'web');
      expect(error.details, <String, Object?>{'codec': 'ac3'});
      expect(
        WorkerMessages.exception('made_up', null, null),
        isA<InternalError>(),
      );
      final List<VideoNormalizationWarning> warnings = WorkerMessages.warnings(
        <Object?>[
          <Object?, Object?>{'code': 'c', 'message': 'm'},
          'not a map',
        ],
      );
      expect(warnings.single.code, 'c');
      expect(
        WorkerMessages.stringMap(<Object?, Object?>{
          'a': <Object?, Object?>{'b': 1},
          'c': <Object?>[
            <Object?, Object?>{'d': 2},
          ],
        }),
        <String, Object?>{
          'a': <String, Object?>{'b': 1},
          'c': <Object?>[
            <String, Object?>{'d': 2},
          ],
        },
      );
    });
  });
}
