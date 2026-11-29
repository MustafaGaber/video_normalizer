import Foundation

/// Reopens a finished output with the platform's own readers and compares it
/// with what was asked for.
///
/// Validation is never skipped. A job reports success only after this has
/// confirmed that the file is a readable, fast-start MP4 whose streams match
/// the resolved settings. Every difference is collected, so a failure names
/// all mismatching fields at once.
///
/// The checks and their tolerances are those of the Android
/// `OutputValidator`. Two of its cases do not exist here: the writer always
/// produces upright pixels (there is no rotation-metadata fallback), and
/// there is no pass-through of HDR as SDR.
enum OutputValidator {
  static let minDurationToleranceUs: Int64 = 40_000
  static let frameRateTolerance = 0.02

  /// Validates [output] and returns what was read from it.
  ///
  /// - Parameters:
  ///   - video: the settings the writer accepted, or nil for a remux.
  ///   - sourceFrameCount: the number of video frames in the source, when the
  ///     container index provided it.
  /// - Throws: `output_validation_failed` with the mismatches in its details.
  static func validate(
    output: URL, spec: PlatformJobSpec, sourceInfo: PlatformVideoInfo,
    video: VerifiedVideoSettings?, sourceFrameCount: Int64?
  ) async throws -> PlatformVideoInfo {
    let path = output.path
    let size =
      ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value
      ?? 0
    if size <= 0 {
      throw failure(["file": mismatch(expected: "a non-empty file", actual: "missing or empty")])
    }

    let analysis: MediaAnalysis
    do {
      let input = PlatformInput(kind: .filePath, value: path)
      analysis = try await MediaAnalyzer().analyze(try InputSource.from(input))
    } catch let error as NormalizerError {
      throw failure(
        ["readable": mismatch(expected: "true", actual: "\(error.code): \(error.message)")],
        underlying: error)
    }
    let info = analysis.info
    let mismatches = compare(
      info: info, outputFrameCount: analysis.videoFrameCount, spec: spec, sourceInfo: sourceInfo,
      video: video, sourceFrameCount: sourceFrameCount)
    if !mismatches.isEmpty {
      throw failure(mismatches)
    }
    return info
  }

  /// The comparison itself, free of I/O so that it can be unit tested.
  /// Returns every field that differs, in a stable order.
  static func compare(
    info: PlatformVideoInfo, outputFrameCount: Int64?, spec: PlatformJobSpec,
    sourceInfo: PlatformVideoInfo, video: VerifiedVideoSettings?, sourceFrameCount: Int64?
  ) -> [(field: String, expected: String, actual: String)] {
    var mismatches = [(field: String, expected: String, actual: String)]()

    func expect<T: Equatable>(_ field: String, _ expected: T?, _ actual: T?) {
      if expected != actual {
        mismatches.append((field, text(expected), text(actual)))
      }
    }
    func require(_ field: String, _ expected: String, _ actual: Any?, _ matches: Bool) {
      if !matches {
        mismatches.append((field, expected, text(actual)))
      }
    }

    // ---- container ----
    expect("container", "mp4", info.container)
    expect("isFastStart", true, info.isFastStart)
    expect("videoTrackCount", 1, info.videoTrackCount)
    expect("otherTrackCount", 0, info.otherTrackCount)

    // ---- video ----
    expect("videoCodec", "h264", info.videoCodec)
    let sideways = (info.rotationDegrees ?? 0) % 180 != 0
    let displayWidth = sideways ? info.height : info.width
    let displayHeight = sideways ? info.width : info.height

    if let video = video {
      // Constrained Baseline is a subset of Baseline, so it satisfies it.
      let profileMatches =
        info.videoProfile == video.profileToken
        || (video.profileToken == "baseline" && info.videoProfile == "constrained_baseline")
      require("videoProfile", video.profileToken, info.videoProfile, profileMatches)

      // The stream may declare a lower level than requested, never a higher one.
      let level = info.videoLevel
      require(
        "videoLevel", "<= \(video.levelTimesTen)", level,
        level != nil && level! <= Int64(video.levelTimesTen))

      expect("displayWidth", Int64(video.width), displayWidth)
      expect("displayHeight", Int64(video.height), displayHeight)
      // Upright pixels: no rotation metadata is needed or expected.
      expect("rotationDegrees", 0, info.rotationDegrees)
      expect("bitDepth", 8, info.bitDepth)
      expect("hdrFormat", "sdr", info.hdrFormat)

      let average = info.averageFrameRate
      let factor = Int64(max(1, spec.frameDecimationFactor ?? 1))
      if let cap = spec.frameRateCap {
        // Dropping by timestamp: the result is bounded, not predictable.
        require(
          "averageFrameRate", "<= \(cap)", average,
          average != nil && average! <= cap * (1 + frameRateTolerance))
      } else if let sourceFrames = sourceFrameCount {
        let expectedFrames = factor > 1 ? (sourceFrames + factor - 1) / factor : sourceFrames
        checkFrameCount(expectedFrames, outputFrameCount, &mismatches)
      } else if let expectedRate = spec.expectedFrameRate {
        require(
          "averageFrameRate", "\(expectedRate)", average,
          average != nil
            && abs(average! - expectedRate) <= max(0.5, expectedRate * frameRateTolerance))
      }
    } else {
      // Remux: the streams must be exactly the source's.
      expect("videoProfile", sourceInfo.videoProfile, info.videoProfile)
      expect("videoLevel", sourceInfo.videoLevel, info.videoLevel)
      let sourceSideways = (sourceInfo.rotationDegrees ?? 0) % 180 != 0
      expect("displayWidth", sourceSideways ? sourceInfo.height : sourceInfo.width, displayWidth)
      expect("displayHeight", sourceSideways ? sourceInfo.width : sourceInfo.height, displayHeight)
      if let sourceFrames = sourceFrameCount {
        checkFrameCount(sourceFrames, outputFrameCount, &mismatches)
      }
    }

    // ---- audio ----
    switch spec.audioMode {
    case .none:
      expect("hasAudio", false, info.hasAudio)
      expect("audioTrackCount", 0, info.audioTrackCount)
    case .passthrough:
      expect("hasAudio", true, info.hasAudio)
      expect("audioTrackCount", 1, info.audioTrackCount)
      expect("audioCodec", sourceInfo.audioCodec, info.audioCodec)
      expect("audioProfile", sourceInfo.audioProfile, info.audioProfile)
      expect("audioSampleRate", sourceInfo.audioSampleRate, info.audioSampleRate)
      expect("audioChannels", sourceInfo.audioChannels, info.audioChannels)
    case .encode:
      expect("hasAudio", true, info.hasAudio)
      expect("audioTrackCount", 1, info.audioTrackCount)
      expect("audioCodec", "aac", info.audioCodec)
      expect("audioProfile", "lc", info.audioProfile)
      expect("audioSampleRate", spec.audioSampleRate, info.audioSampleRate)
      expect("audioChannels", spec.audioChannels, info.audioChannels)
    }

    // ---- duration ----
    if let sourceDuration = sourceInfo.durationUs, let outputDuration = info.durationUs {
      let rate = spec.expectedFrameRate ?? info.averageFrameRate ?? info.frameRate
      let frameUs: Int64 = (rate != nil && rate! > 0) ? Int64(1_000_000.0 / rate!) : 0
      let tolerance = max(minDurationToleranceUs, frameUs)
      require(
        "durationUs", "\(sourceDuration) +/- \(tolerance)", outputDuration,
        abs(outputDuration - sourceDuration) <= tolerance)
    }

    // ---- metadata ----
    if spec.stripLocationMetadata {
      expect("hasLocationMetadata", false, info.hasLocationMetadata)
      expect("hasDeviceMetadata", false, info.hasDeviceMetadata)
    }
    return mismatches
  }

  private static func checkFrameCount(
    _ expectedFrames: Int64, _ actualFrames: Int64?,
    _ mismatches: inout [(field: String, expected: String, actual: String)]
  ) {
    guard let actual = actualFrames else { return }
    // The first or last frame may be dropped or repeated at the edges.
    let tolerance = max(2, expectedFrames / 100)
    if abs(actual - expectedFrames) > tolerance {
      mismatches.append(("frameCount", "\(expectedFrames)", "\(actual)"))
    }
  }

  private static func text(_ value: Any?) -> String {
    guard let value = value else { return "null" }
    return "\(value)"
  }

  private static func mismatch(expected: String, actual: String) -> (
    field: String, expected: String, actual: String
  ) {
    return ("", expected, actual)
  }

  private static func failure(
    _ named: [String: (field: String, expected: String, actual: String)],
    underlying: Error? = nil
  ) -> NormalizerError {
    return failure(
      named.map { (field: $0.key, expected: $0.value.expected, actual: $0.value.actual) },
      underlying: underlying)
  }

  private static func failure(
    _ mismatches: [(field: String, expected: String, actual: String)], underlying: Error? = nil
  ) -> NormalizerError {
    var details = [String: any Sendable]()
    for item in mismatches {
      details[item.field] = ["expected": item.expected, "actual": item.actual]
    }
    let summary = mismatches.map { "\($0.field) expected \($0.expected), was \($0.actual)" }
      .joined(separator: "; ")
    return NormalizerError(
      ErrorCode.outputValidationFailed,
      "The output does not match the resolved settings: \(summary)",
      details: ["mismatches": details], underlying: underlying)
  }
}
