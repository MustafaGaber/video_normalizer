import 'package:video_normalizer_platform_interface/video_normalizer_platform_interface.dart';

/// A synthetic [VideoInfo] that meets the Compatibility preset in every
/// respect, with [overrides] applied on top. Overrides may be null, which is
/// how tests model "the platform could not determine this".
VideoInfo makeInfo([
  Map<String, Object?> overrides = const <String, Object?>{},
]) {
  final Map<String, Object?> m = <String, Object?>{
    'container': VideoContainer.mp4,
    'majorBrand': 'isom',
    'isFastStart': true,
    'duration': const Duration(seconds: 10),
    'fileSize': 3000000,
    'videoTrackCount': 1,
    'audioTrackCount': 1,
    'otherTrackCount': 0,
    'videoCodec': VideoCodec.h264,
    'videoCodecRaw': 'video/avc',
    'videoProfile': 'main',
    'videoLevel': 31,
    'width': 1280,
    'height': 720,
    'rotationDegrees': 0,
    'frameRate': 30.0,
    'averageFrameRate': 30.0,
    'videoBitrate': 2000000,
    'bitDepth': 8,
    'colorPrimaries': 'bt709',
    'colorTransfer': 'bt709',
    'colorRange': 'limited',
    'hdrFormat': HdrFormat.sdr,
    'hasAudio': true,
    'audioCodec': AudioCodec.aac,
    'audioCodecRaw': 'audio/mp4a-latm',
    'audioProfile': 'lc',
    'audioSampleRate': 48000,
    'audioChannels': 2,
    'audioBitrate': 128000,
    'hasLocationMetadata': false,
    'hasDeviceMetadata': false,
    ...overrides,
  };
  final Set<String> unknown = overrides.keys.toSet().difference(m.keys.toSet());
  // Guard against typos in tests: an override must name a real field.
  assert(unknown.isEmpty, 'Unknown VideoInfo fields: $unknown');
  return VideoInfo(
    container: m['container'] as VideoContainer?,
    majorBrand: m['majorBrand'] as String?,
    isFastStart: m['isFastStart'] as bool?,
    duration: m['duration'] as Duration?,
    fileSize: m['fileSize'] as int?,
    videoTrackCount: m['videoTrackCount'] as int?,
    audioTrackCount: m['audioTrackCount'] as int?,
    otherTrackCount: m['otherTrackCount'] as int?,
    videoCodec: m['videoCodec'] as VideoCodec?,
    videoCodecRaw: m['videoCodecRaw'] as String?,
    videoProfile: m['videoProfile'] as String?,
    videoLevel: m['videoLevel'] as int?,
    width: m['width'] as int?,
    height: m['height'] as int?,
    rotationDegrees: m['rotationDegrees'] as int?,
    frameRate: m['frameRate'] as double?,
    averageFrameRate: m['averageFrameRate'] as double?,
    videoBitrate: m['videoBitrate'] as int?,
    bitDepth: m['bitDepth'] as int?,
    colorPrimaries: m['colorPrimaries'] as String?,
    colorTransfer: m['colorTransfer'] as String?,
    colorRange: m['colorRange'] as String?,
    hdrFormat: m['hdrFormat'] as HdrFormat?,
    hasAudio: m['hasAudio'] as bool?,
    audioCodec: m['audioCodec'] as AudioCodec?,
    audioCodecRaw: m['audioCodecRaw'] as String?,
    audioProfile: m['audioProfile'] as String?,
    audioSampleRate: m['audioSampleRate'] as int?,
    audioChannels: m['audioChannels'] as int?,
    audioBitrate: m['audioBitrate'] as int?,
    hasLocationMetadata: m['hasLocationMetadata'] as bool?,
    hasDeviceMetadata: m['hasDeviceMetadata'] as bool?,
  );
}

/// A 4K 60 fps HEVC phone recording: the typical input that needs
/// transcoding.
VideoInfo phoneRecording([
  Map<String, Object?> overrides = const <String, Object?>{},
]) => makeInfo(<String, Object?>{
  'container': VideoContainer.mov,
  'majorBrand': 'qt  ',
  'isFastStart': false,
  'fileSize': 60000000,
  'videoCodec': VideoCodec.hevc,
  'videoCodecRaw': 'video/hevc',
  'videoProfile': 'main10',
  'videoLevel': 51,
  'width': 3840,
  'height': 2160,
  'frameRate': 60.0,
  'averageFrameRate': 60.0,
  'videoBitrate': 45000000,
  'bitDepth': 10,
  'colorPrimaries': 'bt2020',
  'colorTransfer': 'hlg',
  'hdrFormat': HdrFormat.hlg,
  'hasLocationMetadata': true,
  'hasDeviceMetadata': true,
  ...overrides,
});
