import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

/// Decides which decoded frames are encoded when the frame rate is reduced.
///
/// Frames are only ever dropped, and the frames that are kept keep their
/// presentation times. Pure, so that it can be unit tested.
struct FrameSelector {
  /// Keep every n-th frame when greater than one.
  let decimationFactor: Int
  /// Never let two kept frames be closer than this, in seconds.
  let minimumInterval: Double?

  private var index = 0
  private var lastKept: Double?

  /// Half a millisecond of slack for timestamps that were rounded.
  private static let tolerance = 0.0005

  init(decimationFactor: Int64?, frameRateCap: Double?) {
    self.decimationFactor = max(1, Int(decimationFactor ?? 1))
    if let cap = frameRateCap, cap > 0 {
      minimumInterval = 1.0 / cap
    } else {
      minimumInterval = nil
    }
  }

  /// Whether the frame presented at [seconds] is kept.
  mutating func keep(presentationSeconds seconds: Double) -> Bool {
    defer { index += 1 }
    if decimationFactor > 1 && index % decimationFactor != 0 {
      return false
    }
    if let interval = minimumInterval, let last = lastKept,
      seconds - last < interval - FrameSelector.tolerance
    {
      return false
    }
    lastKept = seconds
    return true
  }
}

/// Decodes, scales, rotates, converts to BT.709 and re-encodes one asset with
/// `AVAssetReader` and `AVAssetWriter`.
///
/// This class decides nothing. Every value comes from the job specification
/// (computed in Dart) and from `EncoderSettings` (confirmed by the writer
/// before reading starts).
///
/// Threading: every method and every callback runs on [queue], the job's
/// serial queue. Because of that there are no locks, and a cancellation can
/// never run in the middle of a sample being appended.
final class AssetTranscoder {
  private let spec: PlatformJobSpec
  private let analysis: MediaAnalysis
  private let outputURL: URL
  private let metadata: [AVMetadataItem]
  private let queue: DispatchQueue

  private var reader: AVAssetReader?
  private var writer: AVAssetWriter?
  private var pendingInputs = 0
  private var cancelled = false
  private var completed = false
  private var completion: ((Result<Void, NormalizerError>) -> Void)?
  private var onProgress: ((Double?) -> Void)?
  private var frameSelector: FrameSelector
  private var lastProgressUptime: UInt64 = 0

  /// At most four progress updates per second.
  private static let progressIntervalNanoseconds: UInt64 = 250_000_000

  /// - Parameter metadata: the items to write into the output; empty to
  ///   write none.
  init(
    spec: PlatformJobSpec, analysis: MediaAnalysis, outputURL: URL, metadata: [AVMetadataItem],
    queue: DispatchQueue
  ) {
    self.spec = spec
    self.analysis = analysis
    self.outputURL = outputURL
    self.metadata = metadata
    self.queue = queue
    self.frameSelector = FrameSelector(
      decimationFactor: spec.frameDecimationFactor, frameRateCap: spec.frameRateCap)
  }

  /// Verifies the settings, then starts reading and writing.
  ///
  /// Throws before anything is decoded when the settings are not accepted.
  /// Afterwards [completion] is called exactly once, on the queue, unless
  /// [cancel] is called first.
  func start(
    onProgress: @escaping (Double?) -> Void,
    completion: @escaping (Result<Void, NormalizerError>) -> Void
  ) throws {
    self.onProgress = onProgress
    self.completion = completion

    let reader: AVAssetReader
    do {
      reader = try AVAssetReader(asset: analysis.asset)
    } catch {
      throw ErrorMapper.map(error, stage: .reading, sourceIsHdr: spec.sourceIsHdr)
    }
    // AVAssetWriter refuses to write over an existing file.
    try? FileManager.default.removeItem(at: outputURL)
    let writer: AVAssetWriter
    do {
      writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
    } catch {
      throw ErrorMapper.map(error, stage: .writing)
    }
    // Puts the index (moov) in front of the media data when writing finishes.
    writer.shouldOptimizeForNetworkUse = true
    writer.metadata = metadata

    // ---- video ----
    let video = try EncoderSettings.videoSettings(for: spec)
    try EncoderSettings.require(writer, accepts: video.outputSettings, for: .video, what: "video")

    let videoOutput = AVAssetReaderVideoCompositionOutput(
      videoTracks: [analysis.videoTrack],
      videoSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: NSNumber(
          value: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
      ])
    videoOutput.videoComposition = makeVideoComposition(width: video.width, height: video.height)
    videoOutput.alwaysCopiesSampleData = false
    guard reader.canAdd(videoOutput) else {
      throw NormalizerError(
        ErrorCode.decoderInitFailed, "The video track cannot be read by AVAssetReader.")
    }
    reader.add(videoOutput)

    let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: video.outputSettings)
    videoInput.expectsMediaDataInRealTime = false
    // Upright pixels: the output needs no rotation.
    videoInput.transform = .identity
    guard writer.canAdd(videoInput) else {
      throw NormalizerError(
        ErrorCode.encoderConfigurationUnsupported,
        "AVAssetWriter does not accept the video input for an MP4 file.")
    }
    writer.add(videoInput)

    // ---- audio ----
    var audioOutput: AVAssetReaderOutput?
    var audioInput: AVAssetWriterInput?
    if spec.audioMode != PlatformAudioMode.none, let audioTrack = analysis.audioTrack {
      if spec.audioMode == PlatformAudioMode.passthrough {
        // Compressed samples in, compressed samples out: nil settings on both
        // sides. An MP4 writer needs the format as a hint in that case.
        let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        audioOutput = output
        audioInput = AVAssetWriterInput(
          mediaType: .audio, outputSettings: nil, sourceFormatHint: analysis.audioFormat)
      } else {
        let settings = try EncoderSettings.audioSettings(for: spec)
        try EncoderSettings.require(writer, accepts: settings, for: .audio, what: "audio")
        // The mix output resamples and mixes down to the output layout.
        let output = AVAssetReaderAudioMixOutput(
          audioTracks: [audioTrack],
          audioSettings: EncoderSettings.pcmSettings(
            sampleRate: spec.audioSampleRate ?? 48_000, channels: spec.audioChannels ?? 2))
        output.alwaysCopiesSampleData = false
        audioOutput = output
        audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
      }
      if let output = audioOutput, let input = audioInput {
        guard reader.canAdd(output) else {
          throw NormalizerError(
            ErrorCode.audioProcessingFailed, "The audio track cannot be read by AVAssetReader.")
        }
        reader.add(output)
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else {
          throw NormalizerError(
            ErrorCode.audioProcessingFailed,
            "AVAssetWriter does not accept the audio input for an MP4 file.")
        }
        writer.add(input)
      }
    }

    // ---- start ----
    guard reader.startReading() else {
      throw ErrorMapper.map(reader.error, stage: .reading, sourceIsHdr: spec.sourceIsHdr)
    }
    guard writer.startWriting() else {
      reader.cancelReading()
      throw ErrorMapper.map(writer.error, stage: .writing)
    }
    writer.startSession(atSourceTime: .zero)
    self.reader = reader
    self.writer = writer

    pendingInputs = (audioInput == nil) ? 1 : 2
    pump(from: videoOutput, into: videoInput, isVideo: true)
    if let output = audioOutput, let input = audioInput {
      pump(from: output, into: input, isVideo: false)
    }
  }

  /// Stops reading and writing. Nothing is reported afterwards; the caller
  /// deletes the partial file.
  func cancel() {
    if completed || cancelled {
      return
    }
    cancelled = true
    completion = nil
    onProgress = nil
    reader?.cancelReading()
    writer?.cancelWriting()
  }

  // MARK: - Pumping samples

  private func pump(from output: AVAssetReaderOutput, into input: AVAssetWriterInput, isVideo: Bool)
  {
    var finished = false
    input.requestMediaDataWhenReady(on: queue) { [weak self] in
      guard let self = self, !finished else { return }
      while input.isReadyForMoreMediaData {
        if self.cancelled || self.completed {
          // Reading and writing were stopped; nothing is left to do here.
          finished = true
          return
        }
        guard let sample = output.copyNextSampleBuffer() else {
          // The end of the track, or a read error; inputFinished() tells.
          finished = true
          input.markAsFinished()
          self.inputFinished()
          return
        }
        let seconds = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
        if isVideo && !self.frameSelector.keep(presentationSeconds: seconds) {
          continue
        }
        if !input.append(sample) {
          // A failed writer asks for no more data, so the other input's
          // block may never run again: end the whole transcode here instead
          // of waiting for it.
          finished = true
          self.abort(
            ErrorMapper.map(
              self.writer?.error, stage: .writing, sourceIsHdr: self.spec.sourceIsHdr))
          return
        }
        if isVideo {
          self.reportProgress(seconds)
        }
      }
    }
  }

  private func reportProgress(_ seconds: Double) {
    let now = DispatchTime.now().uptimeNanoseconds
    if now - lastProgressUptime < AssetTranscoder.progressIntervalNanoseconds {
      return
    }
    lastProgressUptime = now
    let total = CMTimeGetSeconds(analysis.duration)
    guard seconds.isFinite, total.isFinite, total > 0 else {
      // Without a duration there is nothing to divide by: report the stage
      // without a fraction instead of inventing one.
      onProgress?(nil)
      return
    }
    onProgress?(min(1.0, max(0.0, seconds / total)))
  }

  /// Stops everything and reports [error].
  private func abort(_ error: NormalizerError) {
    if completed || cancelled {
      return
    }
    reader?.cancelReading()
    writer?.cancelWriting()
    complete(.failure(error))
  }

  private func inputFinished() {
    pendingInputs -= 1
    if cancelled || completed {
      return
    }
    guard let reader = reader, let writer = writer else {
      return
    }
    if reader.status == .failed {
      // One output ran dry because reading failed. The other one would
      // notice at its next sample; there is no reason to wait for that.
      abort(ErrorMapper.map(reader.error, stage: .reading, sourceIsHdr: spec.sourceIsHdr))
      return
    }
    if pendingInputs > 0 {
      return
    }
    writer.finishWriting { [weak self] in
      guard let self = self else { return }
      self.queue.async {
        if self.cancelled {
          return
        }
        if writer.status == .completed {
          self.complete(.success(()))
        } else {
          self.complete(.failure(ErrorMapper.map(writer.error, stage: .writing)))
        }
      }
    }
  }

  private func complete(_ result: Result<Void, NormalizerError>) {
    if completed || cancelled {
      return
    }
    completed = true
    let callback = completion
    completion = nil
    onProgress = nil
    callback?(result)
  }

  // MARK: - Video composition

  /// A composition that renders upright frames of the output size in BT.709.
  ///
  /// Its colour properties are what converts HDR sources to SDR: the
  /// composition renders into the colour space it is given.
  private func makeVideoComposition(width: Int, height: Int) -> AVMutableVideoComposition {
    let composition = AVMutableVideoComposition()
    let renderSize = CGSize(width: width, height: height)
    composition.renderSize = renderSize
    // Frame times are taken from the source track, so every source frame is
    // rendered once at its own time, also for variable frame rates. The frame
    // duration is still required to be valid.
    composition.sourceTrackIDForFrameTiming = analysis.videoTrack.trackID
    composition.frameDuration = AssetTranscoder.frameDuration(
      minFrameDuration: analysis.minFrameDuration, sourceFrameRate: spec.sourceFrameRate)
    composition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
    composition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
    composition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2

    let instruction = AVMutableVideoCompositionInstruction()
    instruction.timeRange = CMTimeRangeGetUnion(
      CMTimeRange(start: .zero, duration: analysis.duration), otherRange: analysis.videoTimeRange)
    let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: analysis.videoTrack)
    layer.setTransform(
      AssetTranscoder.uprightTransform(
        naturalSize: analysis.naturalSize, preferredTransform: analysis.preferredTransform,
        renderSize: renderSize),
      at: .zero)
    instruction.layerInstructions = [layer]
    composition.instructions = [instruction]
    return composition
  }

  // MARK: - Pure helpers (unit tested)

  /// The transform that shows the track upright and scaled to [renderSize]:
  /// the track's own transform, moved so that the rotated picture starts at
  /// the origin, then scaled.
  ///
  /// The output size has the source's aspect ratio to within the rounding to
  /// even numbers, so scaling each axis by its own factor distorts by a
  /// fraction of a pixel at most; fitting would leave a one-pixel bar.
  static func uprightTransform(
    naturalSize: CGSize, preferredTransform: CGAffineTransform, renderSize: CGSize
  ) -> CGAffineTransform {
    let rotated = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
    guard rotated.width > 0, rotated.height > 0 else {
      return preferredTransform
    }
    return
      preferredTransform
      .concatenating(CGAffineTransform(translationX: -rotated.minX, y: -rotated.minY))
      .concatenating(
        CGAffineTransform(
          scaleX: renderSize.width / rotated.width, y: renderSize.height / rotated.height))
  }

  /// A valid frame duration for the composition: the source's shortest frame
  /// duration, else one over its frame rate, else a thirtieth of a second.
  static func frameDuration(minFrameDuration: CMTime, sourceFrameRate: Double?) -> CMTime {
    if minFrameDuration.isNumeric && CMTimeGetSeconds(minFrameDuration) > 0 {
      return minFrameDuration
    }
    if let rate = sourceFrameRate, rate > 0 {
      return CMTime(value: 1000, timescale: CMTimeScale((rate * 1000).rounded()))
    }
    return CMTime(value: 1, timescale: 30)
  }
}
