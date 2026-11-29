// Placeholders for the browser types used in the public API, selected on
// platforms that have `dart:io` (Android, iOS, desktop, the Dart VM). They
// cannot be instantiated, so the web-only constructors of `VideoInput` are
// unreachable there, while shared code still compiles for every target.
//
// Shared code imports the pair like this:
//
//   import 'web_types_web.dart' if (dart.library.io) 'web_types_stub.dart';
//
// The web file is the default on purpose: the analyzer and dartdoc always
// follow the default branch, so the public API is analyzed and documented
// with the real `Blob` and `File` types.

/// A browser `Blob`. Only available on the web.
abstract final class WebBlob {
  WebBlob._();
}

/// A browser `File`. Only available on the web.
abstract final class WebFile implements WebBlob {
  WebFile._();
}

/// The size of [blob] in bytes.
int webBlobSize(WebBlob blob) =>
    throw UnsupportedError('Blobs are only available on the web.');

/// The name of [file].
String webFileName(WebFile file) =>
    throw UnsupportedError('Files are only available on the web.');

/// The MIME type of [blob], or an empty string when the browser has none.
String webBlobType(WebBlob blob) =>
    throw UnsupportedError('Blobs are only available on the web.');
