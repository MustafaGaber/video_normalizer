/// The iOS implementation of the `video_normalizer` plugin.
///
/// Apps do not import this library; depending on `video_normalizer` is
/// enough. It only registers the implementation.
library;

import 'package:video_normalizer_platform_interface/video_normalizer_platform_interface.dart';

/// Registers the iOS implementation of `video_normalizer`.
///
/// The Dart side is the Pigeon-based implementation shared with Android; the
/// native side is `VideoNormalizerPlugin.swift`, built on AVFoundation.
class VideoNormalizerIOS {
  VideoNormalizerIOS._();

  /// Called by Flutter's generated Dart plugin registrant.
  static void registerWith() {
    VideoNormalizerPlatform.instance = PigeonVideoNormalizer(
      platformName: 'ios',
    );
  }
}
