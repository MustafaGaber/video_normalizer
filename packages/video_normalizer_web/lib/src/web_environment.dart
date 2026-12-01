import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'capability_detector.dart';

@JS('VideoEncoder')
external JSFunction? get _videoEncoderClass;

@JS('VideoDecoder')
external JSFunction? get _videoDecoderClass;

@JS('AudioEncoder')
external JSFunction? get _audioEncoderClass;

@JS('Worker')
external JSFunction? get _workerClass;

@JS('OffscreenCanvas')
external JSFunction? get _offscreenCanvasClass;

@JS('VideoEncoder.isConfigSupported')
external JSPromise<_Support> _videoEncoderSupports(JSAny? config);

@JS('AudioEncoder.isConfigSupported')
external JSPromise<_Support> _audioEncoderSupports(JSAny? config);

extension type _Support._(JSObject _) implements JSObject {
  external bool? get supported;
}

extension type _Navigator._(JSObject _) implements JSObject {
  external _UserAgentData? get userAgentData;
}

extension type _UserAgentData._(JSObject _) implements JSObject {
  external JSArray<_Brand>? get brands;
}

extension type _Brand._(JSObject _) implements JSObject {
  external String? get brand;
  external String? get version;
}

/// The browser the page runs in.
class WebBrowserEnvironment implements BrowserEnvironment {
  /// Creates the environment of the current page.
  const WebBrowserEnvironment();

  @override
  bool get isSecureContext => web.window.isSecureContext;

  @override
  bool get hasWorker => _workerClass != null;

  @override
  bool get hasVideoDecoder => _videoDecoderClass != null;

  @override
  bool get hasVideoEncoder => _videoEncoderClass != null;

  @override
  bool get hasAudioEncoder => _audioEncoderClass != null;

  @override
  bool get hasOffscreenCanvas => _offscreenCanvasClass != null;

  List<_Brand> get _brands {
    final _Navigator navigator = _Navigator._(web.window.navigator);
    final _UserAgentData? data = navigator.userAgentData;
    return data?.brands?.toDart ?? const <_Brand>[];
  }

  @override
  bool get isChromium =>
      _brands.any((_Brand brand) => brand.brand == 'Chromium');

  @override
  String? get browserDescription {
    for (final _Brand brand in _brands) {
      if (brand.brand == 'Chromium') {
        return 'Chromium ${brand.version}';
      }
    }
    // Browsers without User-Agent Client Hints only have the classic string.
    final String userAgent = web.window.navigator.userAgent;
    return userAgent.isEmpty ? null : userAgent;
  }

  @override
  Future<bool> supportsVideoEncoder(Map<String, Object?> config) async {
    if (!hasVideoEncoder) {
      return false;
    }
    try {
      final _Support support = await _videoEncoderSupports(config.jsify())
          .toDart;
      return support.supported ?? false;
    } on Object {
      return false;
    }
  }

  @override
  Future<bool> supportsAudioEncoder(Map<String, Object?> config) async {
    if (!hasAudioEncoder) {
      return false;
    }
    try {
      final _Support support = await _audioEncoderSupports(config.jsify())
          .toDart;
      return support.supported ?? false;
    } on Object {
      return false;
    }
  }
}
