import 'package:meta/meta.dart';

import 'enums.dart';

/// One encoder a platform offers.
@immutable
class VideoEncoderCapability {
  /// Creates an encoder description.
  const VideoEncoderCapability({
    required this.name,
    required this.codec,
    this.isHardwareAccelerated,
    this.maxWidth,
    this.maxHeight,
    this.maxBitrate,
    this.maxLevelByProfile = const <H264Profile, H264Level>{},
    this.maxInstances,
  });

  /// The platform's name for the encoder, for example `c2.android.avc.encoder`.
  final String name;

  /// `h264` or `aac`.
  final String codec;

  /// Whether the encoder is hardware-accelerated, when the platform says.
  final bool? isHardwareAccelerated;

  /// The widest picture the encoder accepts.
  final int? maxWidth;

  /// The tallest picture the encoder accepts.
  final int? maxHeight;

  /// The highest bitrate the encoder accepts, in bits per second.
  final int? maxBitrate;

  /// The highest H.264 level the encoder supports for each profile it offers.
  final Map<H264Profile, H264Level> maxLevelByProfile;

  /// How many instances of this encoder may exist at once.
  final int? maxInstances;

  @override
  String toString() =>
      'VideoEncoderCapability($name, $codec, '
      'hardware: $isHardwareAccelerated, max ${maxWidth}x$maxHeight)';
}

/// What the current platform can do, independent of any particular input.
///
/// Fields that do not apply to the current platform, or that it cannot
/// report, are null.
@immutable
class VideoCapabilities {
  /// Creates a capability report.
  const VideoCapabilities({
    required this.platform,
    this.osVersion,
    this.backend,
    this.encoders = const <VideoEncoderCapability>[],
    this.canEncodeH264,
    this.canEncodeAac,
    this.maxEncodeWidth,
    this.maxEncodeHeight,
    this.hasHardwareH264Encoder,
    this.supportsHdrToSdrToneMapping,
    this.hdrToneMappingDetail,
    this.isSecureContext,
    this.supportsWorkers,
    this.supportsWebCodecs,
    this.isChromium,
    this.missingCapabilities = const <String>[],
  });

  /// `android`, `ios` or `web`.
  final String platform;

  /// The OS version (API level on Android, `major.minor` on iOS) or the
  /// browser's user-agent brand and version on the web.
  final String? osVersion;

  /// The engine in use, for example `media3-transformer 1.11.1`.
  final String? backend;

  /// The H.264 and AAC encoders found.
  final List<VideoEncoderCapability> encoders;

  /// Whether an H.264 encoder is available.
  final bool? canEncodeH264;

  /// Whether an AAC-LC encoder is available.
  final bool? canEncodeAac;

  /// The widest picture any H.264 encoder accepts.
  final int? maxEncodeWidth;

  /// The tallest picture any H.264 encoder accepts.
  final int? maxEncodeHeight;

  /// Whether a hardware H.264 encoder is available.
  final bool? hasHardwareH264Encoder;

  /// Whether HDR input can be tone-mapped to SDR on this device.
  final bool? supportsHdrToSdrToneMapping;

  /// Why tone mapping is unavailable, when it is.
  final String? hdrToneMappingDetail;

  /// Web: whether the page runs in a secure context.
  final bool? isSecureContext;

  /// Web: whether dedicated workers are available.
  final bool? supportsWorkers;

  /// Web: whether the WebCodecs encoder and decoder classes exist.
  final bool? supportsWebCodecs;

  /// Web: whether the browser is Chromium-based.
  final bool? isChromium;

  /// The names of capabilities that are required but missing. When this is
  /// not empty, `normalize()` fails before any processing starts.
  final List<String> missingCapabilities;

  /// Whether this platform can run `normalize()` at all.
  bool get isSupported =>
      missingCapabilities.isEmpty &&
      canEncodeH264 != false &&
      canEncodeAac != false;

  /// The highest H.264 level any encoder supports for [profile], or null when
  /// no encoder reports that profile.
  H264Level? maxLevelFor(H264Profile profile) {
    H264Level? best;
    for (final VideoEncoderCapability encoder in encoders) {
      final H264Level? level = encoder.maxLevelByProfile[profile];
      if (level != null && (best == null || level.tenths > best.tenths)) {
        best = level;
      }
    }
    return best;
  }

  @override
  String toString() =>
      'VideoCapabilities($platform $osVersion, $backend, '
      'h264: $canEncodeH264, aac: $canEncodeAac, '
      'max ${maxEncodeWidth}x$maxEncodeHeight, '
      'hdrToSdr: $supportsHdrToSdrToneMapping, '
      'missing: $missingCapabilities)';
}
