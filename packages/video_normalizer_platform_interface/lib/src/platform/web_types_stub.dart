// Placeholders for the browser types used in the public API, selected on
// platforms without `dart:js_interop`. They cannot be instantiated, so the
// web-only constructors of `VideoInput` are unreachable there, while shared
// code still compiles for every target.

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
