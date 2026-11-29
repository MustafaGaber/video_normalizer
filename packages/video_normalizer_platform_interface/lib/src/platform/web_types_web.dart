import 'package:web/web.dart' as web;

/// A browser `Blob`.
typedef WebBlob = web.Blob;

/// A browser `File`.
typedef WebFile = web.File;

/// The size of [blob] in bytes.
int webBlobSize(WebBlob blob) => blob.size;

/// The name of [file].
String webFileName(WebFile file) => file.name;

/// The MIME type of [blob], or an empty string when the browser has none.
String webBlobType(WebBlob blob) => blob.type;
