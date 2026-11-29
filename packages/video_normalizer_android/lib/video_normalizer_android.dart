/// The Android implementation of the `video_normalizer` plugin.
///
/// Apps do not import this library; depending on `video_normalizer` is
/// enough. It only registers the implementation.
library;

import 'package:video_normalizer_platform_interface/video_normalizer_platform_interface.dart';

/// Registers the Android implementation of `video_normalizer`.
///
/// The Dart side is the Pigeon-based implementation shared with iOS; the
/// native side is `VideoNormalizerPlugin.kt`, built on Media3 Transformer.
class VideoNormalizerAndroid {
  VideoNormalizerAndroid._();

  /// Called by Flutter's generated Dart plugin registrant.
  static void registerWith() {
    VideoNormalizerPlatform.instance = PigeonVideoNormalizer(
      platformName: 'android',
    );
  }
}
