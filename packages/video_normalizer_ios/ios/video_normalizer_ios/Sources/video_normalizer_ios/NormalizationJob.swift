import AVFoundation
import Foundation

/// One job: pre-checks, the transcode or remux, validation, and clean-up.
///
/// Life cycle, the same as on Android:
///
/// ```
/// QUEUED --start--> RUNNING --export done--> FINISHING --validated--> DONE (success)
///    |                 |                         |
///    +---- cancel -----+-------- cancel ---------+-----------------> DONE (cancelled)
///                      +-------- error ----------+-----------------> DONE (failed)
/// ```
///
/// Threading: every method runs on [queue], a serial queue that belongs to
/// this job and that the reader and writer callbacks use as well. Because of
/// that the state needs no locks. The two asynchronous steps (analysis and
/// validation) run in a task and come back to the queue with their result;
/// a result that arrives after the job is done is ignored. The outcome is
/// delivered exactly once.
final class NormalizationJob {
  private enum State {
    case queued
    case running
    case finishing
    case done
  }

  let spec: PlatformJobSpec
  /// The serial queue this job lives on.
  let queue: DispatchQueue

  private let onFinished: (NormalizationJob, _ wasStarted: Bool) -> Void
  private let deliver: (Result<PlatformJobResult, NormalizerError>) -> Void

  private var state = State.queued
  private var cancelRequested = false
  private var cancelCallbacks = [() -> Void]()

  private var access: SecurityScopedAccess?
  private var analysis: MediaAnalysis?
  private var output: OutputFiles?
  private var video: VerifiedVideoSettings?
  private var transcoder: AssetTranscoder?
  private var remuxer: PassthroughRemuxer?
  private var warnings = [PlatformWarning]()
  private var startedAt = DispatchTime.now()

  var requestId: String { return spec.requestId }

  /// The paths this job writes, for protection against clean-up. This is the
  /// one piece of the job that other threads read, hence the lock.
  var protectedPaths: [String] {
    pathsLock.lock()
    defer { pathsLock.unlock() }
    return paths
  }

  private let pathsLock = NSLock()
  private var paths = [String]()

  init(
    spec: PlatformJobSpec,
    onFinished: @escaping (NormalizationJob, _ wasStarted: Bool) -> Void,
    deliver: @escaping (Result<PlatformJobResult, NormalizerError>) -> Void
  ) {
    self.spec = spec
    self.queue = DispatchQueue(label: "video_normalizer.job.\(spec.requestId)")
    self.onFinished = onFinished
    self.deliver = deliver
  }

  /// Runs the pre-checks and starts the export. Call on [queue].
  func start() {
    guard state == .queued else { return }
    state = .running
    startedAt = DispatchTime.now()
    ProgressEmitter.emit(requestId: requestId, stage: ProgressEmitter.Stage.preparing)

    let source: InputSource
    do {
      source = try InputSource.from(spec.input)
    } catch {
      fail(error, stage: .analysis)
      return
    }
    access = source.access()
    let keepMetadata = !spec.stripLocationMetadata && spec.action == .transcode

    Task {
      do {
        let analysis = try await MediaAnalyzer().analyze(source)
        // With MetadataPolicy.preserve a transcode carries the source's
        // metadata over; a remux does so by itself.
        let metadata: [AVMetadataItem] =
          keepMetadata ? ((try? await analysis.asset.load(.metadata)) ?? []) : []
        self.queue.async { self.analysisFinished(source, analysis, metadata) }
      } catch {
        self.queue.async { self.fail(error, stage: .analysis) }
      }
    }
  }

  private func analysisFinished(
    _ source: InputSource, _ analysis: MediaAnalysis, _ metadata: [AVMetadataItem]
  ) {
    guard state == .running else { return }
    self.analysis = analysis
    do {
      let target = try TempFileManager.outputFor(
        requestId: requestId, destination: spec.destinationPath, source: source)
      output = target
      pathsLock.lock()
      paths = [target.partial.path, target.final.path]
      pathsLock.unlock()
      // A leftover from a run that was killed.
      try? FileManager.default.removeItem(at: target.partial)
      try requireStorage(target, analysis.info)

      let stage: String
      if spec.action == .transcode {
        // Everything is confirmed with the writer before a frame is decoded;
        // AssetTranscoder.start throws if it is not.
        stage = ProgressEmitter.Stage.transcoding
        video = try EncoderSettings.videoSettings(for: spec)
        let transcoder = AssetTranscoder(
          spec: spec, analysis: analysis, outputURL: target.partial, metadata: metadata,
          queue: queue)
        self.transcoder = transcoder
        try transcoder.start(
          onProgress: { [weak self] fraction in self?.progress(stage, fraction) },
          completion: { [weak self] result in self?.exportFinished(result) })
      } else {
        stage = ProgressEmitter.Stage.remuxing
        let remuxer = PassthroughRemuxer(
          asset: analysis.asset, outputURL: target.partial,
          stripLocationMetadata: spec.stripLocationMetadata, queue: queue)
        self.remuxer = remuxer
        try remuxer.start(
          onProgress: { [weak self] fraction in self?.progress(stage, fraction) },
          completion: { [weak self] result in self?.exportFinished(result) })
      }
      ProgressEmitter.emit(requestId: requestId, stage: stage, fraction: nil)
    } catch {
      fail(error, stage: spec.action == .transcode ? .writing : .remuxing)
    }
  }

  private func progress(_ stage: String, _ fraction: Double?) {
    guard state == .running else { return }
    ProgressEmitter.emit(requestId: requestId, stage: stage, fraction: fraction)
  }

  /// Cancels the job. [done] runs on the queue once the export has stopped,
  /// the partial output is deleted and the result was delivered.
  ///
  /// - Parameter wasQueued: whether the job was still waiting in the queue.
  func cancel(wasQueued: Bool, done: @escaping () -> Void) {
    if state == .done {
      done()
      return
    }
    cancelRequested = true
    cancelCallbacks.append(done)
    if wasQueued || state == .queued {
      // A job that the scheduler had already taken off the queue holds a
      // running slot even if its start() has not run yet.
      finish(.failure(NormalizerError.cancelled(requestId: requestId)), wasStarted: !wasQueued)
      return
    }
    stopExport()
    deletePartial()
    finish(.failure(NormalizerError.cancelled(requestId: requestId)), wasStarted: true)
  }

  private func exportFinished(_ result: Result<Void, NormalizerError>) {
    guard state == .running else { return }
    transcoder = nil
    remuxer = nil
    switch result {
    case .failure(let error):
      fail(error, stage: .writing)
    case .success:
      state = .finishing
      guard let target = output, let analysis = analysis else {
        fail(
          ErrorMapper.internalError("The export completed without an output target."),
          stage: .finalizing)
        return
      }
      // The writer has already placed the index at the front; there is no
      // separate finalizing work on iOS.
      ProgressEmitter.emit(requestId: requestId, stage: ProgressEmitter.Stage.finalizing)
      ProgressEmitter.emit(requestId: requestId, stage: ProgressEmitter.Stage.validating)
      let spec = self.spec
      let video = self.video
      Task {
        do {
          let info = try await OutputValidator.validate(
            output: target.partial, spec: spec, sourceInfo: analysis.info, video: video,
            sourceFrameCount: analysis.videoFrameCount)
          self.queue.async { self.validated(target, info) }
        } catch {
          self.queue.async { self.fail(error, stage: .finalizing) }
        }
      }
    }
  }

  /// Gives the validated file its final name and delivers the result.
  private func validated(_ target: OutputFiles, _ info: PlatformVideoInfo) {
    guard state == .finishing else { return }
    let manager = FileManager.default
    do {
      if manager.fileExists(atPath: target.final.path) {
        try manager.removeItem(at: target.final)
      }
      try manager.moveItem(at: target.partial, to: target.final)
    } catch {
      fail(
        NormalizerError(
          ErrorCode.muxingFailed,
          "The output cannot be moved to its final name: \(target.final.path) "
            + "(\(error.localizedDescription))",
          details: ["destination": target.final.path], underlying: error),
        stage: .finalizing)
      return
    }
    let size =
      ((try? manager.attributesOfItem(atPath: target.final.path))?[.size] as? NSNumber)?.int64Value
      ?? 0
    var outputInfo = info
    outputInfo.fileSizeBytes = size
    let elapsed = DispatchTime.now().uptimeNanoseconds - startedAt.uptimeNanoseconds
    finish(
      .success(
        PlatformJobResult(
          outputPath: target.final.path,
          outputSizeBytes: size,
          outputInfo: outputInfo,
          warnings: warnings,
          processingTimeMs: Int64(elapsed / 1_000_000),
          videoEncoderName: nil,
          audioEncoderName: nil)),
      wasStarted: true)
  }

  private func fail(_ error: Error, stage: ErrorMapper.Stage) {
    if state == .done {
      return
    }
    stopExport()
    deletePartial()
    let mapped: NormalizerError
    if cancelRequested {
      mapped = NormalizerError.cancelled(requestId: requestId)
    } else {
      mapped = ErrorMapper.map(error, stage: stage, sourceIsHdr: spec.sourceIsHdr)
    }
    finish(.failure(mapped), wasStarted: true)
  }

  private func finish(_ result: Result<PlatformJobResult, NormalizerError>, wasStarted: Bool) {
    if state == .done {
      return
    }
    state = .done
    transcoder = nil
    remuxer = nil
    analysis = nil
    access?.stop()
    access = nil
    onFinished(self, wasStarted)
    deliver(result)
    let callbacks = cancelCallbacks
    cancelCallbacks.removeAll()
    callbacks.forEach { $0() }
  }

  /// Stops reading and writing; AVFoundation has released its codecs when
  /// this returns.
  private func stopExport() {
    transcoder?.cancel()
    transcoder = nil
    remuxer?.cancel()
    remuxer = nil
  }

  private func deletePartial() {
    if let partial = output?.partial {
      try? FileManager.default.removeItem(at: partial)
    }
  }

  /// Requires 1.5 times the estimated output size to be free on the
  /// destination volume.
  private func requireStorage(_ target: OutputFiles, _ sourceInfo: PlatformVideoInfo) throws {
    guard let estimate = spec.estimatedOutputBytes ?? sourceInfo.fileSizeBytes else { return }
    guard let available = TempFileManager.availableBytes(at: target.partial) else { return }
    let required = Int64((Double(estimate) * NormalizationJob.storageSafetyFactor).rounded(.up))
    if available < required {
      throw NormalizerError(
        ErrorCode.insufficientStorage,
        "Not enough free storage: \(required) bytes are required "
          + "(1.5 times the estimated output of \(estimate) bytes), \(available) are available.",
        details: [
          "requiredBytes": required,
          "availableBytes": available,
          "estimatedOutputBytes": estimate,
        ])
    }
  }

  private static let storageSafetyFactor = 1.5
}
