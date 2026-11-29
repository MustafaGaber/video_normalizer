// A stand-alone entry point, not a test: it proves that a *release* build
// works on a device. Release builds are what apps ship, and they differ from
// the debug builds the integration tests run: the Kotlin and Java code has
// been shrunk and renamed by R8, and there is no VM service to drive a test
// framework. So this program drives the plugin itself and reports to the
// fixture server (tool/fixture_server.py) and to logcat.
//
//   flutter build apk --release -t integration_test/release_check.dart
//   adb install -r build/app/outputs/flutter-apk/app-release.apk
//   adb shell am start -n com.kidgenix.video_normalizer_example/.MainActivity
//
// tool/run_android_release_check.ps1 does all of that, waits for the line
// "VN_RELEASE_CHECK DONE" and validates the uploaded outputs with ffprobe.
//
// ignore_for_file: avoid_print, public_member_api_docs

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:video_normalizer/video_normalizer.dart';

const String _server = String.fromEnvironment(
  'FIXTURE_SERVER',
  defaultValue: 'http://10.0.2.2:8765',
);

/// The directory under test_outputs/ on the host that receives the results.
const String _label = String.fromEnvironment(
  'OUTPUT_LABEL',
  defaultValue: 'android-release',
);

const String _tag = 'VN_RELEASE_CHECK';

final HttpClient _client = HttpClient()
  ..connectionTimeout = const Duration(seconds: 10);

final ValueNotifier<List<String>> _lines = ValueNotifier<List<String>>(
  <String>[],
);

final List<Map<String, Object?>> _entries = <Map<String, Object?>>[];
int _passed = 0;
int _failed = 0;

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const _ReleaseCheckApp());
  unawaited(_run());
}

class _ReleaseCheckApp extends StatelessWidget {
  const _ReleaseCheckApp();

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: ColoredBox(
        color: const Color(0xFF101418),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 48, 12, 12),
          child: ValueListenableBuilder<List<String>>(
            valueListenable: _lines,
            builder: (BuildContext context, List<String> lines, Widget? _) {
              return Text(
                lines.join('\n'),
                style: const TextStyle(
                  color: Color(0xFFE6E6E6),
                  fontSize: 12,
                  height: 1.3,
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

Future<void> _log(String line) async {
  print('$_tag $line');
  _lines.value = <String>[..._lines.value, line];
  try {
    final List<int> bytes = utf8.encode(line);
    final HttpClientRequest request = await _client.postUrl(
      Uri.parse('$_server/log/$_label'),
    );
    request.contentLength = bytes.length;
    request.add(bytes);
    await (await request.close()).drain<void>();
  } on Object catch (error) {
    print('$_tag (host log unavailable: $error)');
  }
}

Future<void> _step(String name, Future<String> Function() body) async {
  final Stopwatch stopwatch = Stopwatch()..start();
  try {
    final String detail = await body().timeout(const Duration(minutes: 8));
    _passed++;
    await _log(
      '$name: OK in ${stopwatch.elapsedMilliseconds} ms${detail.isEmpty ? '' : ' - $detail'}',
    );
  } on Object catch (error) {
    _failed++;
    await _log('$name: FAIL after ${stopwatch.elapsedMilliseconds} ms: $error');
  }
}

void _require(bool condition, String what) {
  if (!condition) {
    throw StateError(what);
  }
}

Future<String> _download(String name) async {
  final Directory directory = Directory(
    '${Directory.systemTemp.path}/vn_release_check',
  );
  if (!directory.existsSync()) {
    directory.createSync(recursive: true);
  }
  final File file = File('${directory.path}/$name');
  final HttpClientRequest request = await _client.getUrl(
    Uri.parse('$_server/fixtures/$name'),
  );
  final HttpClientResponse response = await request.close();
  if (response.statusCode != HttpStatus.ok) {
    await response.drain<void>();
    throw StateError('fixture $name: HTTP ${response.statusCode}');
  }
  await response.pipe(file.openWrite());
  return file.path;
}

Future<void> _put(String name, Stream<List<int>> body, int length) async {
  final HttpClientRequest request = await _client.putUrl(
    Uri.parse('$_server/outputs/$_label/$name'),
  );
  request.contentLength = length;
  await request.addStream(body);
  final HttpClientResponse response = await request.close();
  await response.drain<void>();
  if (response.statusCode != HttpStatus.created) {
    throw StateError('upload of $name: HTTP ${response.statusCode}');
  }
}

Future<void> _putText(String name, String text) {
  final List<int> bytes = utf8.encode(text);
  return _put(name, Stream<List<int>>.value(bytes), bytes.length);
}

/// The expectations tool/validate_output.py checks with ffprobe for an output
/// of the Compatibility preset.
Map<String, Object?> _compatibility(
  String action, {
  required int width,
  required int height,
}) => <String, Object?>{
  'action': action,
  'profile': 'Main',
  'maxLevel': 31,
  'maxLongEdge': 1280,
  'maxShortEdge': 720,
  'width': width,
  'height': height,
  'maxFrameRate': 30,
  'frameRate': 30,
  'audio': 'aac',
  'audioSampleRate': 48000,
  'audioChannels': 2,
  'bt709': true,
  'noIdentifyingMetadata': true,
};

/// Normalizes [fixture], uploads the output and records it for the host.
Future<String> _normalize(
  String fixture,
  Map<String, Object?> expect, {
  SkipPolicy skipPolicy = SkipPolicy.skipWhenCompliant,
  String? label,
}) async {
  final String name =
      label ?? fixture.replaceAll(RegExp(r'\.[A-Za-z0-9]+$'), '');
  final Map<String, Object?> entry = <String, Object?>{
    'label': name,
    'fixture': fixture,
    'expect': expect,
  };
  _entries.add(entry);

  final VideoNormalizer normalizer = VideoNormalizer.instance;
  final String path = await _download(fixture);
  final int sourceSize = File(path).lengthSync();
  final VideoNormalizationRequest request = VideoNormalizationRequest(
    input: VideoInput.file(path),
    skipPolicy: skipPolicy,
  );
  final List<VideoProcessingProgress> events = <VideoProcessingProgress>[];
  final StreamSubscription<VideoProcessingProgress> subscription = normalizer
      .progress(request.id)
      .listen(events.add);
  final VideoNormalizationResult result;
  try {
    result = await normalizer.normalize(request);
  } on VideoNormalizationException catch (error) {
    entry['action'] = 'error';
    entry['errorCode'] = error.code;
    entry['errorMessage'] = error.message;
    entry['errorDetails'] = '${error.details}';
    rethrow;
  } finally {
    await subscription.cancel();
  }
  entry['action'] = result.action.name;
  entry['reasons'] = result.decision.reasons
      .map((NormalizationReason r) => r.name)
      .toList();
  entry['warnings'] = result.warnings
      .map((VideoNormalizationWarning w) => w.code)
      .toList();
  entry['outputInfo'] = result.outputInfo?.toMap();

  _require(
    result.action.name == expect['action'],
    'action ${result.action.name}, expected ${expect['action']}',
  );
  _require(events.isNotEmpty, 'no progress events were delivered');
  _require(
    events.last.stage == VideoProcessingStage.completed,
    'last progress stage is ${events.last.stage.name}',
  );
  _require(
    File(path).lengthSync() == sourceSize,
    'the source file changed size',
  );

  final VideoOutput output = result.output!;
  if (result.action == VideoNormalizationAction.skipped) {
    _require(output.isSourceFile, 'a skipped output must be the source');
    return 'reasons ${entry['reasons']}';
  }

  final File file = File(output.path!);
  _require(file.existsSync(), 'the output file does not exist');
  final String uploadName = '$name.out.mp4';
  await _put(uploadName, file.openRead(), file.lengthSync());
  entry['output'] = uploadName;
  await output.release();
  _require(!file.existsSync(), 'release() did not delete the temp file');

  final VideoInfo info = result.outputInfo!;
  return '${result.action.name} $sourceSize -> ${result.statistics.outputSize} bytes, '
      '${info.videoCodec?.token} ${info.videoProfile} L${info.videoLevel} '
      '${info.width}x${info.height}, ${events.length} progress events, '
      'warnings ${entry['warnings']}';
}

Future<void> _run() async {
  final VideoNormalizer normalizer = VideoNormalizer.instance;
  await _log(
    '--- release check on ${Platform.operatingSystem} '
    '${Platform.operatingSystemVersion} (${Platform.version.split(' ').first}) ---',
  );

  await _step('capabilities', () async {
    final VideoCapabilities capabilities = await normalizer.capabilities();
    _require(capabilities.isSupported, 'the platform reports unsupported');
    _require(capabilities.canEncodeH264 ?? false, 'no H.264 encoder');
    _require(capabilities.canEncodeAac ?? false, 'no AAC encoder');
    await _putText(
      'capabilities.json',
      const JsonEncoder.withIndent('  ').convert(<String, Object?>{
        'backend': capabilities.backend,
        'platform': capabilities.platform,
        'osVersion': capabilities.osVersion,
        'supportsHdrToSdrToneMapping': capabilities.supportsHdrToSdrToneMapping,
        'maxEncodeWidth': capabilities.maxEncodeWidth,
        'maxEncodeHeight': capabilities.maxEncodeHeight,
        'encoders': <String>[
          for (final VideoEncoderCapability e in capabilities.encoders)
            '${e.name} (${e.codec})',
        ],
      }),
    );
    return '${capabilities.backend}, ${capabilities.encoders.length} encoders, '
        'tone mapping ${capabilities.supportsHdrToSdrToneMapping}';
  });

  await _step('cleanupTemporaryFiles', () async {
    await normalizer.cleanupTemporaryFiles();
    return '';
  });

  await _step('inspect', () async {
    final VideoInfo info = await normalizer.inspect(
      VideoInput.file(await _download('android_hevc_4k60.mp4')),
    );
    _require(info.videoCodec == VideoCodec.hevc, 'codec ${info.videoCodec}');
    _require(info.width == 3840 && info.height == 2160, 'size');
    return '${info.videoCodec?.token} ${info.width}x${info.height} '
        '${info.frameRate} fps, ${info.audioCodec?.token}';
  });

  await _step(
    'transcode h264_1080p30_aac',
    () => _normalize(
      'h264_1080p30_aac.mp4',
      _compatibility('transcoded', width: 1280, height: 720),
    ),
  );

  await _step(
    'transcode android_hevc_4k60',
    () => _normalize(
      'android_hevc_4k60.mp4',
      _compatibility('transcoded', width: 1280, height: 720),
    ),
  );

  await _step(
    'transcode h264_1080p_rotate90',
    () => _normalize(
      'h264_1080p_rotate90.mp4',
      _compatibility('transcoded', width: 720, height: 1280),
    ),
  );

  await _step(
    'remux h264_720p30_aac_gps',
    () => _normalize(
      'h264_720p30_aac_gps.mp4',
      _compatibility('remuxed', width: 1280, height: 720),
    ),
  );

  await _step(
    'skip h264_720p30_aac_compliant',
    () => _normalize('h264_720p30_aac_compliant.mp4', <String, Object?>{
      'action': 'skipped',
    }),
  );

  await _step('error notavideo', () async {
    final Map<String, Object?> entry = <String, Object?>{
      'label': 'notavideo',
      'fixture': 'notavideo.mp4',
      'expect': <String, Object?>{
        'action': 'error',
        'errorCode': 'invalid_input',
      },
    };
    _entries.add(entry);
    try {
      await normalizer.normalize(
        VideoNormalizationRequest(
          input: VideoInput.file(await _download('notavideo.mp4')),
        ),
      );
    } on VideoNormalizationException catch (error) {
      entry['action'] = 'error';
      entry['errorCode'] = error.code;
      _require(error is InvalidInput, 'error type ${error.runtimeType}');
      return '${error.code} (${error.details?['reason']})';
    }
    throw StateError('the request succeeded');
  });

  await _step('cancel mid-transcode', () async {
    final String path = await _download('h264_1080p_2min.mp4');
    final VideoNormalizationRequest request = VideoNormalizationRequest(
      input: VideoInput.file(path),
    );
    final Completer<void> transcoding = Completer<void>();
    VideoProcessingStage? lastStage;
    final StreamSubscription<VideoProcessingProgress> subscription = normalizer
        .progress(request.id)
        .listen((VideoProcessingProgress progress) {
          lastStage = progress.stage;
          if (progress.stage == VideoProcessingStage.transcoding &&
              (progress.fraction ?? 0) > 0.03 &&
              !transcoding.isCompleted) {
            transcoding.complete();
          }
        });
    Object? failure;
    final Future<void> running = normalizer
        .normalize(request)
        .then<void>(
          (VideoNormalizationResult _) {},
          onError: (Object error) {
            failure = error;
          },
        );
    await transcoding.future.timeout(const Duration(minutes: 5));
    final Stopwatch stopwatch = Stopwatch()..start();
    final bool cancelled = await normalizer.cancel(request.id);
    stopwatch.stop();
    await running;
    await subscription.cancel();
    _require(cancelled, 'cancel() returned false');
    _require(
      failure is NormalizationCancelled,
      'normalize() ended with $failure',
    );
    _require(
      lastStage == VideoProcessingStage.cancelled,
      'last stage ${lastStage?.name}',
    );
    _require(
      stopwatch.elapsedMilliseconds < 2000,
      'cancellation took ${stopwatch.elapsedMilliseconds} ms',
    );
    return 'cancelled in ${stopwatch.elapsedMilliseconds} ms';
  });

  await _step('manifest', () async {
    await _putText(
      'manifest.json',
      const JsonEncoder.withIndent('  ').convert(<String, Object?>{
        'platform': _label,
        'preset': 'compatibility',
        'entries': _entries,
      }),
    );
    return '${_entries.length} entries';
  });

  await _log('DONE pass=$_passed fail=$_failed');
}
