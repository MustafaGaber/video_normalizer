// Selects the platform-specific half of the test harness, so that the tests
// themselves import neither dart:io nor package:web.
export 'test_io_mobile.dart' if (dart.library.js_interop) 'test_io_web.dart';
