import 'package:meta/meta.dart';

import 'enums.dart';

/// What analysis found in a video.
///
/// Every field is read from the actual streams, never inferred from the file
/// extension. A field is null when the platform could not determine it; it is
/// never guessed or defaulted. Code that needs a value must handle null.
@immutable
class VideoInfo {
  /// Creates a description of a video. All fields are optional.
  const VideoInfo({
    this.container,
    this.majorBrand,
    this.isFastStart,
    this.duration,
    this.fileSize,
    this.videoTrackCount,
    this.audioTrackCount,
    this.otherTrackCount,
    this.videoCodec,
    this.videoCodecRaw,
    this.videoProfile,
    this.videoLevel,
    this.width,
    this.height,
    this.rotationDegrees,
    this.frameRate,
    this.averageFrameRate,
    this.videoBitrate,
    this.bitDepth,
    this.colorPrimaries,
    this.colorTransfer,
    this.colorRange,
    this.hdrFormat,
    this.hasAudio,
    this.audioCodec,
    this.audioCodecRaw,
    this.audioProfile,
    this.audioSampleRate,
    this.audioChannels,
    this.audioBitrate,
    this.hasLocationMetadata,
    this.hasDeviceMetadata,
  });

  /// The container format.
  final VideoContainer? container;

  /// The `ftyp` major brand of an ISO base media file, such as `isom`,
  /// `mp42` or `qt  `.
  final String? majorBrand;

  /// Whether the `moov` box precedes the media data, so that playback can
  /// start before the whole file has been downloaded.
  final bool? isFastStart;

  /// The duration of the presentation.
  final Duration? duration;

  /// The size of the file in bytes.
  final int? fileSize;

  /// The number of video tracks.
  final int? videoTrackCount;

  /// The number of audio tracks.
  final int? audioTrackCount;

  /// The number of tracks that are neither video nor audio, for example
  /// subtitles or timed metadata.
  final int? otherTrackCount;

  /// The codec of the first video track.
  final VideoCodec? videoCodec;

  /// The platform's own identifier for the video codec, such as `video/avc`
  /// on Android or `avc1` on iOS and the web.
  final String? videoCodecRaw;

  /// The codec profile as a lower-case token: for H.264 one of `baseline`,
  /// `constrained_baseline`, `main`, `extended`, `high`, `high10`,
  /// `high422`, `high444`; for HEVC `main` or `main10`.
  final String? videoProfile;

  /// The codec level multiplied by ten: 31 for H.264 Level 3.1.
  final int? videoLevel;

  /// The coded width in pixels, before [rotationDegrees] is applied.
  final int? width;

  /// The coded height in pixels, before [rotationDegrees] is applied.
  final int? height;

  /// The clockwise rotation, in degrees, that a player applies for upright
  /// display: 0, 90, 180 or 270.
  final int? rotationDegrees;

  /// The nominal frame rate declared by the container or the stream.
  final double? frameRate;

  /// The number of frames divided by the duration. Differs noticeably from
  /// [frameRate] for variable-frame-rate recordings.
  final double? averageFrameRate;

  /// The video bitrate in bits per second.
  final int? videoBitrate;

  /// Bits per colour sample: 8 for ordinary SDR video, 10 for most HDR.
  final int? bitDepth;

  /// The colour primaries as a lower-case token, such as `bt709`, `bt2020`.
  final String? colorPrimaries;

  /// The transfer characteristics as a lower-case token, such as `bt709`,
  /// `pq` or `hlg`.
  final String? colorTransfer;

  /// `limited` or `full`.
  final String? colorRange;

  /// The dynamic-range format. Null when it could not be determined, which
  /// is not the same as [HdrFormat.sdr].
  final HdrFormat? hdrFormat;

  /// Whether the file has at least one audio track.
  final bool? hasAudio;

  /// The codec of the first audio track.
  final AudioCodec? audioCodec;

  /// The platform's own identifier for the audio codec.
  final String? audioCodecRaw;

  /// The AAC object type as a lower-case token: `lc`, `he`, `he_v2`, `ld`,
  /// `eld`, `xhe` or `main`.
  final String? audioProfile;

  /// The audio sample rate in Hz.
  final int? audioSampleRate;

  /// The number of audio channels.
  final int? audioChannels;

  /// The audio bitrate in bits per second.
  final int? audioBitrate;

  /// Whether GPS or other location metadata is present.
  final bool? hasLocationMetadata;

  /// Whether recording-device identifiers (make, model, software) are present.
  final bool? hasDeviceMetadata;

  /// Whether the picture is displayed turned by a quarter turn.
  bool? get isRotatedSideways {
    final int? rotation = rotationDegrees;
    return rotation == null ? null : rotation % 180 != 0;
  }

  /// The width of the upright picture, after rotation.
  int? get displayWidth {
    final bool? sideways = isRotatedSideways;
    if (sideways == null) {
      return null;
    }
    return sideways ? height : width;
  }

  /// The height of the upright picture, after rotation.
  int? get displayHeight {
    final bool? sideways = isRotatedSideways;
    if (sideways == null) {
      return null;
    }
    return sideways ? width : height;
  }

  /// Whether the video is HDR, or null when that is unknown.
  bool? get isHdr => hdrFormat?.isHdr;

  /// The overall bitrate of the file in bits per second: its size divided by
  /// its duration. No single track can have a higher bitrate, which makes it
  /// a safe upper bound when a track's own bitrate is unknown. Null when the
  /// size or the duration is unknown.
  int? get overallBitrate {
    final int? size = fileSize;
    final Duration? length = duration;
    if (size == null ||
        length == null ||
        size <= 0 ||
        length <= Duration.zero) {
      return null;
    }
    return (size * 8 * Duration.microsecondsPerSecond / length.inMicroseconds)
        .round();
  }

  /// The frame rate to plan with: the nominal rate, or the average one when
  /// no nominal rate is declared.
  double? get effectiveFrameRate => frameRate ?? averageFrameRate;

  /// Whether the nominal and the average frame rate differ by more than
  /// two percent, which indicates a variable-frame-rate recording. Null when
  /// either rate is unknown.
  bool? get isVariableFrameRate {
    final double? nominal = frameRate;
    final double? average = averageFrameRate;
    if (nominal == null || average == null || nominal <= 0) {
      return null;
    }
    return ((nominal - average).abs() / nominal) > 0.02;
  }

  /// A JSON-compatible map of every field, with nulls preserved.
  Map<String, Object?> toMap() => <String, Object?>{
    'container': container?.token,
    'majorBrand': majorBrand,
    'isFastStart': isFastStart,
    'durationMicroseconds': duration?.inMicroseconds,
    'fileSize': fileSize,
    'videoTrackCount': videoTrackCount,
    'audioTrackCount': audioTrackCount,
    'otherTrackCount': otherTrackCount,
    'videoCodec': videoCodec?.token,
    'videoCodecRaw': videoCodecRaw,
    'videoProfile': videoProfile,
    'videoLevel': videoLevel,
    'width': width,
    'height': height,
    'rotationDegrees': rotationDegrees,
    'frameRate': frameRate,
    'averageFrameRate': averageFrameRate,
    'videoBitrate': videoBitrate,
    'bitDepth': bitDepth,
    'colorPrimaries': colorPrimaries,
    'colorTransfer': colorTransfer,
    'colorRange': colorRange,
    'hdrFormat': hdrFormat?.token,
    'hasAudio': hasAudio,
    'audioCodec': audioCodec?.token,
    'audioCodecRaw': audioCodecRaw,
    'audioProfile': audioProfile,
    'audioSampleRate': audioSampleRate,
    'audioChannels': audioChannels,
    'audioBitrate': audioBitrate,
    'hasLocationMetadata': hasLocationMetadata,
    'hasDeviceMetadata': hasDeviceMetadata,
  };

  @override
  String toString() => 'VideoInfo(${toMap()})';
}
