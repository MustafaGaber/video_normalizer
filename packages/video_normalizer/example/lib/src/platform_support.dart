// Picks the implementation for the current platform, so that main.dart
// imports neither dart:io nor package:web.
export 'platform_support_io.dart'
    if (dart.library.js_interop) 'platform_support_web.dart';
