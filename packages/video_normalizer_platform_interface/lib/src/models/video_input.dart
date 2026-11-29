import 'package:meta/meta.dart';

import '../platform/web_types_stub.dart'
    if (dart.library.js_interop) '../platform/web_types_web.dart';

/// Where a video comes from.
///
/// | Constructor | Platform |
/// |---|---|
/// | [VideoInput.file] | Android, iOS |
/// | [VideoInput.contentUri] | Android |
/// | [VideoInput.fileUrl] | iOS |
/// | [VideoInput.blob], [VideoInput.webFile] | Web |
///
/// The source is only ever read. It is never modified, moved or deleted.
@immutable
sealed class VideoInput {
  const VideoInput();

  /// An absolute file system path.
  const factory VideoInput.file(String path) = FileVideoInput;

  /// An Android `content://` URI, for example from the system photo picker.
  ///
  /// The URI is opened through `ContentResolver`; it is never copied to a
  /// temporary file first.
  const factory VideoInput.contentUri(String uri) = ContentUriVideoInput;

  /// A `file://` URL on iOS, including temporary copies made by `PHPicker`
  /// or `UIDocumentPicker` and security-scoped URLs.
  const factory VideoInput.fileUrl(String url) = FileUrlVideoInput;

  /// A browser `Blob`. The optional [name] is only used in messages.
  const factory VideoInput.blob(WebBlob blob, {String? name}) = BlobVideoInput;

  /// A browser `File`, as delivered by `<input type="file">` or drag and drop.
  factory VideoInput.webFile(WebFile file) =>
      BlobVideoInput(file, name: webFileName(file));

  /// A short description for logs and error messages.
  String get description;
}

/// A [VideoInput] identified by an absolute file system path.
final class FileVideoInput extends VideoInput {
  /// Creates an input for the file at [path].
  const FileVideoInput(this.path);

  /// The absolute path of the source file.
  final String path;

  @override
  String get description => path;

  @override
  bool operator ==(Object other) =>
      other is FileVideoInput && other.path == path;

  @override
  int get hashCode => Object.hash(FileVideoInput, path);

  @override
  String toString() => 'VideoInput.file($path)';
}

/// A [VideoInput] identified by an Android `content://` URI.
final class ContentUriVideoInput extends VideoInput {
  /// Creates an input for the content at [uri].
  const ContentUriVideoInput(this.uri);

  /// The `content://` URI of the source.
  final String uri;

  @override
  String get description => uri;

  @override
  bool operator ==(Object other) =>
      other is ContentUriVideoInput && other.uri == uri;

  @override
  int get hashCode => Object.hash(ContentUriVideoInput, uri);

  @override
  String toString() => 'VideoInput.contentUri($uri)';
}

/// A [VideoInput] identified by an iOS `file://` URL.
final class FileUrlVideoInput extends VideoInput {
  /// Creates an input for the file at [url].
  const FileUrlVideoInput(this.url);

  /// The `file://` URL of the source.
  final String url;

  @override
  String get description => url;

  @override
  bool operator ==(Object other) =>
      other is FileUrlVideoInput && other.url == url;

  @override
  int get hashCode => Object.hash(FileUrlVideoInput, url);

  @override
  String toString() => 'VideoInput.fileUrl($url)';
}

/// A [VideoInput] backed by a browser `Blob` or `File`.
final class BlobVideoInput extends VideoInput {
  /// Creates an input that reads from [blob].
  const BlobVideoInput(this.blob, {this.name});

  /// The browser object the video is read from, in slices.
  final WebBlob blob;

  /// The file name, when known.
  final String? name;

  @override
  String get description => name ?? 'Blob';

  @override
  String toString() => 'VideoInput.blob(${name ?? 'unnamed'})';
}
