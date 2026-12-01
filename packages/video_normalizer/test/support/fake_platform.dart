import 'dart:async';

import 'package:video_normalizer_platform_interface/video_normalizer_platform_interface.dart';

import 'info.dart';

/// A scriptable [VideoNormalizerPlatform] for testing the Dart layer.
///
/// It performs no media work. What these tests prove is the Dart logic:
/// the pipeline's order of operations, the cancellation state machine,
/// progress routing and error handling. They say nothing about native
/// transcoding, which is covered by the integration tests.
class FakePlatform extends VideoNormalizerPlatform {
  FakePlatform({VideoInfo? info, VideoCapabilities? capabilities})
    : info = info ?? phoneRecording(),
      capabilitiesValue =
          capabilities ??
          const VideoCapabilities(
            platform: 'fake',
            canEncodeH264: true,
            canEncodeAac: true,
            maxEncodeWidth: 4096,
            maxEncodeHeight: 4096,
          );

  /// What [inspect] returns.
  VideoInfo info;

  /// Per-input overrides of [info], keyed by the input's description.
  final Map<String, VideoInfo> infoByInput = <String, VideoInfo>{};

  /// What [capabilities] returns.
  VideoCapabilities capabilitiesValue;

  /// When set, [inspect] throws it.
  Object? inspectError;

  /// When set, [capabilities] throws it.
  Object? capabilitiesError;

  /// When set, [inspect] waits for it before answering.
  Completer<void>? inspectGate;

  /// Per-input gates: [inspect] of that input waits for its gate, so a test
  /// can let analyses finish in any order.
  final Map<String, Completer<void>> inspectGateByInput =
      <String, Completer<void>>{};

  /// When true, a job completes as soon as it is run. When false, the test
  /// completes it with [completeJob] or [failJob].
  bool autoCompleteJobs = true;

  /// When true, [cancelJob] makes the job fail with `cancelled`, as a real
  /// engine does. When false, the job ignores the cancellation.
  bool honourCancellation = true;

  int inspectCalls = 0;
  int capabilitiesCalls = 0;
  int cleanupCalls = 0;
  int? maxConcurrentJobs;
  final List<EngineJob> jobs = <EngineJob>[];
  final List<String> cancelRequests = <String>[];
  final List<String> releasedPaths = <String>[];
  final Map<String, Completer<EngineJobResult>> _pending =
      <String, Completer<EngineJobResult>>{};
  final StreamController<EngineProgressEvent> _events =
      StreamController<EngineProgressEvent>.broadcast();

  /// The ids of jobs that were run and have not finished.
  Set<String> get runningJobs => _pending.keys.toSet();

  @override
  String get platformName => 'fake';

  @override
  Future<VideoInfo> inspect(VideoInput input) async {
    inspectCalls++;
    final Completer<void>? gate = inspectGate;
    if (gate != null) {
      await gate.future;
    }
    final Completer<void>? ownGate = inspectGateByInput[input.description];
    if (ownGate != null) {
      await ownGate.future;
    }
    final Object? error = inspectError;
    if (error != null) {
      throw error;
    }
    return infoByInput[input.description] ?? info;
  }

  @override
  Future<VideoCapabilities> capabilities() async {
    capabilitiesCalls++;
    final Object? error = capabilitiesError;
    if (error != null) {
      throw error;
    }
    return capabilitiesValue;
  }

  @override
  Future<EngineJobResult> runJob(EngineJob job) {
    jobs.add(job);
    final Completer<EngineJobResult> completer = Completer<EngineJobResult>();
    _pending[job.requestId] = completer;
    if (autoCompleteJobs) {
      completeJob(job.requestId);
    }
    return completer.future;
  }

  /// Completes the running job of [requestId] successfully.
  void completeJob(
    String requestId, {
    int size = 2925000,
    List<VideoNormalizationWarning>? warnings,
  }) {
    final EngineJob job = jobs.lastWhere(
      (EngineJob j) => j.requestId == requestId,
    );
    final ResolvedEncoderSettings? settings = job.settings;
    _pending
        .remove(requestId)!
        .complete(
          EngineJobResult(
            output: FileVideoOutput.forTesting(
              path: job.destination ?? '/cache/video_normalizer/$requestId.mp4',
              size: size,
              onRelease: (String path) async => releasedPaths.add(path),
            ),
            outputInfo: settings == null
                ? job.sourceInfo
                : makeInfo(<String, Object?>{
                    'width': settings.width,
                    'height': settings.height,
                    'frameRate': settings.frameRate.outputFrameRate,
                    'averageFrameRate': settings.frameRate.outputFrameRate,
                    'videoBitrate': settings.videoBitrate,
                    'fileSize': size,
                    'duration': job.sourceInfo.duration,
                  }),
            warnings: warnings ?? const <VideoNormalizationWarning>[],
            videoEncoderName: 'fake.avc.encoder',
          ),
        );
  }

  /// Fails the running job of [requestId] with [error].
  void failJob(String requestId, Object error) {
    _pending.remove(requestId)!.completeError(error);
  }

  @override
  Future<bool> cancelJob(String requestId) async {
    cancelRequests.add(requestId);
    if (!_pending.containsKey(requestId)) {
      return false;
    }
    if (honourCancellation) {
      failJob(
        requestId,
        const NormalizationCancelled(
          'Cancelled by the caller.',
          platform: 'fake',
        ),
      );
    }
    return true;
  }

  /// Emits an engine progress event, as a native engine would.
  void emit(String requestId, VideoProcessingStage stage, [double? fraction]) {
    _events.add(
      EngineProgressEvent(
        requestId: requestId,
        stage: stage,
        fraction: fraction,
      ),
    );
  }

  @override
  Stream<EngineProgressEvent> get progressEvents => _events.stream;

  @override
  Future<void> setMaxConcurrentJobs(int maxConcurrentJobs) async {
    this.maxConcurrentJobs = maxConcurrentJobs;
  }

  @override
  Future<VideoOutput> outputForSource(VideoInput input, VideoInfo info) async {
    return FileVideoOutput.forTesting(
      path: input is FileVideoInput ? input.path : null,
      size: info.fileSize ?? 0,
      sourceInput: input,
      onRelease: (String path) async => releasedPaths.add(path),
    );
  }

  @override
  Future<int> cleanupTemporaryFiles() async {
    cleanupCalls++;
    return 0;
  }

  /// Releases the event stream.
  Future<void> dispose() => _events.close();
}
