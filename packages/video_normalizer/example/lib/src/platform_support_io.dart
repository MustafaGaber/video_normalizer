import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:video_normalizer/video_normalizer.dart';
import 'package:video_player/video_player.dart';

/// Turns what the file picker returned into a [VideoInput].
///
/// On Android the picker hands out a `content://` URI. It is passed on as it
/// is: the plugin reads it through `ContentResolver`, so nothing is copied.
Future<VideoInput> inputFromPickedFile(PlatformFile file) async {
  final Uri uri = file.uri;
  if (uri.scheme == 'content') {
    return VideoInput.contentUri(uri.toString());
  }
  final String? path = file.path;
  if (path != null) {
    return VideoInput.file(path);
  }
  return VideoInput.fileUrl(uri.toString());
}

/// Creates a player for [output], or null when it cannot be played here.
VideoPlayerController? createPlayer(VideoOutput output) {
  final String? path = output.path;
  if (path != null) {
    return VideoPlayerController.file(File(path));
  }
  // A skipped source that was picked as a content URI has no path.
  final VideoInput? source = output is FileVideoOutput
      ? output.sourceInput
      : null;
  if (source is ContentUriVideoInput) {
    return VideoPlayerController.contentUri(Uri.parse(source.uri));
  }
  return null;
}
