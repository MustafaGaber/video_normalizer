import 'package:video_normalizer_platform_interface/video_normalizer_platform_interface.dart';

/// Converts between the Dart models and the plain maps exchanged with the
/// worker. Pure: no browser types appear here.
abstract final class WorkerMessages {
  /// The `settings` part of a run request, or null for a remux.
  static Map<String, Object?>? settings(EngineJob job) {
    final ResolvedEncoderSettings? settings = job.settings;
    if (job.action != VideoNormalizationAction.transcoded || settings == null) {
      return null;
    }
    final FrameRatePlan plan = settings.frameRate;
    return <String, Object?>{
      'width': settings.width,
      'height': settings.height,
      'videoBitrate': settings.videoBitrate,
      'profile': settings.profile.token,
      'level': settings.level.tenths,
      'keyframeIntervalSeconds': settings.keyframeIntervalSeconds,
      'frameRateMode': plan.mode.name,
      'decimationFactor': plan.decimationFactor,
      'frameRateCap': plan.cap,
      'expectedFrameRate': expectedFrameRate(job) ?? 30.0,
      'sourceIsHdr': settings.sourceIsHdr,
      'hdrFallback': settings.hdrFallback.name,
    };
  }

  /// The frame rate the output is expected to have: the predicted rate, the
  /// cap, or the source's own rate. Null when none of them is known.
  static double? expectedFrameRate(EngineJob job) {
    final FrameRatePlan? plan = job.settings?.frameRate;
    return plan?.outputFrameRate ??
        plan?.cap ??
        job.sourceInfo.effectiveFrameRate;
  }

  /// The audio part of a run request.
  ///
  /// A remux copies compliant audio and has no audio otherwise; the decision
  /// engine only chooses a remux when the audio needs no work.
  static AudioPlan audioPlan(EngineJob job) {
    final ResolvedEncoderSettings? settings = job.settings;
    if (settings != null) {
      return settings.audio;
    }
    final VideoInfo info = job.sourceInfo;
    return info.hasAudio == true
        ? AudioPlan(
            mode: AudioMode.passthrough,
            sampleRate: info.audioSampleRate,
            channels: info.audioChannels,
            bitrate: info.audioBitrate,
          )
        : const AudioPlan.none();
  }

  /// The `audio` part of a run request.
  static Map<String, Object?> audio(AudioPlan plan) => <String, Object?>{
    'mode': plan.mode.name,
    'sampleRate': plan.sampleRate,
    'channels': plan.channels,
    'bitrate': plan.mode == AudioMode.encode ? plan.bitrate : null,
  };

  /// Converts the worker's description of a file.
  static VideoInfo videoInfo(Map<String, Object?> map) {
    final int? durationUs = asInt(map['durationUs']);
    return VideoInfo(
      container: VideoContainer.parse(map['container'] as String?),
      majorBrand: map['majorBrand'] as String?,
      isFastStart: map['isFastStart'] as bool?,
      duration: durationUs == null ? null : Duration(microseconds: durationUs),
      fileSize: asInt(map['fileSize']),
      videoTrackCount: asInt(map['videoTrackCount']),
      audioTrackCount: asInt(map['audioTrackCount']),
      otherTrackCount: asInt(map['otherTrackCount']),
      videoCodec: VideoCodec.parse(map['videoCodec'] as String?),
      videoCodecRaw: map['videoCodecRaw'] as String?,
      videoProfile: map['videoProfile'] as String?,
      videoLevel: asInt(map['videoLevel']),
      width: asInt(map['width']),
      height: asInt(map['height']),
      rotationDegrees: asInt(map['rotationDegrees']),
      frameRate: asDouble(map['frameRate']),
      averageFrameRate: asDouble(map['averageFrameRate']),
      videoBitrate: asInt(map['videoBitrate']),
      bitDepth: asInt(map['bitDepth']),
      colorPrimaries: map['colorPrimaries'] as String?,
      colorTransfer: map['colorTransfer'] as String?,
      colorRange: map['colorRange'] as String?,
      hdrFormat: HdrFormat.parse(map['hdrFormat'] as String?),
      hasAudio: map['hasAudio'] as bool?,
      audioCodec: AudioCodec.parse(map['audioCodec'] as String?),
      audioCodecRaw: map['audioCodecRaw'] as String?,
      audioProfile: map['audioProfile'] as String?,
      audioSampleRate: asInt(map['audioSampleRate']),
      audioChannels: asInt(map['audioChannels']),
      audioBitrate: asInt(map['audioBitrate']),
      hasLocationMetadata: map['hasLocationMetadata'] as bool?,
      hasDeviceMetadata: map['hasDeviceMetadata'] as bool?,
    );
  }

  /// Converts the worker's warnings.
  static List<VideoNormalizationWarning> warnings(Object? list) =>
      <VideoNormalizationWarning>[
        if (list is List)
          for (final Object? entry in list)
            if (entry is Map)
              VideoNormalizationWarning(
                code: '${entry['code']}',
                message: '${entry['message']}',
              ),
      ];

  /// Converts a worker error into the exception of its code.
  static VideoNormalizationException exception(
    String code,
    String? message,
    Map<String, Object?>? details,
  ) => VideoNormalizationException.fromCode(
    code,
    message: message,
    platform: 'web',
    details: details,
  );

  /// Reads a JavaScript number as an int. JavaScript has one number type, so
  /// integers may arrive as doubles.
  static int? asInt(Object? value) => switch (value) {
    final int v => v,
    final double v when v.isFinite => v.round(),
    _ => null,
  };

  /// Reads a JavaScript number as a double.
  static double? asDouble(Object? value) => switch (value) {
    final num v when v.isFinite => v.toDouble(),
    _ => null,
  };

  /// Converts a map that came out of `dartify()` into a string-keyed one,
  /// recursively.
  static Map<String, Object?> stringMap(Object? value) => <String, Object?>{
    if (value is Map)
      for (final MapEntry<Object?, Object?> entry in value.entries)
        '${entry.key}': _plain(entry.value),
  };

  static Object? _plain(Object? value) => switch (value) {
    final Map<Object?, Object?> map => stringMap(map),
    final List<Object?> list => list.map(_plain).toList(),
    _ => value,
  };
}
