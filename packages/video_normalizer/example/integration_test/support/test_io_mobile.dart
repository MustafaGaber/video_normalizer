import 'dart:convert';
import 'dart:io';

import 'package:video_normalizer/video_normalizer.dart';
import 'package:video_player/video_player.dart';

/// The fixture server as seen from the device. On the Android emulator
/// 10.0.2.2 is the development machine's loopback interface; an iOS simulator
/// shares the Mac's network, so it is simply localhost.
String get defaultFixtureServer =>
    Platform.isIOS ? 'http://localhost:8765' : 'http://10.0.2.2:8765';

const String _outputLabel = String.fromEnvironment('OUTPUT_LABEL');

/// The directory under test_outputs/ on the host that receives the outputs.
/// Override with `--dart-define=OUTPUT_LABEL=<name>` to keep the results of
/// another device or another consumer project apart.
String get platformLabel => _outputLabel.isNotEmpty
    ? _outputLabel
    : (Platform.isIOS ? 'ios' : 'android');

/// Whether the platform's own reader opens WebM files. AVFoundation does
/// not; such a source must fail with `unsupported_container` there.
bool get readsWebm => !Platform.isIOS;

final HttpClient _client = HttpClient()
  ..connectionTimeout = const Duration(seconds: 10);

Directory _fixtureDirectory() {
  final Directory directory = Directory(
    '${Directory.systemTemp.path}/vn_fixtures',
  );
  if (!directory.existsSync()) {
    directory.createSync(recursive: true);
  }
  return directory;
}

/// Downloads [name] from the fixture server, streaming it to a local file,
/// and returns the absolute path.
Future<String> downloadFixture(
  String server,
  String name, {
  String? intoDirectory,
}) async {
  final Directory directory = intoDirectory == null
      ? _fixtureDirectory()
      : Directory(intoDirectory);
  if (!directory.existsSync()) {
    directory.createSync(recursive: true);
  }
  final File file = File('${directory.path}/$name');
  final HttpClientRequest request = await _client.getUrl(
    Uri.parse('$server/fixtures/$name'),
  );
  final HttpClientResponse response = await request.close();
  if (response.statusCode != HttpStatus.ok) {
    await response.drain<void>();
    throw StateError('Fixture $name: HTTP ${response.statusCode} from $server');
  }
  final IOSink sink = file.openWrite();
  await response.pipe(sink);
  return file.path;
}

/// Loads [name] as the input the platform under test consumes.
Future<VideoInput> loadFixture(String server, String name) async {
  return VideoInput.file(await downloadFixture(server, name));
}

/// The size of the fixture file [input] refers to, or null.
Future<int?> inputSize(VideoInput input) async {
  if (input is FileVideoInput) {
    final File file = File(input.path);
    return file.existsSync() ? file.lengthSync() : null;
  }
  return null;
}

/// Sends [output] to the host as `<platformLabel>/<name>`, streaming it.
Future<void> uploadOutput(
  String server,
  VideoOutput output,
  String name,
) async {
  final File file = File(output.path!);
  final HttpClientRequest request = await _client.putUrl(
    Uri.parse('$server/outputs/$platformLabel/$name'),
  );
  request.contentLength = file.lengthSync();
  await request.addStream(file.openRead());
  final HttpClientResponse response = await request.close();
  await response.drain<void>();
  if (response.statusCode != HttpStatus.created) {
    throw StateError('Upload of $name failed: HTTP ${response.statusCode}');
  }
}

/// Sends a small text file to the host as `<platformLabel>/<name>`.
Future<void> uploadText(String server, String name, String text) async {
  final List<int> bytes = utf8.encode(text);
  final HttpClientRequest request = await _client.putUrl(
    Uri.parse('$server/outputs/$platformLabel/$name'),
  );
  request.contentLength = bytes.length;
  request.add(bytes);
  final HttpClientResponse response = await request.close();
  await response.drain<void>();
  if (response.statusCode != HttpStatus.created) {
    throw StateError('Upload of $name failed: HTTP ${response.statusCode}');
  }
}

/// Appends a line to the device log kept on the host. Never throws.
Future<void> hostLog(String server, String line) async {
  try {
    final List<int> bytes = utf8.encode(line);
    final HttpClientRequest request = await _client.postUrl(
      Uri.parse('$server/log/$platformLabel'),
    );
    request.contentLength = bytes.length;
    request.add(bytes);
    await (await request.close()).drain<void>();
  } on Object {
    // Logging must never fail a test.
  }
}

/// Whether the file behind [output] exists.
bool outputExists(VideoOutput output) {
  final String? path = output.path;
  return path != null && File(path).existsSync();
}

/// Whether a file exists at [path].
bool fileExists(String path) => File(path).existsSync();

/// The size of the file at [path].
int fileSize(String path) => File(path).lengthSync();

/// The names of all files in the directory that contains [path].
List<String> siblingsOf(String path) {
  final Directory directory = File(path).parent;
  if (!directory.existsSync()) {
    return <String>[];
  }
  return directory
      .listSync()
      .whereType<File>()
      .map((File f) => f.uri.pathSegments.last)
      .toList()
    ..sort();
}

/// The directory that contains [path].
String parentOf(String path) => File(path).parent.path;

/// Creates an empty file at [path], creating its directory if needed.
void createFile(String path, {int bytes = 16}) {
  final File file = File(path);
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(List<int>.filled(bytes, 0));
}

/// Deletes the file at [path] if it exists.
void deleteFile(String path) {
  final File file = File(path);
  if (file.existsSync()) {
    file.deleteSync();
  }
}

/// A player for [output], using the platform's own player (ExoPlayer on
/// Android, AVPlayer on iOS).
VideoPlayerController playerFor(VideoOutput output) =>
    VideoPlayerController.file(File(output.path!));

/// Whether this platform can hand the plugin a `content://` URI.
bool get supportsContentUris => Platform.isAndroid;

/// The `content://` URI the example's debug FileProvider serves for a file
/// at [relativePath] inside the app's cache directory.
String contentUriFor(String applicationId, String relativePath) =>
    'content://$applicationId.fixtures/cache/$relativePath';
