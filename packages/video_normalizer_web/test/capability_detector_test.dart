import 'package:flutter_test/flutter_test.dart';
import 'package:video_normalizer_platform_interface/video_normalizer_platform_interface.dart';
import 'package:video_normalizer_web/src/capability_detector.dart';

/// A browser described by what it has and which encoder configurations it
/// accepts.
class FakeBrowser implements BrowserEnvironment {
  FakeBrowser({
    this.isSecureContext = true,
    this.hasWorker = true,
    this.hasVideoDecoder = true,
    this.hasVideoEncoder = true,
    this.hasAudioEncoder = true,
    this.hasOffscreenCanvas = true,
    this.isChromium = true,
    this.browserDescription = 'Chromium 158',
    bool Function(Map<String, Object?> config)? video,
    bool Function(Map<String, Object?> config)? audio,
  }) : _video = video ?? ((_) => true),
       _audio = audio ?? ((_) => true);

  /// Firefox-like: no WebCodecs encoders for what the package needs.
  factory FakeBrowser.withoutWebCodecs() => FakeBrowser(
    hasVideoDecoder: false,
    hasVideoEncoder: false,
    hasAudioEncoder: false,
    isChromium: false,
    browserDescription:
        'Mozilla/5.0 (X11; Linux x86_64; rv:109.0) Firefox/115.0',
  );

  @override
  final bool isSecureContext;
  @override
  final bool hasWorker;
  @override
  final bool hasVideoDecoder;
  @override
  final bool hasVideoEncoder;
  @override
  final bool hasAudioEncoder;
  @override
  final bool hasOffscreenCanvas;
  @override
  final bool isChromium;
  @override
  final String? browserDescription;

  final bool Function(Map<String, Object?> config) _video;
  final bool Function(Map<String, Object?> config) _audio;
  final List<Map<String, Object?>> videoQueries = <Map<String, Object?>>[];
  final List<Map<String, Object?>> audioQueries = <Map<String, Object?>>[];

  @override
  Future<bool> supportsVideoEncoder(Map<String, Object?> config) async {
    videoQueries.add(config);
    return _video(config);
  }

  @override
  Future<bool> supportsAudioEncoder(Map<String, Object?> config) async {
    audioQueries.add(config);
    return _audio(config);
  }
}

Future<VideoCapabilities> detect(BrowserEnvironment browser) =>
    CapabilityDetector(browser, backend: 'test').detect();

void main() {
  test('a complete Chromium has nothing missing', () async {
    final FakeBrowser browser = FakeBrowser();
    final VideoCapabilities capabilities = await detect(browser);

    expect(capabilities.platform, 'web');
    expect(capabilities.osVersion, 'Chromium 158');
    expect(capabilities.backend, 'test');
    expect(capabilities.missingCapabilities, isEmpty);
    expect(capabilities.isSupported, isTrue);
    expect(capabilities.canEncodeH264, isTrue);
    expect(capabilities.canEncodeAac, isTrue);
    expect(capabilities.isSecureContext, isTrue);
    expect(capabilities.supportsWorkers, isTrue);
    expect(capabilities.supportsWebCodecs, isTrue);
    expect(capabilities.isChromium, isTrue);
    expect(capabilities.supportsHdrToSdrToneMapping, isTrue);
    expect(capabilities.maxEncodeWidth, 1920);
    expect(capabilities.maxEncodeHeight, 1080);
    expect(capabilities.maxLevelFor(H264Profile.main), H264Level.level4);
    expect(capabilities.maxLevelFor(H264Profile.high), H264Level.level4);
  });

  test(
    'the first query is exactly the configuration the brief names',
    () async {
      final FakeBrowser browser = FakeBrowser();
      await detect(browser);

      expect(browser.videoQueries.first, <String, Object?>{
        'codec': 'avc1.4D001F',
        'width': 1280,
        'height': 720,
        'bitrate': 2500000,
        'bitrateMode': 'variable',
        'framerate': 30.0,
        'latencyMode': 'quality',
        'hardwareAcceleration': 'no-preference',
        'avc': <String, Object?>{'format': 'avc'},
      });
      expect(browser.audioQueries.single['codec'], 'mp4a.40.2');
      // Nothing above 1920x1080 is ever asked.
      expect(
        browser.videoQueries.every(
          (Map<String, Object?> q) => (q['width']! as int) <= 1920,
        ),
        isTrue,
      );
    },
  );

  test('a browser without WebCodecs names every missing class', () async {
    final FakeBrowser browser = FakeBrowser.withoutWebCodecs();
    final VideoCapabilities capabilities = await detect(browser);

    expect(capabilities.missingCapabilities, <String>[
      WebCapability.videoDecoder,
      WebCapability.videoEncoder,
      WebCapability.audioEncoder,
    ]);
    expect(capabilities.isSupported, isFalse);
    expect(capabilities.supportsWebCodecs, isFalse);
    expect(capabilities.isChromium, isFalse);
    expect(capabilities.canEncodeH264, isFalse);
    expect(capabilities.encoders, isEmpty);
    // A class that does not exist is never called.
    expect(browser.videoQueries, isEmpty);
    expect(browser.audioQueries, isEmpty);
  });

  test('an insecure page and a missing Worker are named', () async {
    final VideoCapabilities capabilities = await detect(
      FakeBrowser(isSecureContext: false, hasWorker: false),
    );
    expect(
      capabilities.missingCapabilities,
      containsAll(<String>[WebCapability.secureContext, WebCapability.worker]),
    );
    expect(capabilities.isSecureContext, isFalse);
    expect(capabilities.supportsWorkers, isFalse);
  });

  test('an encoder class that refuses H.264 Main 3.1 is named', () async {
    final VideoCapabilities capabilities = await detect(
      FakeBrowser(video: (_) => false),
    );
    expect(capabilities.missingCapabilities, <String>[
      WebCapability.h264Encoding,
    ]);
    expect(capabilities.canEncodeH264, isFalse);
    expect(capabilities.hasHardwareH264Encoder, isNull);
  });

  test('a browser without an AAC encoder is named (Chrome on Linux)', () async {
    final VideoCapabilities capabilities = await detect(
      FakeBrowser(audio: (_) => false),
    );
    expect(capabilities.missingCapabilities, <String>[
      WebCapability.aacEncoding,
    ]);
    expect(capabilities.canEncodeAac, isFalse);
    expect(capabilities.canEncodeH264, isTrue);
  });

  test('profiles and sizes follow what the encoder accepts', () async {
    final VideoCapabilities capabilities = await detect(
      FakeBrowser(
        video: (Map<String, Object?> config) {
          final String codec = config['codec']! as String;
          final bool high = codec.startsWith('avc1.64');
          final bool fullHd = config['width'] == 1920;
          final bool hardware =
              config['hardwareAcceleration'] == 'prefer-hardware';
          return !high && !fullHd && !hardware;
        },
      ),
    );
    expect(capabilities.maxLevelFor(H264Profile.baseline), H264Level.level31);
    expect(capabilities.maxLevelFor(H264Profile.main), H264Level.level31);
    expect(capabilities.maxLevelFor(H264Profile.high), isNull);
    expect(capabilities.maxEncodeWidth, 1280);
    expect(capabilities.maxEncodeHeight, 720);
    expect(capabilities.hasHardwareH264Encoder, isFalse);
  });

  test('codec strings', () {
    expect(avcCodecString(H264Profile.main, H264Level.level31), 'avc1.4D001F');
    expect(avcCodecString(H264Profile.high, H264Level.level4), 'avc1.640028');
    expect(
      avcCodecString(H264Profile.baseline, H264Level.level3),
      'avc1.42E01E',
    );
    expect(avcCodecString(H264Profile.main, H264Level.level1), 'avc1.4D000A');
  });
}
