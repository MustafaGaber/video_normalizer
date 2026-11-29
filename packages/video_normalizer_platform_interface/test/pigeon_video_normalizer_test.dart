import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_normalizer_platform_interface/src/pigeon/messages.g.dart'
    as pigeon;
import 'package:video_normalizer_platform_interface/video_normalizer_platform_interface.dart';

import 'support/info.dart';

/// A host API that never touches a channel. It records what it was asked and
/// answers from canned values, so these tests exercise the Dart mapping only.
class FakeHostApi extends pigeon.VideoNormalizerHostApi {
  pigeon.PlatformInput? lastInput;
  pigeon.PlatformJobSpec? lastSpec;
  final List<String> cancelled = <String>[];
  final List<String> released = <String>[];
  int? maxConcurrent;
  Object? error;
  pigeon.PlatformVideoInfo info = pigeon.PlatformVideoInfo();
  pigeon.PlatformJobResult? jobResult;

  Future<T> _answer<T>(T value) async {
    final Object? failure = error;
    if (failure != null) {
      throw failure;
    }
    return value;
  }

  @override
  Future<pigeon.PlatformVideoInfo> inspect(pigeon.PlatformInput input) {
    lastInput = input;
    return _answer(info);
  }

  @override
  Future<pigeon.PlatformCapabilities> getCapabilities() => _answer(
    pigeon.PlatformCapabilities(
        platform: 'android',
        encoders: <pigeon.PlatformEncoderInfo>[
          pigeon.PlatformEncoderInfo(
              name: 'c2.android.avc.encoder',
              codec: 'h264',
              isHardwareAccelerated: false,
            )
            ..maxWidth = 2048
            ..maxHeight = 2048
            ..profiles = <String>['baseline', 'main', 'unknown_profile']
            ..maxLevels = <int>[41, 62, 31],
        ],
      )
      ..osVersion = '34'
      ..backend = 'media3-transformer 1.11.1'
      ..canEncodeH264 = true
      ..canEncodeAac = true
      ..maxEncodeWidth = 2048
      ..maxEncodeHeight = 2048
      ..hasHardwareH264Encoder = false
      ..supportsHdrToSdrToneMapping = false
      ..hdrToneMappingDetail = 'EXT_YUV_target missing',
  );

  @override
  Future<pigeon.PlatformJobResult> runJob(pigeon.PlatformJobSpec spec) {
    lastSpec = spec;
    return _answer(
      jobResult ??
          (pigeon.PlatformJobResult(
            outputPath: '/cache/video_normalizer/${spec.requestId}.mp4',
            outputSizeBytes: 2925000,
            outputInfo: pigeon.PlatformVideoInfo()
              ..container = 'mp4'
              ..videoCodec = 'h264'
              ..width = 1280
              ..height = 720,
            warnings: <pigeon.PlatformWarning>[
              pigeon.PlatformWarning(
                code: 'encoder_level_lowered',
                message: 'Level 3.1 -> 3.0',
              ),
            ],
            processingTimeMs: 4200,
          )..videoEncoderName = 'c2.android.avc.encoder'),
    );
  }

  @override
  Future<bool> cancelJob(String requestId) {
    cancelled.add(requestId);
    return _answer(true);
  }

  @override
  Future<void> setMaxConcurrentJobs(int maxConcurrentJobs) {
    maxConcurrent = maxConcurrentJobs;
    return _answer<void>(null);
  }

  @override
  Future<int> cleanupTemporaryFiles() => _answer(3);

  @override
  Future<void> releaseOutput(String path) {
    released.add(path);
    return _answer<void>(null);
  }
}

void main() {
  late FakeHostApi api;
  late StreamController<pigeon.PlatformProgressEvent> events;
  late PigeonVideoNormalizer platform;

  setUp(() {
    api = FakeHostApi();
    events = StreamController<pigeon.PlatformProgressEvent>.broadcast();
    platform = PigeonVideoNormalizer(
      platformName: 'android',
      api: api,
      events: events.stream,
    );
  });

  tearDown(() => events.close());

  final VideoNormalizationConfiguration compatibility =
      VideoNormalizationConfiguration.compatibility;

  EngineJob transcodeJob({VideoInfo? info, String? destination}) {
    final VideoInfo source = info ?? phoneRecording();
    return EngineJob(
      requestId: 'req-1',
      input: const VideoInput.file('/videos/lesson.mov'),
      action: VideoNormalizationAction.transcoded,
      sourceInfo: source,
      settings: const EncoderSettingsResolver().resolve(
        info: source,
        configuration: compatibility,
      ),
      stripLocationMetadata: true,
      destination: destination,
    );
  }

  group('inputs', () {
    test('each input kind is sent as its own kind', () async {
      await platform.inspect(const VideoInput.file('/a/b.mp4'));
      expect(
        (api.lastInput!.kind, api.lastInput!.value),
        (pigeon.PlatformInputKind.filePath, '/a/b.mp4'),
      );

      await platform.inspect(
        const VideoInput.contentUri('content://media/external/video/7'),
      );
      expect(
        (api.lastInput!.kind, api.lastInput!.value),
        (
          pigeon.PlatformInputKind.contentUri,
          'content://media/external/video/7',
        ),
      );

      await platform.inspect(
        const VideoInput.fileUrl('file:///private/tmp/a.mov'),
      );
      expect(
        (api.lastInput!.kind, api.lastInput!.value),
        (pigeon.PlatformInputKind.fileUrl, 'file:///private/tmp/a.mov'),
      );
    });
  });

  group('inspect', () {
    test(
      'every field crosses the channel, tokens become enums, nulls stay null',
      () async {
        api.info = pigeon.PlatformVideoInfo()
          ..container = 'mov'
          ..majorBrand = 'qt  '
          ..isFastStart = false
          ..durationUs = 10033333
          ..fileSizeBytes = 48123456
          ..videoTrackCount = 1
          ..audioTrackCount = 1
          ..otherTrackCount = 2
          ..videoCodec = 'hevc'
          ..videoCodecRaw = 'video/hevc'
          ..videoProfile = 'main10'
          ..videoLevel = 51
          ..width = 1920
          ..height = 1080
          ..rotationDegrees = 90
          ..frameRate = 29.97
          ..averageFrameRate = 29.95
          ..videoBitrate = 38000000
          ..bitDepth = 10
          ..colorPrimaries = 'bt2020'
          ..colorTransfer = 'hlg'
          ..colorRange = 'limited'
          ..hdrFormat = 'hlg'
          ..hasAudio = true
          ..audioCodec = 'aac'
          ..audioCodecRaw = 'audio/mp4a-latm'
          ..audioProfile = 'lc'
          ..audioSampleRate = 48000
          ..audioChannels = 2
          ..audioBitrate = 192000
          ..hasLocationMetadata = true
          ..hasDeviceMetadata = true;

        final VideoInfo info = await platform.inspect(
          const VideoInput.file('/x.mov'),
        );
        expect(info.container, VideoContainer.mov);
        expect(info.majorBrand, 'qt  ');
        expect(info.isFastStart, isFalse);
        expect(info.duration, const Duration(microseconds: 10033333));
        expect(info.fileSize, 48123456);
        expect(
          (info.videoTrackCount, info.audioTrackCount, info.otherTrackCount),
          (1, 1, 2),
        );
        expect(info.videoCodec, VideoCodec.hevc);
        expect(info.videoCodecRaw, 'video/hevc');
        expect((info.videoProfile, info.videoLevel), ('main10', 51));
        expect(
          (info.width, info.height, info.rotationDegrees),
          (1920, 1080, 90),
        );
        expect((info.displayWidth, info.displayHeight), (1080, 1920));
        expect((info.frameRate, info.averageFrameRate), (29.97, 29.95));
        expect((info.videoBitrate, info.bitDepth), (38000000, 10));
        expect(
          (info.colorPrimaries, info.colorTransfer, info.colorRange),
          ('bt2020', 'hlg', 'limited'),
        );
        expect(info.hdrFormat, HdrFormat.hlg);
        expect(info.hasAudio, isTrue);
        expect(info.audioCodec, AudioCodec.aac);
        expect(
          (info.audioProfile, info.audioSampleRate, info.audioChannels),
          ('lc', 48000, 2),
        );
        expect(info.audioBitrate, 192000);
        expect(
          (info.hasLocationMetadata, info.hasDeviceMetadata),
          (true, true),
        );
      },
    );

    test('an empty platform answer maps to an all-null VideoInfo', () async {
      final VideoInfo info = await platform.inspect(
        const VideoInput.file('/x.mp4'),
      );
      expect(info.toMap().values, everyElement(isNull));
    });

    test(
      'unknown codec tokens become "other"; an unknown HDR token stays unknown',
      () async {
        api.info = pigeon.PlatformVideoInfo()
          ..videoCodec = 'theora'
          ..audioCodec = 'wma'
          ..container = 'avi'
          ..hdrFormat = 'future_hdr';
        final VideoInfo info = await platform.inspect(
          const VideoInput.file('/x.avi'),
        );
        expect(info.videoCodec, VideoCodec.other);
        expect(info.audioCodec, AudioCodec.other);
        expect(info.container, VideoContainer.other);
        expect(info.hdrFormat, isNull);
      },
    );

    test('a channel error becomes the typed exception of its code', () async {
      api.error = PlatformException(
        code: 'invalid_input',
        message: 'File does not exist: /nope.mp4',
        details: <Object?, Object?>{'path': '/nope.mp4'},
      );
      await expectLater(
        platform.inspect(const VideoInput.file('/nope.mp4')),
        throwsA(
          isA<InvalidInput>()
              .having((InvalidInput e) => e.platform, 'platform', 'android')
              .having(
                (InvalidInput e) => e.message,
                'message',
                contains('/nope.mp4'),
              )
              .having(
                (InvalidInput e) => e.details,
                'details',
                containsPair('path', '/nope.mp4'),
              ),
        ),
      );
    });
  });

  group('capabilities', () {
    test('encoders, limits and HDR support are mapped', () async {
      final VideoCapabilities capabilities = await platform.capabilities();
      expect(capabilities.platform, 'android');
      expect(capabilities.osVersion, '34');
      expect(capabilities.backend, 'media3-transformer 1.11.1');
      expect(
        (capabilities.canEncodeH264, capabilities.canEncodeAac),
        (true, true),
      );
      expect(
        (capabilities.maxEncodeWidth, capabilities.maxEncodeHeight),
        (2048, 2048),
      );
      expect(capabilities.hasHardwareH264Encoder, isFalse);
      expect(capabilities.supportsHdrToSdrToneMapping, isFalse);
      expect(capabilities.hdrToneMappingDetail, 'EXT_YUV_target missing');
      expect(capabilities.isSupported, isTrue);
      expect(
        capabilities.isSecureContext,
        isNull,
        reason: 'web-only fields stay null',
      );

      final VideoEncoderCapability encoder = capabilities.encoders.single;
      expect(encoder.name, 'c2.android.avc.encoder');
      expect(encoder.isHardwareAccelerated, isFalse);
      expect(
        encoder.maxLevelByProfile[H264Profile.baseline],
        H264Level.level41,
      );
      // Level 6.2 is above what this package models: it is capped, not dropped.
      expect(encoder.maxLevelByProfile[H264Profile.main], H264Level.level52);
      expect(
        encoder.maxLevelByProfile,
        hasLength(2),
        reason: 'the unknown profile is ignored',
      );
    });
  });

  group('runJob', () {
    test('a transcode spec carries every resolved setting', () async {
      await platform.runJob(transcodeJob());
      final pigeon.PlatformJobSpec spec = api.lastSpec!;
      expect(spec.requestId, 'req-1');
      expect(spec.action, pigeon.PlatformJobAction.transcode);
      expect(
        (spec.input.kind, spec.input.value),
        (pigeon.PlatformInputKind.filePath, '/videos/lesson.mov'),
      );
      expect(spec.destinationPath, isNull);
      expect(spec.stripLocationMetadata, isTrue);
      expect((spec.width, spec.height), (1280, 720));
      expect(spec.videoBitrate, 2211840);
      expect((spec.h264Profile, spec.h264Level), ('main', 31));
      expect(spec.keyframeIntervalSeconds, 2);
      expect(spec.maxBFrames, 0);
      expect(spec.frameDecimationFactor, 2);
      expect(spec.frameRateCap, isNull);
      expect(spec.sourceFrameRate, 60);
      expect(spec.expectedFrameRate, 30);
      expect(spec.sourceIsHdr, isTrue);
      expect(spec.allowHdrPassThrough, isFalse);
      expect(spec.audioMode, pigeon.PlatformAudioMode.passthrough);
      expect((spec.audioSampleRate, spec.audioChannels), (48000, 2));
      expect(spec.sourceDurationUs, 10000000);
      expect(spec.estimatedOutputBytes, greaterThan(2900000));
    });

    test('a timestamp cap is sent instead of a decimation factor', () async {
      await platform.runJob(
        transcodeJob(
          info: phoneRecording(<String, Object?>{
            'frameRate': 40.0,
            'averageFrameRate': 40.0,
          }),
        ),
      );
      final pigeon.PlatformJobSpec spec = api.lastSpec!;
      expect(spec.frameDecimationFactor, isNull);
      expect(spec.frameRateCap, 30);
      expect(
        spec.expectedFrameRate,
        isNull,
        reason: 'a capped rate is validated against the cap',
      );
    });

    test('audio that must be encoded carries its target format', () async {
      await platform.runJob(
        transcodeJob(
          info: phoneRecording(<String, Object?>{
            'audioCodec': AudioCodec.pcm,
            'audioProfile': null,
            'audioChannels': 1,
            'audioSampleRate': 44100,
          }),
        ),
      );
      final pigeon.PlatformJobSpec spec = api.lastSpec!;
      expect(spec.audioMode, pigeon.PlatformAudioMode.encode);
      expect(
        (spec.audioSampleRate, spec.audioChannels, spec.audioBitrate),
        (44100, 1, 96000),
      );
    });

    test('HdrFallback.passThrough is forwarded', () async {
      final VideoInfo source = phoneRecording();
      await platform.runJob(
        EngineJob(
          requestId: 'req-hdr',
          input: const VideoInput.file('/a.mov'),
          action: VideoNormalizationAction.transcoded,
          sourceInfo: source,
          settings: const EncoderSettingsResolver().resolve(
            info: source,
            configuration: compatibility.copyWith(
              hdrFallback: HdrFallback.passThrough,
            ),
          ),
          stripLocationMetadata: false,
        ),
      );
      expect(api.lastSpec!.allowHdrPassThrough, isTrue);
      expect(api.lastSpec!.stripLocationMetadata, isFalse);
    });

    test(
      'a remux spec has no encoder settings and estimates the source size',
      () async {
        final VideoInfo source = makeInfo(<String, Object?>{
          'hasLocationMetadata': true,
          'fileSize': 5000000,
        });
        await platform.runJob(
          EngineJob(
            requestId: 'req-2',
            input: const VideoInput.contentUri('content://media/9'),
            action: VideoNormalizationAction.remuxed,
            sourceInfo: source,
            stripLocationMetadata: true,
          ),
        );
        final pigeon.PlatformJobSpec spec = api.lastSpec!;
        expect(spec.action, pigeon.PlatformJobAction.remux);
        expect(spec.input.kind, pigeon.PlatformInputKind.contentUri);
        expect(spec.width, isNull);
        expect(spec.videoBitrate, isNull);
        expect(spec.h264Profile, isNull);
        expect(spec.audioMode, pigeon.PlatformAudioMode.passthrough);
        expect(spec.estimatedOutputBytes, 5000000);
        expect(spec.expectedFrameRate, 30);
        expect(spec.sourceIsHdr, isFalse);
      },
    );

    test('a remux of a silent source sends audio mode none', () async {
      await platform.runJob(
        EngineJob(
          requestId: 'req-3',
          input: const VideoInput.file('/silent.mp4'),
          action: VideoNormalizationAction.remuxed,
          sourceInfo: makeInfo(<String, Object?>{
            'hasAudio': false,
            'audioTrackCount': 0,
          }),
          stripLocationMetadata: true,
        ),
      );
      expect(api.lastSpec!.audioMode, pigeon.PlatformAudioMode.none);
    });

    test(
      'the result becomes a file output with info, warnings and encoder name',
      () async {
        final EngineJobResult result = await platform.runJob(transcodeJob());
        expect(result.output.path, '/cache/video_normalizer/req-1.mp4');
        expect(result.output.size, 2925000);
        expect(result.output.mimeType, 'video/mp4');
        expect(result.output.isSourceFile, isFalse);
        expect(result.output.blob, isNull);
        expect(result.outputInfo.videoCodec, VideoCodec.h264);
        expect(
          (result.outputInfo.width, result.outputInfo.height),
          (1280, 720),
        );
        expect(
          result.warnings.single.code,
          VideoNormalizationWarning.encoderLevelLowered,
        );
        expect(result.videoEncoderName, 'c2.android.avc.encoder');
      },
    );

    test(
      'cancellation reported by the platform becomes NormalizationCancelled',
      () async {
        api.error = PlatformException(
          code: 'cancelled',
          message: 'Cancelled by caller',
        );
        await expectLater(
          platform.runJob(transcodeJob()),
          throwsA(isA<NormalizationCancelled>()),
        );
      },
    );
  });

  group('outputs', () {
    test('release deletes a managed temp file exactly once', () async {
      final EngineJobResult result = await platform.runJob(transcodeJob());
      await result.output.release();
      await result.output.release();
      expect(api.released, <String>['/cache/video_normalizer/req-1.mp4']);
    });

    test(
      'release never deletes an output written to a caller destination',
      () async {
        api.jobResult = pigeon.PlatformJobResult(
          outputPath: '/sdcard/Movies/out.mp4',
          outputSizeBytes: 10,
          outputInfo: pigeon.PlatformVideoInfo(),
          warnings: <pigeon.PlatformWarning>[],
          processingTimeMs: 1,
        );
        final EngineJobResult result = await platform.runJob(
          transcodeJob(destination: '/sdcard/Movies/out.mp4'),
        );
        expect(api.lastSpec!.destinationPath, '/sdcard/Movies/out.mp4');
        await result.output.release();
        expect(api.released, isEmpty);
      },
    );

    test(
      'a skipped file source is its own output and is never deleted',
      () async {
        final VideoOutput output = await platform.outputForSource(
          const VideoInput.file('/videos/ok.mp4'),
          makeInfo(<String, Object?>{'fileSize': 777}),
        );
        expect(output.isSourceFile, isTrue);
        expect(output.path, '/videos/ok.mp4');
        expect(output.size, 777);
        expect(
          (output as FileVideoOutput).sourceInput,
          const VideoInput.file('/videos/ok.mp4'),
        );
        await output.release();
        expect(api.released, isEmpty);
      },
    );

    test(
      'a skipped content URI has no path; the original input is exposed',
      () async {
        final VideoOutput output = await platform.outputForSource(
          const VideoInput.contentUri('content://media/5'),
          makeInfo(),
        );
        expect(output.isSourceFile, isTrue);
        expect(output.path, isNull);
        expect(
          (output as FileVideoOutput).sourceInput,
          const VideoInput.contentUri('content://media/5'),
        );
      },
    );

    test('web-only members say so instead of pretending', () async {
      final EngineJobResult result = await platform.runJob(transcodeJob());
      expect(() => result.output.objectUrl(), throwsUnsupportedError);
      expect(() => result.output.download('x.mp4'), throwsUnsupportedError);
      expect(() => result.output.revokeObjectUrl(), returnsNormally);
    });
  });

  group('other calls', () {
    test(
      'cancelJob, setMaxConcurrentJobs and cleanupTemporaryFiles are forwarded',
      () async {
        expect(await platform.cancelJob('req-9'), isTrue);
        expect(api.cancelled, <String>['req-9']);
        await platform.setMaxConcurrentJobs(2);
        expect(api.maxConcurrent, 2);
        expect(await platform.cleanupTemporaryFiles(), 3);
      },
    );

    test('platformName is reported', () {
      expect(platform.platformName, 'android');
      expect(
        PigeonVideoNormalizer(platformName: 'ios', api: api).platformName,
        'ios',
      );
    });
  });

  group('progress events', () {
    test(
      'events are mapped; unknown stages are dropped; fractions are clamped',
      () async {
        final List<EngineProgressEvent> received = <EngineProgressEvent>[];
        final StreamSubscription<EngineProgressEvent> subscription = platform
            .progressEvents
            .listen(received.add);
        events
          ..add(
            pigeon.PlatformProgressEvent(requestId: 'a', stage: 'transcoding')
              ..fraction = 0.25,
          )
          ..add(
            pigeon.PlatformProgressEvent(requestId: 'a', stage: 'not_a_stage')
              ..fraction = 0.5,
          )
          ..add(pigeon.PlatformProgressEvent(requestId: 'b', stage: 'remuxing'))
          ..add(
            pigeon.PlatformProgressEvent(requestId: 'a', stage: 'transcoding')
              ..fraction = 1.7,
          )
          ..add(
            pigeon.PlatformProgressEvent(requestId: 'a', stage: 'validating')
              ..fraction = double.nan,
          );
        await pumpEventQueue();
        await subscription.cancel();

        expect(received, hasLength(4));
        expect(
          (received[0].requestId, received[0].stage, received[0].fraction),
          ('a', VideoProcessingStage.transcoding, 0.25),
        );
        expect(
          (received[1].requestId, received[1].stage, received[1].fraction),
          ('b', VideoProcessingStage.remuxing, null),
        );
        expect(received[2].fraction, 1.0);
        expect(
          (received[3].stage, received[3].fraction),
          (VideoProcessingStage.validating, null),
        );
      },
    );

    test('the same stream instance is returned every time', () {
      expect(
        identical(platform.progressEvents, platform.progressEvents),
        isTrue,
      );
    });
  });
}
