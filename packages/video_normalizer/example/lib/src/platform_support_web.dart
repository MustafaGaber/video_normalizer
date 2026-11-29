import 'dart:js_interop';

import 'package:file_picker/file_picker.dart';
import 'package:video_normalizer/video_normalizer.dart';
import 'package:video_player/video_player.dart';
import 'package:web/web.dart' as web;

/// Turns what the file picker returned into a [VideoInput].
///
/// On the web the picker exposes the chosen file as a `blob:` URL. Fetching
/// that URL yields a `Blob` that refers to the same file on disk; the bytes
/// are not read into memory.
Future<VideoInput> inputFromPickedFile(PlatformFile file) async {
  final web.Response response = await web.window
      .fetch(file.uri.toString().toJS)
      .toDart;
  final web.Blob blob = await response.blob().toDart;
  return VideoInput.blob(blob, name: file.name);
}

/// Creates a player for [output].
VideoPlayerController? createPlayer(VideoOutput output) {
  return VideoPlayerController.networkUrl(Uri.parse(output.objectUrl()));
}
