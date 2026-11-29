import 'package:meta/meta.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import '../errors.dart';
import '../models/enums.dart';
import '../models/resolved_settings.dart';
import '../models/result.dart';
import '../models/video_capabilities.dart';
import '../models/video_info.dart';
import '../models/video_input.dart';
import '../models/video_output.dart';

/// A fully specified unit of work for a platform engine.
///
/// The pipeline in `package:video_normalizer` has already analyzed the source
/// and decided what to do. A platform executes the job exactly as described,
/// validates the output, and reports what it produced. It makes no policy
/// decisions of its own.
@immutable
class EngineJob {
  /// Creates a job.
  const EngineJob({
    required this.requestId,
    required this.input,
    required this.action,
    required this.sourceInfo,
    required this.stripLocationMetadata,
    this.settings,
    this.destination,
  }) : assert(
         action != VideoNormalizationAction.skipped,
         'A skipped source is never sent to the engine.',
       ),
       assert(
         action != VideoNormalizationAction.transcoded || settings != null,
         'Transcoding requires resolved settings.',
       );

  /// The id of the request this job belongs to.
  final String requestId;

  /// The source.
  final VideoInput input;

  /// [VideoNormalizationAction.remuxed] or
  /// [VideoNormalizationAction.transcoded].
  final VideoNormalizationAction action;

  /// What analysis found in the source.
  final VideoInfo sourceInfo;

  /// The resolved encoder settings; null when remuxing.
  final ResolvedEncoderSettings? settings;

  /// Whether location and device metadata must be left out of the output.
  final bool stripLocationMetadata;

  /// The caller-supplied destination path, or null for the managed directory.
  final String? destination;
}

/// What a platform engine produced for an [EngineJob].
@immutable
class EngineJobResult {
  /// Creates a job result.
  const EngineJobResult({
    required this.output,
    required this.outputInfo,
    this.warnings = const <VideoNormalizationWarning>[],
    this.videoEncoderName,
    this.audioEncoderName,
  });

  /// The validated output.
  final VideoOutput output;

  /// What the platform read back from the output while validating it.
  final VideoInfo outputInfo;

  /// Remarks about permitted deviations, such as a lowered H.264 level.
  final List<VideoNormalizationWarning> warnings;

  /// The name of the video encoder that was used, when known.
  final String? videoEncoderName;

  /// The name of the audio encoder that was used, when known.
  final String? audioEncoderName;
}

/// A progress update emitted by a platform engine while it runs a job.
@immutable
class EngineProgressEvent {
  /// Creates a progress event.
  const EngineProgressEvent({
    required this.requestId,
    required this.stage,
    this.fraction,
  });

  /// The request the event belongs to.
  final String requestId;

  /// One of `preparing`, `transcoding`, `remuxing`, `finalizing`,
  /// `validating`.
  final VideoProcessingStage stage;

  /// 0.0 to 1.0, or null when the engine cannot report progress.
  final double? fraction;

  @override
  String toString() =>
      'EngineProgressEvent($requestId, ${stage.name}, $fraction)';
}

/// The contract every platform implementation of `video_normalizer` fulfils.
///
/// Platform implementations extend this class (rather than implement it), so
/// that new methods with default implementations do not break them.
///
/// Every method that fails throws a [VideoNormalizationException].
abstract class VideoNormalizerPlatform extends PlatformInterface {
  /// Constructs a platform implementation.
  VideoNormalizerPlatform() : super(token: _token);

  static final Object _token = Object();

  static VideoNormalizerPlatform _instance = _UnregisteredVideoNormalizer();

  /// The implementation in use. Platform packages set it when they register.
  static VideoNormalizerPlatform get instance => _instance;

  static set instance(VideoNormalizerPlatform instance) {
    PlatformInterface.verifyToken(instance, _token);
    _instance = instance;
  }

  /// `android`, `ios` or `web`; used in error reports.
  String get platformName;

  /// Reads stream-level information about [input] without decoding media.
  ///
  /// Throws [InvalidInput] for missing, unreadable, empty or zero-duration
  /// inputs and for files without a video track.
  Future<VideoInfo> inspect(VideoInput input);

  /// Reports what this platform can do.
  Future<VideoCapabilities> capabilities();

  /// Runs [job] and completes when it has finished and been validated.
  ///
  /// Jobs are scheduled first-in first-out, subject to
  /// [setMaxConcurrentJobs]. Throws [NormalizationCancelled] when the job was
  /// cancelled.
  Future<EngineJobResult> runJob(EngineJob job);

  /// Cancels the queued or running job of [requestId].
  ///
  /// Completes once the job has fully stopped, its partial output is deleted
  /// and its resources are released. Returns false when no such job exists.
  Future<bool> cancelJob(String requestId);

  /// Progress of every job on this platform, tagged with its request id.
  Stream<EngineProgressEvent> get progressEvents;

  /// Sets how many jobs may run at the same time (1 or 2).
  Future<void> setMaxConcurrentJobs(int maxConcurrentJobs);

  /// Wraps a source that needs no processing as a [VideoOutput] whose
  /// `isSourceFile` is true.
  Future<VideoOutput> outputForSource(VideoInput input, VideoInfo info);

  /// Deletes temporary files left behind by earlier runs that belong to no
  /// active job. Returns the number of files removed.
  Future<int> cleanupTemporaryFiles();
}

final class _UnregisteredVideoNormalizer extends VideoNormalizerPlatform {
  Never _fail() => throw const InternalError(
    'No video_normalizer implementation is registered for this platform. '
    'video_normalizer supports Android, iOS and the web (Chromium).',
    platform: 'dart',
  );

  @override
  String get platformName => 'unsupported';

  @override
  Future<VideoInfo> inspect(VideoInput input) async => _fail();

  @override
  Future<VideoCapabilities> capabilities() async => _fail();

  @override
  Future<EngineJobResult> runJob(EngineJob job) async => _fail();

  @override
  Future<bool> cancelJob(String requestId) async => false;

  @override
  Stream<EngineProgressEvent> get progressEvents =>
      const Stream<EngineProgressEvent>.empty();

  @override
  Future<void> setMaxConcurrentJobs(int maxConcurrentJobs) async {}

  @override
  Future<VideoOutput> outputForSource(VideoInput input, VideoInfo info) async =>
      _fail();

  @override
  Future<int> cleanupTemporaryFiles() async => 0;
}
