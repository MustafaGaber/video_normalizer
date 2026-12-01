import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:video_normalizer/video_normalizer.dart';
import 'package:video_player/video_player.dart';

import 'test_io.dart' as io;

const String _fixtureServerOverride = String.fromEnvironment('FIXTURE_SERVER');

/// Where the fixture server runs. Override with
/// `--dart-define=FIXTURE_SERVER=http://host:port`.
final String fixtureServer = _fixtureServerOverride.isNotEmpty
    ? _fixtureServerOverride
    : io.defaultFixtureServer;

/// What an output is expected to be. Used twice: for assertions made in the
/// test with the platform's own reader, and, through the manifest, for the
/// ffprobe checks made on the host by tool/validate_output.py.
class Expectation {
  const Expectation({
    required this.action,
    this.width,
    this.height,
    this.audio = 'aac',
    this.audioSampleRate = 48000,
    this.audioChannels = 2,
    this.profile = 'main',
    this.maxLevel = 31,
    this.maxLongEdge = 1280,
    this.maxShortEdge = 720,
    this.maxFrameRate = 30,
    this.frameRate,
    this.minIndexBytes,
    this.reasons = const <NormalizationReason>[],
  });

  final VideoNormalizationAction action;
  final int? width;
  final int? height;

  /// `aac` or `none`.
  final String audio;
  final int audioSampleRate;
  final int audioChannels;
  final String profile;
  final int maxLevel;
  final int maxLongEdge;
  final int maxShortEdge;
  final double maxFrameRate;
  final double? frameRate;

  /// The least size of the output's index (`moov` box), checked on the host.
  /// Set for long recordings, whose index must still be at the front.
  final int? minIndexBytes;

  /// Reasons the decision must include.
  final List<NormalizationReason> reasons;

  Map<String, Object?> toManifest() => <String, Object?>{
    'action': action.name,
    if (action != VideoNormalizationAction.skipped) ...<String, Object?>{
      'profile': const <String, String>{
        'baseline': 'Baseline',
        'main': 'Main',
        'high': 'High',
      }[profile],
      'maxLevel': maxLevel,
      'maxLongEdge': maxLongEdge,
      'maxShortEdge': maxShortEdge,
      'width': width,
      'height': height,
      'maxFrameRate': maxFrameRate,
      'frameRate': frameRate,
      'audio': audio,
      if (audio != 'none') 'audioSampleRate': audioSampleRate,
      if (audio != 'none') 'audioChannels': audioChannels,
      'bt709': true,
      'noIdentifyingMetadata': true,
      if (minIndexBytes != null) 'minIndexBytes': minIndexBytes,
    },
  };
}

/// One finished run, kept for the manifest.
class RunRecord {
  RunRecord(this.label, this.fixture);

  final String label;
  final String fixture;
  String? action;
  String? errorCode;
  String? output;
  Map<String, Object?> expect = <String, Object?>{};
  Map<String, Object?> extra = <String, Object?>{};

  Map<String, Object?> toJson() => <String, Object?>{
    'label': label,
    'fixture': fixture,
    'action': action,
    'errorCode': errorCode,
    'output': output,
    'expect': expect,
    ...extra,
  };
}

/// Shared state of an integration-test run.
class Harness {
  final VideoNormalizer normalizer = VideoNormalizer.instance;
  final List<RunRecord> records = <RunRecord>[];

  /// The plugin's managed output directory, learnt from the first output.
  String? managedDirectory;

  Future<void> log(String line) => io.hostLog(fixtureServer, line);

  /// Runs [fixture] through `normalize()` and checks the result against
  /// [expect]: in the test with the platform's reader, and by uploading the
  /// output and its expectations for the ffprobe checks on the host.
  Future<VideoNormalizationResult> run(
    String fixture,
    Expectation expect, {
    String? label,
    VideoPreset preset = VideoPreset.compatibility,
    VideoNormalizationConfiguration? configuration,
    SkipPolicy skipPolicy = SkipPolicy.skipWhenCompliant,
    MetadataPolicy metadataPolicy = MetadataPolicy.stripLocation,
    int? targetSizeBytes,
    VideoInput? input,
    bool play = true,
    bool release = true,
    void Function(List<VideoProcessingProgress> events)? onProgress,
  }) async {
    final String name =
        label ?? fixture.replaceAll(RegExp(r'\.[A-Za-z0-9]+$'), '');
    final RunRecord record = RunRecord(name, fixture)
      ..expect = expect.toManifest();
    records.add(record);

    final VideoInput source =
        input ?? await io.loadFixture(fixtureServer, fixture);
    final VideoNormalizationRequest request = VideoNormalizationRequest(
      input: source,
      preset: preset,
      configuration: configuration,
      skipPolicy: skipPolicy,
      metadataPolicy: metadataPolicy,
      targetSizeBytes: targetSizeBytes,
    );
    final List<VideoProcessingProgress> events = <VideoProcessingProgress>[];
    final StreamSubscription<VideoProcessingProgress> subscription = normalizer
        .progress(request.id)
        .listen(events.add);

    final Stopwatch stopwatch = Stopwatch()..start();
    final VideoNormalizationResult result;
    try {
      result = await normalizer.normalize(request);
    } on VideoNormalizationException catch (error) {
      record.errorCode = error.code;
      record.extra['errorMessage'] = error.message;
      record.extra['errorDetails'] = '${error.details}';
      await log(
        '$name: FAILED ${error.code}: ${error.message} ${error.details}',
      );
      rethrow;
    } finally {
      await subscription.cancel();
    }
    stopwatch.stop();

    record.action = result.action.name;
    record.extra['seconds'] = stopwatch.elapsedMilliseconds / 1000;
    record.extra['reasons'] = result.decision.reasons
        .map((NormalizationReason r) => r.name)
        .toList();
    record.extra['warnings'] = result.warnings
        .map((VideoNormalizationWarning w) => w.code)
        .toList();
    record.extra['settings'] = result.settings?.toString();
    record.extra['sourceInfo'] = result.sourceInfo.toMap();
    record.extra['outputInfo'] = result.outputInfo?.toMap();
    record.extra['sourceSize'] = result.statistics.sourceSize;
    record.extra['outputSize'] = result.statistics.outputSize;
    record.extra['stages'] = _distinctStages(events);
    await log(
      '$name: ${result.action.name} in ${record.extra['seconds']} s, '
      '${result.statistics.sourceSize} -> ${result.statistics.outputSize} bytes, '
      'warnings ${record.extra['warnings']}',
    );

    expect_(result.action, expect.action, name, 'action');
    for (final NormalizationReason reason in expect.reasons) {
      expect_(
        result.decision.reasons.contains(reason),
        true,
        name,
        'reason ${reason.name}',
      );
    }
    expectProgress(events, name);
    onProgress?.call(events);

    final VideoOutput output = result.output!;
    if (result.action == VideoNormalizationAction.skipped) {
      expect_(output.isSourceFile, true, name, 'skipped output is the source');
      return result;
    }

    final String? path = output.path;
    if (path != null) {
      managedDirectory ??= io.parentOf(path);
    }

    // ---- assertions with the platform's own reader ----
    // result.outputInfo is what the native validator read; inspect() reads the
    // file again, independently, through the public API.
    final VideoInfo inspected = await normalizer.inspect(
      path != null ? VideoInput.file(path) : VideoInput.blob(output.blob!),
    );
    for (final VideoInfo info in <VideoInfo>[result.outputInfo!, inspected]) {
      expectOutputInfo(info, result.sourceInfo, expect, name);
    }
    expect_(output.size > 0, true, name, 'output size is positive');
    expect_(output.mimeType, 'video/mp4', name, 'mime type');
    expect_(io.outputExists(output), true, name, 'output exists');

    // ---- hand the output to the host for the ffprobe checks ----
    final String uploadName = '$name.out.mp4';
    await io.uploadOutput(fixtureServer, output, uploadName);
    record.output = uploadName;

    // ---- playback cross-check with the platform's own player ----
    if (play) {
      record.extra['playback'] = await playToEnd(output, name);
    }

    if (release) {
      await output.release();
      if (path != null) {
        expect_(
          io.fileExists(path),
          false,
          name,
          'release() deleted the temp file',
        );
      }
    }
    return result;
  }

  /// Runs [fixture] expecting a typed failure, and records it.
  Future<VideoNormalizationException> runExpectingError(
    String fixture,
    String expectedCode, {
    String? label,
    VideoInput? input,
    VideoNormalizationConfiguration? configuration,
    String? destination,
    int? targetSizeBytes,
  }) async {
    final String name =
        label ?? fixture.replaceAll(RegExp(r'\.[A-Za-z0-9]+$'), '');
    final RunRecord record = RunRecord(
      name,
      fixture,
    )..expect = <String, Object?>{'action': 'error', 'errorCode': expectedCode};
    records.add(record);

    final VideoInput source =
        input ?? await io.loadFixture(fixtureServer, fixture);
    final VideoNormalizationRequest request = VideoNormalizationRequest(
      input: source,
      preset: configuration == null
          ? VideoPreset.compatibility
          : VideoPreset.custom,
      configuration: configuration,
      destination: destination,
      targetSizeBytes: targetSizeBytes,
    );
    final List<VideoProcessingProgress> events = <VideoProcessingProgress>[];
    final StreamSubscription<VideoProcessingProgress> subscription = normalizer
        .progress(request.id)
        .listen(events.add);
    try {
      final VideoNormalizationResult result = await normalizer.normalize(
        request,
      );
      record.action = result.action.name;
      fail(
        '$name: expected $expectedCode, but the request succeeded with ${result.action.name}',
      );
    } on VideoNormalizationException catch (error) {
      record
        ..action = 'error'
        ..errorCode = error.code;
      record.extra['errorMessage'] = error.message;
      record.extra['errorDetails'] = '${error.details}';
      record.extra['stages'] = _distinctStages(events);
      await log(
        '$name: ${error.code} (${error.details?['reason']}): ${error.message}',
      );
      expect_(error.code, expectedCode, name, 'error code');
      await pumpEventQueue();
      expect_(
        events.isNotEmpty && events.last.stage == VideoProcessingStage.failed,
        true,
        name,
        'ends as failed',
      );
      return error;
    } finally {
      await subscription.cancel();
    }
  }

  /// Plays [output] with the platform's own player until it ends.
  ///
  /// Returns a short description of what was observed.
  Future<String> playToEnd(VideoOutput output, String name) async {
    final VideoPlayerController controller = io.playerFor(output);
    try {
      await controller.initialize();
      expect_(
        controller.value.hasError,
        false,
        name,
        'player initialised without error',
      );
      final Duration duration = controller.value.duration;
      expect_(
        duration > Duration.zero,
        true,
        name,
        'player reports a duration',
      );
      await controller.setVolume(0);
      await controller.play();
      // A long recording is not played through: its first seconds are, and
      // after a seek its last seconds. The seek also shows that the index is
      // intact at the far end of the file.
      final bool sampled = duration > const Duration(seconds: 30);
      if (sampled) {
        final DateTime startDeadline = DateTime.now().add(
          const Duration(seconds: 45),
        );
        while (controller.value.position < const Duration(seconds: 3) &&
            DateTime.now().isBefore(startDeadline)) {
          if (controller.value.hasError) {
            fail('$name: playback error: ${controller.value.errorDescription}');
          }
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
        expect_(
          controller.value.position >= const Duration(seconds: 3),
          true,
          name,
          'the first seconds played',
        );
        await controller.seekTo(duration - const Duration(seconds: 5));
      }
      final DateTime deadline = DateTime.now().add(
        sampled
            ? const Duration(seconds: 90)
            : duration * 3 + const Duration(seconds: 30),
      );
      while (!controller.value.isCompleted &&
          DateTime.now().isBefore(deadline)) {
        if (controller.value.hasError) {
          fail('$name: playback error: ${controller.value.errorDescription}');
        }
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      expect_(
        controller.value.isCompleted,
        true,
        name,
        'playback reached the end',
      );
      return '${sampled ? 'played the start and the end of' : 'played'} '
          '${duration.inMilliseconds} ms, '
          '${controller.value.size.width.round()}x${controller.value.size.height.round()}';
    } finally {
      await controller.dispose();
    }
  }

  /// Uploads the manifest that tool/validate_output.py reads.
  Future<void> uploadManifest(String name) async {
    final Map<String, Object?> manifest = <String, Object?>{
      'platform': io.platformLabel,
      'preset': 'compatibility',
      'entries': records.map((RunRecord r) => r.toJson()).toList(),
    };
    await io.uploadText(
      fixtureServer,
      name,
      const JsonEncoder.withIndent('  ').convert(manifest),
    );
  }

  static List<String> _distinctStages(List<VideoProcessingProgress> events) {
    final List<String> stages = <String>[];
    for (final VideoProcessingProgress event in events) {
      if (stages.isEmpty || stages.last != event.stage.name) {
        stages.add(event.stage.name);
      }
    }
    return stages;
  }
}

/// `expect` with the fixture name in the failure message.
void expect_(Object? actual, Object? matcher, String name, String what) {
  expect(actual, matcher, reason: '$name: $what');
}

/// Checks a [VideoInfo] read back from an output against [expect].
void expectOutputInfo(
  VideoInfo info,
  VideoInfo source,
  Expectation expect,
  String name,
) {
  expect_(info.container, VideoContainer.mp4, name, 'container');
  expect_(info.isFastStart, true, name, 'moov before mdat');
  expect_(info.videoTrackCount, 1, name, 'one video track');
  expect_(info.otherTrackCount, 0, name, 'no extra tracks');
  expect_(info.videoCodec, VideoCodec.h264, name, 'video codec');
  expect_(
    info.videoProfile,
    anyOf(<String>[
      expect.profile,
      if (expect.profile == 'baseline') 'constrained_baseline',
    ]),
    name,
    'profile',
  );
  expect_(info.videoLevel, lessThanOrEqualTo(expect.maxLevel), name, 'level');
  expect_(info.rotationDegrees, 0, name, 'upright without rotation metadata');
  if (expect.width != null) {
    expect_(info.displayWidth, expect.width, name, 'width');
  }
  if (expect.height != null) {
    expect_(info.displayHeight, expect.height, name, 'height');
  }
  final int longEdge = info.width! > info.height! ? info.width! : info.height!;
  final int shortEdge = info.width! > info.height! ? info.height! : info.width!;
  expect_(longEdge, lessThanOrEqualTo(expect.maxLongEdge), name, 'long edge');
  expect_(
    shortEdge,
    lessThanOrEqualTo(expect.maxShortEdge),
    name,
    'short edge',
  );
  expect_(
    info.width!.isEven && info.height!.isEven,
    true,
    name,
    'even dimensions',
  );

  final double limit = expect.maxFrameRate * 1.005;
  if (info.averageFrameRate != null) {
    expect_(
      info.averageFrameRate,
      lessThanOrEqualTo(limit),
      name,
      'average frame rate',
    );
  }
  if (expect.frameRate != null && info.averageFrameRate != null) {
    expect_(
      info.averageFrameRate,
      closeTo(expect.frameRate!, 0.6),
      name,
      'frame rate',
    );
  }
  expect_(info.bitDepth, 8, name, '8-bit');
  expect_(info.hdrFormat, HdrFormat.sdr, name, 'SDR');

  if (expect.audio == 'none') {
    expect_(info.hasAudio, false, name, 'no audio');
  } else {
    expect_(info.hasAudio, true, name, 'has audio');
    expect_(info.audioTrackCount, 1, name, 'one audio track');
    expect_(info.audioCodec, AudioCodec.aac, name, 'audio codec');
    expect_(info.audioProfile, 'lc', name, 'AAC-LC');
    expect_(
      info.audioSampleRate,
      expect.audioSampleRate,
      name,
      'audio sample rate',
    );
    expect_(info.audioChannels, expect.audioChannels, name, 'audio channels');
  }

  final Duration? sourceDuration = source.duration;
  final Duration? duration = info.duration;
  if (sourceDuration != null && duration != null) {
    expect_(
      (duration - sourceDuration).inMicroseconds.abs(),
      lessThanOrEqualTo(40000),
      name,
      'duration within 40 ms of the source (${duration.inMicroseconds} vs ${sourceDuration.inMicroseconds} us)',
    );
  }
  expect_(info.hasLocationMetadata, false, name, 'no location metadata');
  expect_(info.hasDeviceMetadata, false, name, 'no device metadata');
}

/// Checks the shape of a request's progress stream.
void expectProgress(List<VideoProcessingProgress> events, String name) {
  expect_(events, isNotEmpty, name, 'progress events were delivered');
  expect_(
    events.first.stage,
    VideoProcessingStage.initializing,
    name,
    'first stage',
  );
  expect_(
    events.last.stage,
    VideoProcessingStage.completed,
    name,
    'last stage',
  );
  // Fractions come from the engine: within a stage they never go backwards,
  // and they are always inside 0..1.
  VideoProcessingStage? stage;
  double previous = 0;
  for (final VideoProcessingProgress event in events) {
    if (event.stage != stage) {
      stage = event.stage;
      previous = 0;
    }
    final double? fraction = event.fraction;
    if (fraction != null) {
      expect_(fraction, inInclusiveRange(0.0, 1.0), name, 'fraction range');
      expect_(
        fraction,
        greaterThanOrEqualTo(previous),
        name,
        'fraction is monotonic in ${event.stage.name}',
      );
      previous = fraction;
    }
  }
  // At most four events per second, plus the terminal one.
  for (int i = 0; i < events.length; i++) {
    final Duration windowEnd = events[i].elapsed + const Duration(seconds: 1);
    final int inWindow = events
        .skip(i)
        .takeWhile((VideoProcessingProgress e) => e.elapsed < windowEnd)
        .length;
    expect_(
      inWindow,
      lessThanOrEqualTo(5),
      name,
      'at most 4 progress events per second',
    );
  }
}
