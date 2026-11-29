import 'dart:js_interop';

import 'package:video_normalizer/video_normalizer.dart';
import 'package:video_player/video_player.dart';
import 'package:web/web.dart' as web;

/// The fixture server as seen from a browser on the development machine.
const String defaultFixtureServer = 'http://localhost:8765';

/// The label under which outputs are stored on the host.
const String platformLabel = String.fromEnvironment(
  'OUTPUT_LABEL',
  defaultValue: 'web',
);

/// Whether the platform's own reader opens WebM files.
bool get readsWebm => true;

Never _unsupported(String what) =>
    throw UnsupportedError('$what is not available on the web.');

/// Not available on the web: there is no file system to download to.
Future<String> downloadFixture(
  String server,
  String name, {
  String? intoDirectory,
}) async => _unsupported('downloadFixture');

/// Fetches [name] from the fixture server as a `Blob`.
///
/// The browser keeps the response in its blob storage; the bytes are not
/// copied into the Dart heap.
Future<VideoInput> loadFixture(String server, String name) async {
  final web.Response response = await web.window
      .fetch('$server/fixtures/$name'.toJS)
      .toDart;
  if (!response.ok) {
    throw StateError('Fixture $name: HTTP ${response.status} from $server');
  }
  final web.Blob blob = await response.blob().toDart;
  return VideoInput.blob(blob, name: name);
}

/// The size of the blob [input] refers to, or null.
Future<int?> inputSize(VideoInput input) async =>
    input is BlobVideoInput ? input.blob.size : null;

Future<void> _put(String url, JSAny body) async {
  final web.Response response = await web.window
      .fetch(url.toJS, web.RequestInit(method: 'PUT', body: body))
      .toDart;
  if (response.status != 201) {
    throw StateError('Upload to $url failed: HTTP ${response.status}');
  }
}

/// Sends [output] to the host as `<platformLabel>/<name>`.
Future<void> uploadOutput(String server, VideoOutput output, String name) =>
    _put('$server/outputs/$platformLabel/$name', output.blob!);

/// Sends a small text file to the host as `<platformLabel>/<name>`.
Future<void> uploadText(String server, String name, String text) =>
    _put('$server/outputs/$platformLabel/$name', text.toJS);

/// Appends a line to the device log kept on the host. Never throws.
Future<void> hostLog(String server, String line) async {
  try {
    await web.window
        .fetch(
          '$server/log/$platformLabel'.toJS,
          web.RequestInit(method: 'POST', body: line.toJS),
        )
        .toDart;
  } on Object {
    // Logging must never fail a test.
  }
}

/// Whether [output] still holds its blob.
bool outputExists(VideoOutput output) => output.blob != null;

/// Not available on the web.
bool fileExists(String path) => _unsupported('fileExists');

/// Not available on the web.
int fileSize(String path) => _unsupported('fileSize');

/// Not available on the web.
List<String> siblingsOf(String path) => _unsupported('siblingsOf');

/// Not available on the web.
String parentOf(String path) => _unsupported('parentOf');

/// Not available on the web.
void createFile(String path, {int bytes = 16}) => _unsupported('createFile');

/// Not available on the web.
void deleteFile(String path) => _unsupported('deleteFile');

/// A player for [output]: the browser's own `<video>` element.
VideoPlayerController playerFor(VideoOutput output) =>
    VideoPlayerController.networkUrl(Uri.parse(output.objectUrl()));

/// Content URIs are an Android concept.
bool get supportsContentUris => false;

/// Not available on the web.
String contentUriFor(String applicationId, String relativePath) =>
    _unsupported('contentUriFor');
