import 'dart:async';
import 'dart:js_interop';

import 'package:video_normalizer_platform_interface/video_normalizer_platform_interface.dart';
import 'package:web/web.dart' as web;

import 'worker_messages.dart';

extension type _InspectMessage._(JSObject _) implements JSObject {
  external factory _InspectMessage({String type, web.Blob blob});
}

extension type _RunMessage._(JSObject _) implements JSObject {
  external factory _RunMessage({
    String type,
    web.Blob blob,
    String action,
    JSAny? settings,
    JSAny? audio,
    bool stripLocationMetadata,
  });
}

extension type _CancelMessage._(JSObject _) implements JSObject {
  external factory _CancelMessage({String type});
}

extension type _Reply._(JSObject _) implements JSObject {
  external String? get type;
  external JSAny? get info;
  external String? get stage;
  external JSNumber? get fraction;
  external web.Blob? get blob;
  external JSAny? get warnings;
  external JSAny? get statistics;
  external JSNumber? get sourceFrameCount;
  external String? get code;
  external String? get message;
  external JSAny? get details;
}

/// What a worker returned for a finished job.
class WorkerJobResult {
  /// Creates a result.
  const WorkerJobResult({
    required this.blob,
    required this.info,
    required this.outputFrameCount,
    required this.sourceFrameCount,
    required this.warnings,
    required this.statistics,
  });

  /// The output.
  final web.Blob blob;

  /// What the worker read back from the output.
  final VideoInfo info;

  /// The number of video samples in the output, when its index says.
  final int? outputFrameCount;

  /// The number of video samples in the source, when its index says.
  final int? sourceFrameCount;

  /// Remarks about permitted deviations.
  final List<VideoNormalizationWarning> warnings;

  /// The worker's counters: frames decoded, encoded, left open, and the
  /// encoder configurations it used.
  final Map<String, Object?> statistics;
}

/// One dedicated worker, serving one request.
///
/// A worker is created for a request and terminated when the request has
/// been answered, has failed, or was cancelled. Termination releases every
/// decoder, encoder, frame and buffer the worker held.
class WorkerSession {
  WorkerSession._(this._worker) {
    _active++;
    _messages = _onMessage.toJS;
    _errors = _onError.toJS;
    _worker.addEventListener('message', _messages);
    _worker.addEventListener('error', _errors);
  }

  /// Starts a worker from the script at [scriptUrl].
  ///
  /// Throws [WorkerInitFailed] when the browser refuses to create it.
  factory WorkerSession.start(String scriptUrl) {
    try {
      return WorkerSession._(web.Worker(scriptUrl.toJS));
    } on Object catch (error) {
      throw WorkerInitFailed(
        'The worker could not be created from $scriptUrl: $error',
        platform: 'web',
        details: <String, Object?>{'scriptUrl': scriptUrl},
        cause: error,
      );
    }
  }

  static int _active = 0;

  /// The number of workers that exist and have not been terminated.
  static int get activeCount => _active;

  final web.Worker _worker;
  late final JSFunction _messages;
  late final JSFunction _errors;
  final Completer<_Reply> _answer = Completer<_Reply>();
  void Function(String stage, double? fraction)? _onProgress;
  bool _ready = false;
  bool _terminated = false;

  /// Whether [terminate] has run.
  bool get isTerminated => _terminated;

  void _onMessage(web.MessageEvent event) {
    final _Reply reply = event.data as _Reply;
    switch (reply.type) {
      case 'ready':
        _ready = true;
      case 'progress':
        final String? stage = reply.stage;
        if (stage != null) {
          _onProgress?.call(stage, reply.fraction?.toDartDouble);
        }
      default:
        if (!_answer.isCompleted) {
          _answer.complete(reply);
        }
    }
  }

  void _onError(web.Event event) {
    if (_answer.isCompleted) {
      return;
    }
    String description = 'unknown error';
    if (event.isA<web.ErrorEvent>()) {
      final web.ErrorEvent error = event as web.ErrorEvent;
      description = '${error.message} (${error.filename}:${error.lineno})';
    }
    // Before the script announced itself, an error means it did not load.
    _answer.completeError(
      _ready
          ? InternalError(
              'The worker stopped with an uncaught error: $description',
              platform: 'web',
            )
          : WorkerInitFailed(
              'The worker script could not be started: $description',
              platform: 'web',
            ),
      StackTrace.current,
    );
  }

  Future<_Reply> _expect(String type) async {
    final _Reply reply = await _answer.future;
    if (reply.type == 'error') {
      throw WorkerMessages.exception(
        reply.code ?? 'internal',
        reply.message,
        WorkerMessages.stringMap(reply.details.dartify()),
      );
    }
    if (reply.type != type) {
      throw InternalError(
        'The worker answered "${reply.type}" where "$type" was expected.',
        platform: 'web',
      );
    }
    return reply;
  }

  /// Asks the worker to describe [blob].
  Future<Map<String, Object?>> inspect(web.Blob blob) async {
    _worker.postMessage(_InspectMessage(type: 'inspect', blob: blob));
    final _Reply reply = await _expect('inspected');
    return WorkerMessages.stringMap(reply.info.dartify());
  }

  /// Runs [job] on [blob] and reports progress through [onProgress].
  Future<WorkerJobResult> run(
    EngineJob job,
    web.Blob blob, {
    required void Function(String stage, double? fraction) onProgress,
  }) async {
    _onProgress = onProgress;
    _worker.postMessage(
      _RunMessage(
        type: 'run',
        blob: blob,
        action: job.action == VideoNormalizationAction.transcoded
            ? 'transcode'
            : 'remux',
        settings: WorkerMessages.settings(job).jsify(),
        audio: WorkerMessages.audio(WorkerMessages.audioPlan(job)).jsify(),
        stripLocationMetadata: job.stripLocationMetadata,
      ),
    );
    final _Reply reply = await _expect('done');
    final web.Blob? output = reply.blob;
    if (output == null) {
      throw const InternalError(
        'The worker reported success without an output.',
        platform: 'web',
      );
    }
    final Map<String, Object?> info = WorkerMessages.stringMap(
      reply.info.dartify(),
    );
    return WorkerJobResult(
      blob: output,
      info: WorkerMessages.videoInfo(info),
      outputFrameCount: WorkerMessages.asInt(info['videoFrameCount']),
      sourceFrameCount: reply.sourceFrameCount?.toDartDouble.round(),
      warnings: WorkerMessages.warnings(reply.warnings.dartify()),
      statistics: WorkerMessages.stringMap(reply.statistics.dartify()),
    );
  }

  /// Asks the worker to stop its job and waits, for at most [patience], until
  /// it has answered. The caller terminates the worker afterwards.
  Future<void> requestCancel({
    Duration patience = const Duration(seconds: 2),
  }) async {
    if (_terminated || _answer.isCompleted) {
      return;
    }
    _worker.postMessage(_CancelMessage(type: 'cancel'));
    try {
      await _answer.future.timeout(patience);
    } on Object {
      // A timeout or the job's own error: either way the worker goes next.
    }
  }

  /// Terminates the worker. Safe to call more than once.
  void terminate() {
    if (_terminated) {
      return;
    }
    _terminated = true;
    _active--;
    _worker.removeEventListener('message', _messages);
    _worker.removeEventListener('error', _errors);
    _worker.terminate();
    if (!_answer.isCompleted) {
      _answer.completeError(
        const NormalizationCancelled(
          'The worker was terminated before it answered.',
          platform: 'web',
        ),
        StackTrace.current,
      );
    }
    // Nobody may be listening any more; that must not become an
    // unhandled error.
    _answer.future.ignore();
  }
}
