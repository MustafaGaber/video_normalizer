import '../platform/web_types_stub.dart'
    if (dart.library.js_interop) '../platform/web_types_web.dart';

/// The MIME type of every output this package produces.
const String videoOutputMimeType = 'video/mp4';

/// The normalized video.
///
/// On Android and iOS the output is a file ([path]). On the web it is a
/// [blob]; there is no path, and none is faked.
///
/// When the source already met the specification (`action == skipped`), the
/// output *is* the source ([isSourceFile] is true) and nothing was copied.
///
/// Call [release] when the output is no longer needed, typically after the
/// upload finished.
abstract class VideoOutput {
  /// Creates an output description. Platform implementations subclass this.
  const VideoOutput();

  /// The absolute path of the output file, or null on the web.
  String? get path;

  /// The output as a browser `Blob`, or null on Android and iOS.
  WebBlob? get blob;

  /// The size of the output in bytes.
  int get size;

  /// Always `video/mp4` for produced outputs. For a skipped source it is the
  /// MIME type of the MP4 source, which is the same.
  String get mimeType => videoOutputMimeType;

  /// Whether this output is the untouched source rather than a new file.
  ///
  /// [release] never deletes a source.
  bool get isSourceFile;

  /// Returns an object URL for [blob], creating it on first use.
  ///
  /// Web only. Throws [UnsupportedError] elsewhere.
  String objectUrl() =>
      throw UnsupportedError('objectUrl() is only available on the web.');

  /// Revokes the URL returned by [objectUrl], if one was created.
  ///
  /// Web only. A no-op elsewhere.
  void revokeObjectUrl() {}

  /// Saves the output through the browser's download mechanism.
  ///
  /// Web only. Throws [UnsupportedError] elsewhere.
  Future<void> download(String fileName) =>
      throw UnsupportedError('download() is only available on the web.');

  /// Frees what the output holds: deletes the temporary file on Android and
  /// iOS, revokes the object URL and drops the blob reference on the web.
  ///
  /// Safe to call more than once. Never deletes the source, and never deletes
  /// a file written to a caller-supplied destination.
  Future<void> release();
}
