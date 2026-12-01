import 'package:video_normalizer_platform_interface/video_normalizer_platform_interface.dart';
import 'package:web/web.dart' as web;

/// A [VideoOutput] backed by a browser `Blob`.
///
/// There is no path on the web, and none is faked.
class WebVideoOutput extends VideoOutput {
  /// Wraps [blob]. [isSourceFile] is true when it is the untouched source.
  WebVideoOutput(web.Blob blob, {required this.isSourceFile})
    : _blob = blob,
      size = blob.size;

  web.Blob? _blob;
  String? _objectUrl;

  @override
  final int size;

  @override
  final bool isSourceFile;

  @override
  String? get path => null;

  @override
  web.Blob? get blob => _blob;

  web.Blob _requireBlob() {
    final web.Blob? blob = _blob;
    if (blob == null) {
      throw StateError('The output was released.');
    }
    return blob;
  }

  @override
  String objectUrl() => _objectUrl ??= web.URL.createObjectURL(_requireBlob());

  @override
  void revokeObjectUrl() {
    final String? url = _objectUrl;
    if (url != null) {
      web.URL.revokeObjectURL(url);
      _objectUrl = null;
    }
  }

  @override
  Future<void> download(String fileName) async {
    // A temporary object URL: revoking the one handed out by objectUrl()
    // would break a player that still uses it.
    final String url = web.URL.createObjectURL(_requireBlob());
    final web.HTMLAnchorElement anchor = web.HTMLAnchorElement()
      ..href = url
      ..download = fileName
      ..style.display = 'none';
    web.document.body?.append(anchor);
    anchor.click();
    anchor.remove();
    // The browser has taken the URL by the time click() returns; give its
    // download machinery a moment before the URL is revoked.
    await Future<void>.delayed(const Duration(seconds: 1));
    web.URL.revokeObjectURL(url);
  }

  @override
  Future<void> release() async {
    revokeObjectUrl();
    if (!isSourceFile) {
      // Dropping the last reference lets the browser free the blob's
      // storage. The caller's own source blob is never touched.
      _blob = null;
    }
  }

  @override
  String toString() =>
      'WebVideoOutput($size bytes${isSourceFile ? ', source' : ''}'
      '${_blob == null ? ', released' : ''})';
}
