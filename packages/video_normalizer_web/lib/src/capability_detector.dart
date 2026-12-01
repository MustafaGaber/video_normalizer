import 'package:video_normalizer_platform_interface/video_normalizer_platform_interface.dart';

/// What the capability check needs to know about the browser.
///
/// The real implementation asks the browser; tests substitute one that
/// describes a browser without the required features.
abstract class BrowserEnvironment {
  /// Whether the page runs in a secure context (HTTPS or localhost).
  bool get isSecureContext;

  /// Whether dedicated workers exist.
  bool get hasWorker;

  /// Whether `VideoDecoder` exists.
  bool get hasVideoDecoder;

  /// Whether `VideoEncoder` exists.
  bool get hasVideoEncoder;

  /// Whether `AudioEncoder` exists.
  bool get hasAudioEncoder;

  /// Whether `OffscreenCanvas` exists (scaling, rotation, HDR conversion).
  bool get hasOffscreenCanvas;

  /// Whether the browser reports a `Chromium` brand.
  bool get isChromium;

  /// The browser's brand and major version, for example `Chromium 158`.
  String? get browserDescription;

  /// `VideoEncoder.isConfigSupported` for [config]; false when it throws.
  Future<bool> supportsVideoEncoder(Map<String, Object?> config);

  /// `AudioEncoder.isConfigSupported` for [config]; false when it throws.
  Future<bool> supportsAudioEncoder(Map<String, Object?> config);
}

/// The names used in `VideoCapabilities.missingCapabilities` and in the
/// details of a `BrowserCapabilityError`.
abstract final class WebCapability {
  /// The page is not served over HTTPS or from localhost.
  static const String secureContext = 'secure context (HTTPS or localhost)';

  /// Dedicated workers.
  static const String worker = 'Worker';

  /// The WebCodecs video decoder.
  static const String videoDecoder = 'VideoDecoder';

  /// The WebCodecs video encoder.
  static const String videoEncoder = 'VideoEncoder';

  /// The WebCodecs audio encoder.
  static const String audioEncoder = 'AudioEncoder';

  /// An H.264 Main Level 3.1 encoder.
  static const String h264Encoding =
      'VideoEncoder support for H.264 Main 3.1 ($h264MainLevel31)';

  /// An AAC-LC encoder.
  static const String aacEncoding = 'AudioEncoder support for AAC-LC ($aacLc)';

  /// The codec string of H.264 Main Level 3.1.
  static const String h264MainLevel31 = 'avc1.4D001F';

  /// The codec string of AAC-LC.
  static const String aacLc = 'mp4a.40.2';
}

/// Builds the WebCodecs codec string for an H.264 [profile] and [level].
///
/// Baseline is requested as Constrained Baseline, which is what browser
/// encoders produce.
String avcCodecString(H264Profile profile, H264Level level) {
  final String prefix = switch (profile) {
    H264Profile.baseline => '42E0',
    H264Profile.main => '4D00',
    H264Profile.high => '6400',
  };
  final String levelHex = level.tenths
      .toRadixString(16)
      .toUpperCase()
      .padLeft(2, '0');
  return 'avc1.$prefix$levelHex';
}

/// The encoder configuration the worker uses, for a capability probe.
Map<String, Object?> videoEncoderProbe({
  required String codec,
  required int width,
  required int height,
  int bitrate = 2500000,
  double frameRate = 30,
  String hardwareAcceleration = 'no-preference',
}) => <String, Object?>{
  'codec': codec,
  'width': width,
  'height': height,
  'bitrate': bitrate,
  'bitrateMode': 'variable',
  'framerate': frameRate,
  'latencyMode': 'quality',
  'hardwareAcceleration': hardwareAcceleration,
  'avc': <String, Object?>{'format': 'avc'},
};

/// Decides whether the browser can run the web implementation at all.
///
/// The check is made on features, not on the browser's name: a browser is
/// refused for what it lacks. Only Chromium has been tested.
class CapabilityDetector {
  /// Creates a detector that asks [environment].
  const CapabilityDetector(this.environment, {required this.backend});

  /// The browser.
  final BrowserEnvironment environment;

  /// The value reported as `VideoCapabilities.backend`.
  final String backend;

  /// Level and picture size pairs, largest first; the first one an encoder
  /// accepts is reported as its maximum.
  ///
  /// Nothing above 1920x1080 is probed. No preset goes higher, and asking
  /// Chrome 158 on Windows about a 3840x2160 encoder from inside a Flutter
  /// page froze the page (the same query answers at once on a plain page).
  static const List<_Probe> _probes = <_Probe>[
    _Probe(H264Level.level4, 1920, 1080),
    _Probe(H264Level.level31, 1280, 720),
  ];

  Future<_Probe?> _largestSupported(H264Profile profile) async {
    for (int i = 0; i < _probes.length; i++) {
      final _Probe probe = _probes[i];
      final bool supported = await environment.supportsVideoEncoder(
        videoEncoderProbe(
          codec: avcCodecString(profile, probe.level),
          width: probe.width,
          height: probe.height,
          bitrate: 8000000,
        ),
      );
      if (supported) {
        return probe;
      }
    }
    return null;
  }

  /// Reports what the browser can do. Never throws.
  Future<VideoCapabilities> detect() async {
    final BrowserEnvironment env = environment;
    final List<String> missing = <String>[
      if (!env.isSecureContext) WebCapability.secureContext,
      if (!env.hasWorker) WebCapability.worker,
      if (!env.hasVideoDecoder) WebCapability.videoDecoder,
      if (!env.hasVideoEncoder) WebCapability.videoEncoder,
      if (!env.hasAudioEncoder) WebCapability.audioEncoder,
    ];

    bool canEncodeH264 = false;
    bool canEncodeAac = false;
    bool hardware = false;
    int? maxWidth;
    int? maxHeight;
    final Map<H264Profile, H264Level> levels = <H264Profile, H264Level>{};
    if (env.hasVideoEncoder) {
      canEncodeH264 = await env.supportsVideoEncoder(
        videoEncoderProbe(
          codec: WebCapability.h264MainLevel31,
          width: 1280,
          height: 720,
        ),
      );
      if (!canEncodeH264) {
        missing.add(WebCapability.h264Encoding);
      } else {
        for (final H264Profile profile in H264Profile.values) {
          final _Probe? best = await _largestSupported(profile);
          if (best != null) {
            levels[profile] = best.level;
            if (maxWidth == null || best.width > maxWidth) {
              maxWidth = best.width;
              maxHeight = best.height;
            }
          }
        }
        hardware = await env.supportsVideoEncoder(
          videoEncoderProbe(
            codec: WebCapability.h264MainLevel31,
            width: 1280,
            height: 720,
            hardwareAcceleration: 'prefer-hardware',
          ),
        );
      }
    }
    if (env.hasAudioEncoder) {
      canEncodeAac = await env.supportsAudioEncoder(<String, Object?>{
        'codec': WebCapability.aacLc,
        'sampleRate': 48000,
        'numberOfChannels': 2,
        'bitrate': 128000,
      });
      if (!canEncodeAac) {
        missing.add(WebCapability.aacEncoding);
      }
    }

    return VideoCapabilities(
      platform: 'web',
      osVersion: env.browserDescription,
      backend: backend,
      encoders: <VideoEncoderCapability>[
        if (canEncodeH264)
          VideoEncoderCapability(
            name: 'WebCodecs VideoEncoder',
            codec: 'h264',
            isHardwareAccelerated: hardware,
            maxWidth: maxWidth,
            maxHeight: maxHeight,
            maxLevelByProfile: levels,
          ),
        if (canEncodeAac)
          const VideoEncoderCapability(
            name: 'WebCodecs AudioEncoder',
            codec: 'aac',
          ),
      ],
      canEncodeH264: canEncodeH264,
      canEncodeAac: canEncodeAac,
      maxEncodeWidth: maxWidth,
      maxEncodeHeight: maxHeight,
      hasHardwareH264Encoder: canEncodeH264 ? hardware : null,
      supportsHdrToSdrToneMapping: env.hasOffscreenCanvas,
      hdrToneMappingDetail: env.hasOffscreenCanvas
          ? 'HDR frames are drawn to an sRGB canvas; the browser converts '
                'them. The conversion is not tunable.'
          : 'OffscreenCanvas is not available.',
      isSecureContext: env.isSecureContext,
      supportsWorkers: env.hasWorker,
      supportsWebCodecs:
          env.hasVideoDecoder && env.hasVideoEncoder && env.hasAudioEncoder,
      isChromium: env.isChromium,
      missingCapabilities: List<String>.unmodifiable(missing),
    );
  }
}

class _Probe {
  const _Probe(this.level, this.width, this.height);

  final H264Level level;
  final int width;
  final int height;
}
