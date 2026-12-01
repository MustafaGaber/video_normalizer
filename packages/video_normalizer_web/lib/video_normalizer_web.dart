/// The web implementation of the `video_normalizer` plugin, for
/// Chromium-based browsers.
///
/// All media work happens in a dedicated Web Worker built on WebCodecs; this
/// library only posts messages to it and receives progress and results.
library;

import 'dart:async';
import 'dart:ui_web' as ui_web;

import 'package:flutter/foundation.dart';
import 'package:flutter_web_plugins/flutter_web_plugins.dart';
import 'package:video_normalizer_platform_interface/video_normalizer_platform_interface.dart';
import 'package:web/web.dart' as web;

import 'src/capability_detector.dart';
import 'src/job_queue.dart';
import 'src/output_validator.dart';
import 'src/web_environment.dart';
import 'src/web_video_output.dart';
import 'src/worker_messages.dart';
import 'src/worker_session.dart';

export 'src/capability_detector.dart'
    show BrowserEnvironment, CapabilityDetector, WebCapability;
export 'src/web_video_output.dart' show WebVideoOutput;

/// What the worker reported about one finished job. For diagnostics and
/// tests; nothing here is needed to use the plugin.
@immutable
class WebJobReport {
  /// Creates a report.
  const WebJobReport({
    required this.requestId,
    required this.statistics,
    required this.workerTerminated,
  });

  /// The request the job belonged to.
  final String requestId;

  /// The worker's counters: `videoFramesDecoded`, `videoFramesEncoded`,
  /// `videoFramesDropped`, `openVideoFrames`, `openAudioSamples` (both must
  /// be 0), `usedCanvas`, `videoEncoderConfig`, `audioEncoderConfig`,
  /// `indexBytes`, `mediabunnyVersion`.
  final Map<String, Object?> statistics;

  /// Whether the job's worker had been terminated when the report was made.
  final bool workerTerminated;
}

/// The web implementation of [VideoNormalizerPlatform].
class VideoNormalizerWeb extends VideoNormalizerPlatform {
  /// Creates the implementation. [environment] and [workerScriptUrl] exist
  /// for tests; apps use the instance that [registerWith] installs.
  VideoNormalizerWeb({BrowserEnvironment? environment, this._workerScriptUrl})
    : _environment = environment ?? const WebBrowserEnvironment();

  /// Called by Flutter's generated web plugin registrant.
  static void registerWith(Registrar registrar) {
    VideoNormalizerPlatform.instance = VideoNormalizerWeb();
  }

  /// The version of the demuxing and muxing library inside the worker.
  static const String mediabunnyVersion = '1.66.5';

  /// The value reported as `VideoCapabilities.backend`.
  static const String backend = 'webcodecs (mediabunny $mediabunnyVersion)';

  /// The asset key of the worker script inside the app bundle.
  static const String workerAsset =
      'packages/video_normalizer_web/assets/video_normalizer_worker.js';

  /// Overrides where the worker script is loaded from.
  ///
  /// By default it is the package asset, resolved through Flutter's asset
  /// manager. A worker must be same-origin with the page, so an app that
  /// serves its assets from another origin sets this to a same-origin copy.
  static String? workerScriptUrlOverride;

  /// The number of workers that currently exist. Zero when nothing runs.
  static int get activeWorkerCount => WorkerSession.activeCount;

  final BrowserEnvironment _environment;
  final String? _workerScriptUrl;
  final JobQueue<EngineJobResult> _queue = JobQueue<EngineJobResult>();
  final StreamController<EngineProgressEvent> _progress =
      StreamController<EngineProgressEvent>.broadcast();
  final StreamController<WebJobReport> _reports =
      StreamController<WebJobReport>.broadcast();
  WebJobReport? _lastReport;

  /// The report of the job that finished last, or null.
  WebJobReport? get lastJobReport => _lastReport;

  /// A report for every job that finished successfully.
  Stream<WebJobReport> get jobReports => _reports.stream;

  String get _scriptUrl =>
      _workerScriptUrl ??
      workerScriptUrlOverride ??
      ui_web.assetManager.getAssetUrl(workerAsset);

  @override
  String get platformName => 'web';

  @override
  Future<VideoCapabilities> capabilities() =>
      CapabilityDetector(_environment, backend: backend).detect();

  web.Blob _blobOf(VideoInput input) => switch (input) {
    BlobVideoInput(:final web.Blob blob) => blob,
    FileVideoInput() ||
    ContentUriVideoInput() ||
    FileUrlVideoInput() => throw InvalidInput(
      'On the web a video is a Blob or a File '
      '(VideoInput.blob, VideoInput.webFile), not ${input.runtimeType}.',
      platform: platformName,
      details: <String, Object?>{'reason': 'unsupported_input_kind'},
    ),
  };

  /// Refuses to start a worker in a browser that cannot run one, with the
  /// error the caller is promised.
  void _requireWorker() {
    if (!_environment.hasWorker) {
      throw BrowserCapabilityError(
        'This browser cannot run video_normalizer. Missing: ${WebCapability.worker}.',
        platform: platformName,
        details: const <String, Object?>{
          'missing': <String>[WebCapability.worker],
        },
      );
    }
  }

  @override
  Future<VideoInfo> inspect(VideoInput input) async {
    final web.Blob blob = _blobOf(input);
    _requireWorker();
    final WorkerSession session = WorkerSession.start(_scriptUrl);
    try {
      return WorkerMessages.videoInfo(await session.inspect(blob));
    } finally {
      session.terminate();
    }
  }

  @override
  Future<EngineJobResult> runJob(EngineJob job) {
    final web.Blob blob = _blobOf(job.input);
    if (job.destination != null) {
      throw InvalidInput(
        'A destination path cannot be used on the web: the output is a Blob.',
        platform: platformName,
        details: const <String, Object?>{'reason': 'destination_unsupported'},
      );
    }
    _requireWorker();
    return _queue.add(
      job.requestId,
      (void Function(Cancellable) register) => _run(job, blob, register),
      onCancelled: () => NormalizationCancelled(
        'Request ${job.requestId} was cancelled.',
        platform: platformName,
        details: <String, Object?>{'requestId': job.requestId},
      ),
    );
  }

  Future<EngineJobResult> _run(
    EngineJob job,
    web.Blob blob,
    void Function(Cancellable) register,
  ) async {
    final WorkerSession session = WorkerSession.start(_scriptUrl);
    register(_SessionHandle(session));
    try {
      final WorkerJobResult result = await session.run(
        job,
        blob,
        onProgress: (String stage, double? fraction) {
          final VideoProcessingStage? parsed = VideoProcessingStage.tryParse(
            stage,
          );
          if (parsed != null && !_progress.isClosed) {
            _progress.add(
              EngineProgressEvent(
                requestId: job.requestId,
                stage: parsed,
                fraction: fraction == null || fraction.isNaN
                    ? null
                    : fraction.clamp(0.0, 1.0),
              ),
            );
          }
        },
      );
      // The worker has answered; nothing of it is needed any more.
      session.terminate();

      // Validation is never skipped. A mismatch drops the output: the blob
      // goes out of scope here and the browser frees it.
      OutputValidator.validate(
        job: job,
        output: result.info,
        sourceFrameCount: result.sourceFrameCount,
        outputFrameCount: result.outputFrameCount,
      );
      final WebJobReport report = WebJobReport(
        requestId: job.requestId,
        statistics: result.statistics,
        workerTerminated: session.isTerminated,
      );
      _lastReport = report;
      _reports.add(report);
      return EngineJobResult(
        output: WebVideoOutput(result.blob, isSourceFile: false),
        outputInfo: result.info,
        warnings: result.warnings,
      );
    } finally {
      session.terminate();
    }
  }

  @override
  Future<bool> cancelJob(String requestId) => _queue.cancel(requestId);

  @override
  Stream<EngineProgressEvent> get progressEvents => _progress.stream;

  @override
  Future<void> setMaxConcurrentJobs(int maxConcurrentJobs) async {
    _queue.maxConcurrent = maxConcurrentJobs;
  }

  @override
  Future<VideoOutput> outputForSource(VideoInput input, VideoInfo info) async =>
      WebVideoOutput(_blobOf(input), isSourceFile: true);

  /// There are no temporary files on the web: outputs are Blobs, which the
  /// browser frees when the last reference is dropped.
  @override
  Future<int> cleanupTemporaryFiles() async => 0;
}

class _SessionHandle implements Cancellable {
  _SessionHandle(this._session);

  final WorkerSession _session;

  @override
  Future<void> cancel() async {
    // Ask first, so that encoders are closed in an orderly way; terminate in
    // any case, which releases everything the worker still holds.
    await _session.requestCancel();
    _session.terminate();
  }
}
