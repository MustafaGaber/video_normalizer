import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'clipshrink_pigeon.dart';

abstract class ClipshrinkPlatform extends PlatformInterface {
  /// Constructs a ClipshrinkPlatform.
  ClipshrinkPlatform() : super(token: _token);

  static final Object _token = Object();

  static ClipshrinkPlatform _instance = PigeonClipshrink();

  /// The instance of [ClipshrinkPlatform] to use.
  ///
  /// Defaults to [PigeonClipshrink].
  static ClipshrinkPlatform get instance => _instance;

  /// Platform-specific implementations should set this with their own
  /// platform-specific class that extends [ClipshrinkPlatform] when
  /// they register themselves.
  static set instance(ClipshrinkPlatform instance) {
    PlatformInterface.verifyToken(instance, _token);
    _instance = instance;
  }

  Future<String?> getPlatformVersion() {
    throw UnimplementedError('platformVersion() has not been implemented.');
  }
}
