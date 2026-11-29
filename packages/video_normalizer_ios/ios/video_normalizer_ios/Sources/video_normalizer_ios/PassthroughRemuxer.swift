import AVFoundation
import Foundation

/// Rewrites the container of a source whose streams are already compliant:
/// every sample is copied unchanged into a new fast-start MP4, and metadata
/// that identifies the user is left out when asked.
///
/// Built on `AVAssetExportSession` with the pass-through preset, which never
/// decodes or encodes.
///
/// Threading: as `AssetTranscoder`, everything runs on [queue].
final class PassthroughRemuxer {
  private let asset: AVURLAsset
  private let outputURL: URL
  private let stripLocationMetadata: Bool
  private let queue: DispatchQueue

  private var session: AVAssetExportSession?
  private var timer: DispatchSourceTimer?
  private var cancelled = false
  private var completed = false
  private var completion: ((Result<Void, NormalizerError>) -> Void)?
  private var onProgress: ((Double?) -> Void)?

  init(asset: AVURLAsset, outputURL: URL, stripLocationMetadata: Bool, queue: DispatchQueue) {
    self.asset = asset
    self.outputURL = outputURL
    self.stripLocationMetadata = stripLocationMetadata
    self.queue = queue
  }

  /// Starts the export. [completion] is called exactly once, on the queue,
  /// unless [cancel] is called first.
  func start(
    onProgress: @escaping (Double?) -> Void,
    completion: @escaping (Result<Void, NormalizerError>) -> Void
  ) throws {
    self.onProgress = onProgress
    self.completion = completion

    guard
      let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough)
    else {
      throw NormalizerError(
        ErrorCode.muxingFailed, "AVFoundation offers no pass-through export for this asset.")
    }
    self.session = session
    // AVAssetExportSession refuses to write over an existing file.
    try? FileManager.default.removeItem(at: outputURL)

    session.determineCompatibleFileTypes { [weak self] types in
      guard let self = self else { return }
      self.queue.async {
        self.export(session, compatibleTypes: types)
      }
    }
  }

  private func export(_ session: AVAssetExportSession, compatibleTypes: [AVFileType]) {
    if cancelled || completed {
      return
    }
    guard compatibleTypes.contains(.mp4) else {
      complete(
        .failure(
          NormalizerError(
            ErrorCode.unsupportedContainer,
            "The streams of this file cannot be copied into an MP4 container without re-encoding.",
            details: ["compatibleFileTypes": compatibleTypes.map { $0.rawValue }])))
      return
    }
    session.outputURL = outputURL
    session.outputFileType = .mp4
    // Puts the index (moov) in front of the media data.
    session.shouldOptimizeForNetworkUse = true
    if stripLocationMetadata {
      // Leaves out what identifies the user: location, and with it the
      // device entries. The validator checks the result.
      session.metadataItemFilter = AVMetadataItemFilter.forSharing()
    }

    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250))
    timer.setEventHandler { [weak self] in
      guard let self = self, !self.cancelled, !self.completed else { return }
      // The session's own progress; nothing is estimated.
      self.onProgress?(Double(min(1.0, max(0.0, session.progress))))
    }
    timer.resume()
    self.timer = timer

    session.exportAsynchronously { [weak self] in
      guard let self = self else { return }
      self.queue.async {
        self.stopTimer()
        if self.cancelled {
          return
        }
        switch session.status {
        case .completed:
          self.complete(.success(()))
        default:
          self.complete(.failure(ErrorMapper.map(session.error, stage: .remuxing)))
        }
      }
    }
  }

  /// Stops the export. Nothing is reported afterwards; the caller deletes the
  /// partial file.
  func cancel() {
    if completed || cancelled {
      return
    }
    cancelled = true
    completion = nil
    onProgress = nil
    stopTimer()
    session?.cancelExport()
  }

  private func stopTimer() {
    timer?.cancel()
    timer = nil
  }

  private func complete(_ result: Result<Void, NormalizerError>) {
    if completed || cancelled {
      return
    }
    completed = true
    stopTimer()
    let callback = completion
    completion = nil
    onProgress = nil
    callback?(result)
  }
}
