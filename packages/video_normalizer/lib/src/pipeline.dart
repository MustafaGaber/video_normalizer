import 'dart:math' as math;

import 'package:video_normalizer_platform_interface/video_normalizer_platform_interface.dart';

import 'progress_hub.dart';
import 'task_registry.dart';

/// Runs one request through the stages every platform shares:
///
/// analyze → decide → resolve encoder settings → process (skip | remux |
/// transcode) → validate → report.
///
/// Analysis, processing and validation are delegated to the platform; the
/// decision and the encoder settings are computed here, once, for all
/// platforms.
class NormalizationPipeline {
  /// Creates a pipeline.
  NormalizationPipeline({
    required this.platform,
    required this.progress,
    required this._capabilities,
    this.decisionEngine = const DecisionEngine(),
    this.resolver = const EncoderSettingsResolver(),
    this.targetSizePlanner = const TargetSizePlanner(),
    Clock? clock,
  }) : _clock = clock ?? DateTime.now;

  /// The platform implementation that analyzes and processes.
  final VideoNormalizerPlatform platform;

  /// Where stage changes are reported.
  final ProgressHub progress;

  /// Decides between skip, remux and transcode.
  final DecisionEngine decisionEngine;

  /// Computes the encoder settings.
  final EncoderSettingsResolver resolver;

  /// Fits the settings to a target file size.
  final TargetSizePlanner targetSizePlanner;

  final Future<VideoCapabilities> Function() _capabilities;
  final Clock _clock;

  /// Runs [task] to completion and returns its result.
  ///
  /// Reports every stage change to [progress], including the terminal one.
  /// Throws a [VideoNormalizationException] on failure; nothing else escapes.
  Future<VideoNormalizationResult> run(NormalizationTask task) async {
    final VideoNormalizationRequest request = task.request;
    final String id = request.id;
    final DateTime startedAt = _clock();
    progress.begin(id);
    try {
      final VideoNormalizationResult result = await _run(task, startedAt);
      progress.report(id, VideoProcessingStage.completed, fraction: 1);
      return result;
    } on VideoNormalizationException catch (error) {
      final VideoNormalizationException reported = _translate(task, error);
      progress.report(
        id,
        reported is NormalizationCancelled
            ? VideoProcessingStage.cancelled
            : VideoProcessingStage.failed,
      );
      if (identical(reported, error)) {
        rethrow;
      }
      throw reported;
    } on Object catch (error, stackTrace) {
      progress.report(id, VideoProcessingStage.failed);
      throw InternalError(
        'Unexpected error while normalizing ${request.input.description}: $error',
        platform: 'dart',
        details: <String, Object?>{
          'requestId': id,
          'stackTrace': '$stackTrace',
        },
        cause: error,
      );
    }
  }

  Future<VideoNormalizationResult> _run(
    NormalizationTask task,
    DateTime startedAt,
  ) async {
    final VideoNormalizationRequest request = task.request;
    final String id = request.id;
    final VideoNormalizationConfiguration configuration = request.configuration;

    // ---- initialize: nothing is processed unless the platform is able to ----
    progress.report(id, VideoProcessingStage.initializing);
    final VideoCapabilities capabilities = await _capabilities();
    _requireSupported(capabilities);
    task.throwIfCancelled();

    // ---- analyze ----
    progress.report(id, VideoProcessingStage.analyzing);
    final VideoInfo info = await platform.inspect(request.input);
    task.throwIfCancelled();

    // ---- decide ----
    final VideoNormalizationDecision decision = decisionEngine.decide(
      info: info,
      configuration: configuration,
      skipPolicy: request.skipPolicy,
      metadataPolicy: request.metadataPolicy,
      targetSizeBytes: request.targetSizeBytes,
    );

    // ---- resolve ----
    ResolvedEncoderSettings? settings;
    if (decision.action == VideoNormalizationAction.transcoded) {
      progress.report(id, VideoProcessingStage.preparing);
      settings = resolver.resolve(info: info, configuration: configuration);
      final int? targetSize = request.targetSizeBytes;
      if (targetSize != null) {
        settings = targetSizePlanner.plan(
          settings: settings,
          info: info,
          configuration: configuration,
          targetSizeBytes: targetSize,
        );
      }
      _requireEncodable(settings, capabilities);
    }

    if (request.skipPolicy == SkipPolicy.analyzeOnly) {
      return VideoNormalizationResult(
        requestId: id,
        action: decision.action,
        decision: decision,
        sourceInfo: info,
        settings: settings,
        statistics: _statistics(decision.action, info, null, null, startedAt),
        warnings: _settingsWarnings(settings),
      );
    }

    // ---- process ----
    if (decision.action == VideoNormalizationAction.skipped) {
      final VideoOutput output = await platform.outputForSource(
        request.input,
        info,
      );
      task.throwIfCancelled();
      return VideoNormalizationResult(
        requestId: id,
        action: VideoNormalizationAction.skipped,
        decision: decision,
        sourceInfo: info,
        output: output,
        outputInfo: info,
        statistics: _statistics(
          decision.action,
          info,
          info,
          output.size,
          startedAt,
        ),
      );
    }

    // Jobs reach the engine in the order in which normalize() was called,
    // however long each source took to analyze.
    await task.turn;
    task.throwIfCancelled();
    final Future<EngineJobResult> running = Future<EngineJobResult>.sync(
      () => platform.runJob(
        EngineJob(
          requestId: id,
          input: request.input,
          action: decision.action,
          sourceInfo: info,
          settings: settings,
          stripLocationMetadata:
              request.metadataPolicy == MetadataPolicy.stripLocation,
          destination: request.destination,
        ),
      ),
    );
    // runJob() has taken its place in the engine's queue by the time it
    // returns its future.
    task.markHandedOver();
    final EngineJobResult engineResult = await running;

    // A cancellation that arrived while the engine was finishing still wins:
    // after cancel() the caller must not be handed a result.
    if (task.cancelRequested) {
      await _releaseQuietly(engineResult.output);
      task.throwIfCancelled();
    }

    final int outputSize = engineResult.output.size;
    return VideoNormalizationResult(
      requestId: id,
      action: decision.action,
      decision: decision,
      sourceInfo: info,
      output: engineResult.output,
      outputInfo: engineResult.outputInfo,
      settings: settings,
      statistics: _statistics(
        decision.action,
        info,
        engineResult.outputInfo,
        outputSize,
        startedAt,
      ),
      warnings: <VideoNormalizationWarning>[
        ..._settingsWarnings(settings),
        ...engineResult.warnings,
        ..._sizeWarnings(info, outputSize, request.targetSizeBytes),
      ],
    );
  }

  /// A timeout is implemented as a cancellation; report it as what it is.
  VideoNormalizationException _translate(
    NormalizationTask task,
    VideoNormalizationException error,
  ) {
    if (task.timedOut && error is NormalizationCancelled) {
      return NormalizationTimeout(
        'Request ${task.request.id} did not finish within ${task.request.timeout}; '
        'it was cancelled and its partial output removed.',
        platform: error.platform,
        details: <String, Object?>{
          'requestId': task.request.id,
          'timeoutMilliseconds': task.request.timeout?.inMilliseconds,
        },
        cause: error,
      );
    }
    return error;
  }

  void _requireSupported(VideoCapabilities capabilities) {
    if (capabilities.missingCapabilities.isNotEmpty) {
      final String missing = capabilities.missingCapabilities.join(', ');
      if (capabilities.platform == 'web') {
        throw BrowserCapabilityError(
          'This browser cannot run video_normalizer. Missing: $missing.',
          platform: capabilities.platform,
          details: <String, Object?>{
            'missing': capabilities.missingCapabilities,
          },
        );
      }
      throw EncoderConfigurationUnsupported(
        'This device cannot run video_normalizer. Missing: $missing.',
        platform: capabilities.platform,
        details: <String, Object?>{'missing': capabilities.missingCapabilities},
      );
    }
    if (capabilities.canEncodeH264 == false) {
      throw EncoderConfigurationUnsupported(
        'No H.264 encoder is available on this device.',
        platform: capabilities.platform,
      );
    }
  }

  /// Rejects settings that the reported encoders cannot produce, before the
  /// platform is asked to do any work. The platform repeats the check against
  /// the live encoder; this one catches impossible custom presets early.
  void _requireEncodable(
    ResolvedEncoderSettings settings,
    VideoCapabilities capabilities,
  ) {
    final int? maxWidth = capabilities.maxEncodeWidth;
    final int? maxHeight = capabilities.maxEncodeHeight;
    if (maxWidth != null && maxHeight != null) {
      final int long = math.max(settings.width, settings.height);
      final int short = math.min(settings.width, settings.height);
      if (long > math.max(maxWidth, maxHeight) ||
          short > math.min(maxWidth, maxHeight)) {
        throw EncoderConfigurationUnsupported(
          'The H.264 encoder supports at most $maxWidth×$maxHeight, but '
          '${settings.width}×${settings.height} was requested.',
          platform: capabilities.platform,
          details: <String, Object?>{
            'width': settings.width,
            'height': settings.height,
            'maxEncodeWidth': maxWidth,
            'maxEncodeHeight': maxHeight,
          },
        );
      }
    }
    final bool profilesKnown = capabilities.encoders.any(
      (VideoEncoderCapability encoder) =>
          encoder.codec == 'h264' && encoder.maxLevelByProfile.isNotEmpty,
    );
    if (profilesKnown && capabilities.maxLevelFor(settings.profile) == null) {
      throw EncoderConfigurationUnsupported(
        'No H.264 encoder on this device supports the ${settings.profile.token} profile.',
        platform: capabilities.platform,
        details: <String, Object?>{'profile': settings.profile.token},
      );
    }
  }

  List<VideoNormalizationWarning> _settingsWarnings(
    ResolvedEncoderSettings? settings,
  ) {
    if (settings == null || !settings.downscaledForTargetSize) {
      return const <VideoNormalizationWarning>[];
    }
    return <VideoNormalizationWarning>[
      VideoNormalizationWarning(
        code: VideoNormalizationWarning.downscaledForTargetSize,
        message:
            'The resolution was lowered to ${settings.width}×${settings.height} '
            'to reach the target file size.',
      ),
    ];
  }

  List<VideoNormalizationWarning> _sizeWarnings(
    VideoInfo source,
    int outputSize,
    int? targetSize,
  ) {
    final int? sourceSize = source.fileSize;
    return <VideoNormalizationWarning>[
      if (targetSize != null && outputSize > targetSize)
        VideoNormalizationWarning(
          code: VideoNormalizationWarning.targetSizeExceeded,
          message:
              'The output is $outputSize bytes, above the target of $targetSize bytes. '
              'Encoder rate control is approximate.',
        ),
      // A remux rewrites the index, so its size always differs from the
      // source by a few hundred bytes either way. That is not worth a
      // warning; one percent is.
      if (sourceSize != null &&
          outputSize >
              sourceSize * (1 + VideoNormalizationWarning.sizeGrowthTolerance))
        VideoNormalizationWarning(
          code: VideoNormalizationWarning.outputLargerThanSource,
          message:
              'The output ($outputSize bytes) is larger than the source ($sourceSize bytes).',
        ),
    ];
  }

  VideoNormalizationStatistics _statistics(
    VideoNormalizationAction action,
    VideoInfo source,
    VideoInfo? output,
    int? outputSize,
    DateTime startedAt,
  ) {
    return VideoNormalizationStatistics(
      action: action,
      processingTime: _clock().difference(startedAt),
      sourceSize: source.fileSize,
      outputSize: outputSize,
      sourceWidth: source.displayWidth,
      sourceHeight: source.displayHeight,
      outputWidth: output?.displayWidth,
      outputHeight: output?.displayHeight,
      sourceVideoCodec: source.videoCodec,
      outputVideoCodec: output?.videoCodec,
      sourceAudioCodec: source.audioCodec,
      outputAudioCodec: output?.audioCodec,
      sourceFrameRate: source.effectiveFrameRate,
      outputFrameRate: output?.effectiveFrameRate,
      sourceDuration: source.duration,
      outputDuration: output?.duration,
      sourceAudioSampleRate: source.audioSampleRate,
      outputAudioSampleRate: output?.audioSampleRate,
      sourceAudioChannels: source.audioChannels,
      outputAudioChannels: output?.audioChannels,
    );
  }

  Future<void> _releaseQuietly(VideoOutput output) async {
    try {
      await output.release();
    } on Object {
      // The request is being cancelled; a failed clean-up must not replace
      // the cancellation with a different error. Leftovers are removed by
      // cleanupTemporaryFiles().
    }
  }
}
