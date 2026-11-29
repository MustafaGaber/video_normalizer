import 'package:integration_test/integration_test_driver.dart';

/// Host-side entry point for `flutter drive`.
///
/// The tests themselves run on the device or in the browser. They exchange
/// fixtures and outputs with tool/fixture_server.py, and the outputs are
/// checked afterwards on the host with tool/validate_output.py (ffprobe).
Future<void> main() => integrationDriver();
