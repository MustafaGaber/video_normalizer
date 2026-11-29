import 'dart:async';

import 'package:flutter/services.dart';
import 'package:meta/meta.dart';

import '../errors.dart';
import '../models/enums.dart';
import '../models/resolved_settings.dart';
import '../models/result.dart';
import '../models/video_capabilities.dart';
import '../models/video_info.dart';
import '../models/video_input.dart';
import '../models/video_output.dart';
import '../pigeon/messages.g.dart' as pigeon;
import 'video_normalizer_platform.dart';
import 'web_types_stub.dart' if (dart.library.js_interop) 'web_types_web.dart';

/// The [VideoNormalizerPlatform] used on Android and iOS.
///
/// It talks to the native side exclusively through the channel code that
/// Pigeon generates from `pigeons/messages.dart`; there is no hand-written
/// method channel.
class PigeonVideoNormalizer extends VideoNormalizerPlatform {
  /// Creates the implementation for [platformName] (`android` or `ios`).
  ///
  /// [api] and [events] exist for tests.
  PigeonVideoNormalizer({
    required this.platformName,
    @visibleForTesting pigeon.VideoNormalizerHostApi? api,
    @visibleForTesting Stream<pigeon.PlatformProgressEvent>? events,
  }) : _api = api ?? pigeon.VideoNormalizerHostApi(),
       _injectedEvents = events;

  @override
  final String platformName;

  final pigeon.VideoNormalizerHostApi _api;
  final Stream<pigeon.PlatformProgressEvent>? _injectedEvents;
  Stream<EngineProgressEvent>? _events;

  @override
  Future<VideoInfo> inspect(VideoInput input) async {
    final pigeon.PlatformInput platformInput = _toPlatformInput(input);
    return _guard(
      () async => videoInfoFromPlatform(await _api.inspect(platformInput)),
    );
  }

  @override
  Future<VideoCapabilities> capabilities() => _guard(
    () async => capabilitiesFromPlatform(await _api.getCapabilities()),
  );

  @override
  Future<EngineJobResult> runJob(EngineJob job) async {
    final pigeon.PlatformJobSpec spec = jobSpecToPlatform(
      job,
      _toPlatformInput(job.input),
    );
    return _guard(() async {
      final pigeon.PlatformJobResult result = await _api.runJob(spec);
      return EngineJobResult(
        output: FileVideoOutput._(
          path: result.outputPath,
          size: result.outputSizeBytes,
          // A caller-supplied destination belongs to the caller.
          deleteOnRelease: job.destination == null,
          releaser: _releaseOutput,
        ),
        outputInfo: videoInfoFromPlatform(result.outputInfo),
        warnings: <VideoNormalizationWarning>[
          for (final pigeon.PlatformWarning warning in result.warnings)
            VideoNormalizationWarning(
              code: warning.code,
              message: warning.message,
            ),
        ],
        videoEncoderName: result.videoEncoderName,
        audioEncoderName: result.audioEncoderName,
      );
    });
  }

  @override
  Future<bool> cancelJob(String requestId) =>
      _guard(() => _api.cancelJob(requestId));

  @override
  Stream<EngineProgressEvent> get progressEvents => _events ??= _createEvents();

  @override
  Future<void> setMaxConcurrentJobs(int maxConcurrentJobs) =>
      _guard(() => _api.setMaxConcurrentJobs(maxConcurrentJobs));

  @override
  Future<VideoOutput> outputForSource(VideoInput input, VideoInfo info) async {
    return FileVideoOutput._(
      path: switch (input) {
        FileVideoInput(:final String path) => path,
        FileUrlVideoInput(:final String url) => Uri.tryParse(url)?.toFilePath(),
        ContentUriVideoInput() || BlobVideoInput() => null,
      },
      size: info.fileSize ?? 0,
      deleteOnRelease: false,
      sourceInput: input,
      releaser: _releaseOutput,
    );
  }

  @override
  Future<int> cleanupTemporaryFiles() =>
      _guard(() => _api.cleanupTemporaryFiles());

  Future<void> _releaseOutput(String path) =>
      _guard(() => _api.releaseOutput(path));

  Stream<EngineProgressEvent> _createEvents() {
    final Stream<pigeon.PlatformProgressEvent>? injected = _injectedEvents;
    if (injected == null && RootIsolateToken.instance == null) {
      // Background isolates cannot receive platform events (event channels
      // need a message handler, which only the root isolate can install).
      // Jobs still run and complete; they just report no native progress.
      return const Stream<EngineProgressEvent>.empty();
    }
    final Stream<pigeon.PlatformProgressEvent> source =
        injected ?? pigeon.progressEvents();
    return source
        .map(progressEventFromPlatform)
        .where((EngineProgressEvent? event) => event != null)
        .cast<EngineProgressEvent>()
        .asBroadcastStream();
  }

  pigeon.PlatformInput _toPlatformInput(VideoInput input) {
    switch (input) {
      case FileVideoInput(:final String path):
        return pigeon.PlatformInput(
          kind: pigeon.PlatformInputKind.filePath,
          value: path,
        );
      case ContentUriVideoInput(:final String uri):
        return pigeon.PlatformInput(
          kind: pigeon.PlatformInputKind.contentUri,
          value: uri,
        );
      case FileUrlVideoInput(:final String url):
        return pigeon.PlatformInput(
          kind: pigeon.PlatformInputKind.fileUrl,
          value: url,
        );
      case BlobVideoInput():
        throw InvalidInput(
          'Blob and File inputs are only available on the web.',
          platform: platformName,
        );
    }
  }

  /// Runs [body] and converts every channel error into the typed exception
  /// that belongs to its code.
  Future<T> _guard<T>(Future<T> Function() body) async {
    try {
      return await body();
    } on PlatformException catch (error) {
      throw exceptionFromPlatform(error, platformName);
    }
  }
}

/// Converts a channel error into a [VideoNormalizationException].
///
/// A code outside the documented set is a bug on the native side and becomes
/// an [InternalError] that records the offending code.
@visibleForTesting
VideoNormalizationException exceptionFromPlatform(
  PlatformException error,
  String platformName,
) {
  final Object? rawDetails = error.details;
  final Map<String, Object?>? details = switch (rawDetails) {
    null => null,
    final Map<Object?, Object?> map => map.map(
      (Object? key, Object? value) => MapEntry<String, Object?>('$key', value),
    ),
    _ => <String, Object?>{'details': rawDetails},
  };
  return VideoNormalizationException.fromCode(
    error.code,
    message: error.message,
    platform: platformName,
    details: details,
    cause: error,
  );
}

/// Converts the channel representation of a video description.
@visibleForTesting
VideoInfo videoInfoFromPlatform(pigeon.PlatformVideoInfo info) {
  final int? durationUs = info.durationUs;
  return VideoInfo(
    container: VideoContainer.parse(info.container),
    majorBrand: info.majorBrand,
    isFastStart: info.isFastStart,
    duration: durationUs == null ? null : Duration(microseconds: durationUs),
    fileSize: info.fileSizeBytes,
    videoTrackCount: info.videoTrackCount,
    audioTrackCount: info.audioTrackCount,
    otherTrackCount: info.otherTrackCount,
    videoCodec: VideoCodec.parse(info.videoCodec),
    videoCodecRaw: info.videoCodecRaw,
    videoProfile: info.videoProfile,
    videoLevel: info.videoLevel,
    width: info.width,
    height: info.height,
    rotationDegrees: info.rotationDegrees,
    frameRate: info.frameRate,
    averageFrameRate: info.averageFrameRate,
    videoBitrate: info.videoBitrate,
    bitDepth: info.bitDepth,
    colorPrimaries: info.colorPrimaries,
    colorTransfer: info.colorTransfer,
    colorRange: info.colorRange,
    hdrFormat: HdrFormat.parse(info.hdrFormat),
    hasAudio: info.hasAudio,
    audioCodec: AudioCodec.parse(info.audioCodec),
    audioCodecRaw: info.audioCodecRaw,
    audioProfile: info.audioProfile,
    audioSampleRate: info.audioSampleRate,
    audioChannels: info.audioChannels,
    audioBitrate: info.audioBitrate,
    hasLocationMetadata: info.hasLocationMetadata,
    hasDeviceMetadata: info.hasDeviceMetadata,
  );
}

/// Converts the channel representation of a capability report.
@visibleForTesting
VideoCapabilities capabilitiesFromPlatform(
  pigeon.PlatformCapabilities capabilities,
) {
  return VideoCapabilities(
    platform: capabilities.platform,
    osVersion: capabilities.osVersion,
    backend: capabilities.backend,
    encoders: <VideoEncoderCapability>[
      for (final pigeon.PlatformEncoderInfo encoder in capabilities.encoders)
        VideoEncoderCapability(
          name: encoder.name,
          codec: encoder.codec,
          isHardwareAccelerated: encoder.isHardwareAccelerated,
          maxWidth: encoder.maxWidth,
          maxHeight: encoder.maxHeight,
          maxBitrate: encoder.maxBitrate,
          maxLevelByProfile: _levelsByProfile(
            encoder.profiles,
            encoder.maxLevels,
          ),
          maxInstances: encoder.maxInstances,
        ),
    ],
    canEncodeH264: capabilities.canEncodeH264,
    canEncodeAac: capabilities.canEncodeAac,
    maxEncodeWidth: capabilities.maxEncodeWidth,
    maxEncodeHeight: capabilities.maxEncodeHeight,
    hasHardwareH264Encoder: capabilities.hasHardwareH264Encoder,
    supportsHdrToSdrToneMapping: capabilities.supportsHdrToSdrToneMapping,
    hdrToneMappingDetail: capabilities.hdrToneMappingDetail,
  );
}

Map<H264Profile, H264Level> _levelsByProfile(
  List<String>? profiles,
  List<int>? maxLevels,
) {
  final Map<H264Profile, H264Level> result = <H264Profile, H264Level>{};
  if (profiles == null || maxLevels == null) {
    return result;
  }
  for (int i = 0; i < profiles.length && i < maxLevels.length; i++) {
    final H264Profile? profile = H264Profile.tryParse(profiles[i]);
    if (profile == null) {
      continue;
    }
    // Encoders may report levels this package does not model (above 5.2);
    // use the highest modelled level at or below the reported one.
    H264Level? level;
    for (final H264Level candidate in H264Level.values) {
      if (candidate.tenths <= maxLevels[i]) {
        level = candidate;
      }
    }
    if (level != null) {
      final H264Level? existing = result[profile];
      if (existing == null || level.tenths > existing.tenths) {
        result[profile] = level;
      }
    }
  }
  return result;
}

/// Converts a channel progress event; returns null for an unknown stage,
/// which is dropped rather than misreported.
@visibleForTesting
EngineProgressEvent? progressEventFromPlatform(
  pigeon.PlatformProgressEvent event,
) {
  final VideoProcessingStage? stage = VideoProcessingStage.tryParse(
    event.stage,
  );
  if (stage == null) {
    return null;
  }
  final double? fraction = event.fraction;
  return EngineProgressEvent(
    requestId: event.requestId,
    stage: stage,
    fraction: fraction == null || fraction.isNaN
        ? null
        : fraction.clamp(0.0, 1.0),
  );
}

/// Converts an [EngineJob] into the channel message the native side runs.
@visibleForTesting
pigeon.PlatformJobSpec jobSpecToPlatform(
  EngineJob job,
  pigeon.PlatformInput input,
) {
  final ResolvedEncoderSettings? settings = job.settings;
  final VideoInfo source = job.sourceInfo;
  final Duration? duration = source.duration;

  final pigeon.PlatformJobSpec spec =
      pigeon.PlatformJobSpec(
          requestId: job.requestId,
          input: input,
          action: job.action == VideoNormalizationAction.remuxed
              ? pigeon.PlatformJobAction.remux
              : pigeon.PlatformJobAction.transcode,
          stripLocationMetadata: job.stripLocationMetadata,
          audioMode: pigeon.PlatformAudioMode.passthrough,
          sourceIsHdr: settings?.sourceIsHdr ?? false,
          allowHdrPassThrough: settings?.hdrFallback == HdrFallback.passThrough,
        )
        ..destinationPath = job.destination
        ..sourceDurationUs = duration?.inMicroseconds;

  if (settings == null) {
    // Remux: every stream is copied. The estimate for the free-space check
    // is the size of the source.
    spec
      ..audioMode = source.hasAudio == false
          ? pigeon.PlatformAudioMode.none
          : pigeon.PlatformAudioMode.passthrough
      ..audioSampleRate = source.audioSampleRate
      ..audioChannels = source.audioChannels
      ..expectedFrameRate = source.effectiveFrameRate
      ..estimatedOutputBytes = source.fileSize;
    return spec;
  }

  final FrameRatePlan frameRate = settings.frameRate;
  spec
    ..width = settings.width
    ..height = settings.height
    ..videoBitrate = settings.videoBitrate
    ..h264Profile = settings.profile.token
    ..h264Level = settings.level.tenths
    ..keyframeIntervalSeconds = settings.keyframeIntervalSeconds
    ..maxBFrames = settings.maxBFrames
    ..frameDecimationFactor = frameRate.mode == FrameRateMode.decimate
        ? frameRate.decimationFactor
        : null
    ..frameRateCap = frameRate.mode == FrameRateMode.cap ? frameRate.cap : null
    ..sourceFrameRate = frameRate.sourceFrameRate
    ..expectedFrameRate = frameRate.mode == FrameRateMode.cap
        ? null
        : frameRate.outputFrameRate
    ..audioMode = switch (settings.audio.mode) {
      AudioMode.none => pigeon.PlatformAudioMode.none,
      AudioMode.passthrough => pigeon.PlatformAudioMode.passthrough,
      AudioMode.encode => pigeon.PlatformAudioMode.encode,
    }
    ..audioSampleRate = settings.audio.sampleRate
    ..audioChannels = settings.audio.channels
    ..audioBitrate = settings.audio.bitrate
    ..estimatedOutputBytes = duration == null
        ? null
        : settings.estimateOutputBytes(duration);
  return spec;
}

/// A [VideoOutput] that is a file on the device.
final class FileVideoOutput extends VideoOutput {
  FileVideoOutput._({
    required this.path,
    required this.size,
    required this.deleteOnRelease,
    required this._releaser,
    this.sourceInput,
  });

  /// Creates a file output for tests and fakes.
  @visibleForTesting
  FileVideoOutput.forTesting({
    required this.path,
    required this.size,
    this.sourceInput,
    Future<void> Function(String path)? onRelease,
  }) : deleteOnRelease = sourceInput == null,
       _releaser = onRelease ?? ((String _) async {});

  /// The absolute path of the file. Null only when this output is a skipped
  /// source that was given as a content URI; use [sourceInput] then.
  @override
  final String? path;

  @override
  final int size;

  /// The original input when this output is the untouched source, which
  /// matters for sources that have no path, such as Android content URIs.
  final VideoInput? sourceInput;

  /// Whether [release] deletes the file. False for a skipped source and for
  /// an output written to a caller-supplied destination.
  final bool deleteOnRelease;

  final Future<void> Function(String path) _releaser;
  bool _released = false;

  @override
  WebBlob? get blob => null;

  @override
  bool get isSourceFile => sourceInput != null;

  @override
  Future<void> release() async {
    final String? file = path;
    if (_released || !deleteOnRelease || file == null) {
      return;
    }
    _released = true;
    await _releaser(file);
  }

  @override
  String toString() =>
      'FileVideoOutput(${path ?? sourceInput}, $size bytes'
      '${isSourceFile ? ', source' : ''})';
}
