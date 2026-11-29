
import 'clipshrink_platform_interface.dart';

class Clipshrink {
  Future<String?> getPlatformVersion() {
    return ClipshrinkPlatform.instance.getPlatformVersion();
  }
}
