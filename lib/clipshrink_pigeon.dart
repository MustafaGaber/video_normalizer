import 'package:flutter/foundation.dart';

import 'clipshrink_platform_interface.dart';
import 'src/messages.g.dart';

/// An implementation of [ClipshrinkPlatform] that uses Pigeon, for
/// non-web platforms.
class PigeonClipshrink extends ClipshrinkPlatform {
  /// Creates a new plugin implementation instance.
  PigeonClipshrink({@visibleForTesting ClipshrinkPluginApi? api})
    : _hostApi = api ?? ClipshrinkPluginApi();

  final ClipshrinkPluginApi _hostApi;

  @override
  Future<String?> getPlatformVersion() async {
    return _hostApi.getPlatformVersion();
  }
}
