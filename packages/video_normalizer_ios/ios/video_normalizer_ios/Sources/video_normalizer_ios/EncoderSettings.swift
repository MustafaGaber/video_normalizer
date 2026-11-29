import AVFoundation
import Foundation

/// Video settings that the asset writer has accepted.
struct VerifiedVideoSettings {
  /// Upright output dimensions.
  let width: Int
  let height: Int
  let profileToken: String
  let levelTimesTen: Int
  let bitrate: Int
  /// The dictionary handed to `AVAssetWriterInput`.
  let outputSettings: [String: Any]
}

/// Builds the asset writer's output settings from a resolved job and
/// confirms them before any decoding starts.
///
/// Nothing is substituted. A combination the writer does not accept raises
/// `encoder_configuration_unsupported`; unlike on Android there is no "next
/// lower level" to fall back to, because AVFoundation either accepts a
/// profile-level string or it does not.
enum EncoderSettings {
  /// Levels for which VideoToolbox defines a profile-level string.
  static let supportedLevels: Set<Int> = [30, 31, 32, 40, 41, 42, 50, 51, 52]

  /// The value of `AVVideoProfileLevelKey` for a profile token (`baseline`,
  /// `main`, `high`) and a level times ten, or nil when there is none.
  ///
  /// These are the strings behind VideoToolbox's `kVTProfileLevel_H264_*`
  /// constants and AVFoundation's `AVVideoProfileLevelH264*` ones, for
  /// example `H264_Main_3_1`.
  static func profileLevel(profile: String, levelTimesTen: Int) -> String? {
    let name: String
    switch profile {
    case "baseline": name = "Baseline"
    case "main": name = "Main"
    case "high": name = "High"
    default: return nil
    }
    guard supportedLevels.contains(levelTimesTen) else { return nil }
    return "H264_\(name)_\(levelTimesTen / 10)_\(levelTimesTen % 10)"
  }

  /// The video output settings for [spec].
  static func videoSettings(for spec: PlatformJobSpec) throws -> VerifiedVideoSettings {
    guard let width = spec.width, let height = spec.height, let bitrate = spec.videoBitrate,
      let profile = spec.h264Profile, let level = spec.h264Level
    else {
      throw unsupported(
        "The job specification is incomplete: dimensions, bitrate, profile and level are required.")
    }
    guard
      let levelString = EncoderSettings.profileLevel(profile: profile, levelTimesTen: Int(level))
    else {
      throw unsupported(
        "H.264 \(profile) at level \(formatLevel(Int(level))) cannot be requested from AVFoundation.",
        details: ["profile": profile, "level": level])
    }
    let frameRate = spec.expectedFrameRate ?? spec.frameRateCap ?? spec.sourceFrameRate ?? 30.0
    let keyframeSeconds = spec.keyframeIntervalSeconds ?? 2.0

    var compression: [String: Any] = [
      AVVideoAverageBitRateKey: NSNumber(value: bitrate),
      AVVideoProfileLevelKey: levelString,
      AVVideoMaxKeyFrameIntervalDurationKey: NSNumber(value: keyframeSeconds),
      AVVideoMaxKeyFrameIntervalKey: NSNumber(value: max(1, Int((frameRate * keyframeSeconds).rounded()))),
      // A hint for rate control; it does not set the frame rate.
      AVVideoExpectedSourceFrameRateKey: NSNumber(value: Int(frameRate.rounded())),
    ]
    if let maxBFrames = spec.maxBFrames, maxBFrames == 0 {
      compression[AVVideoAllowFrameReorderingKey] = false
    }
    if profile != "baseline" {
      compression[AVVideoH264EntropyModeKey] = AVVideoH264EntropyModeCABAC
    }
    let settings: [String: Any] = [
      AVVideoCodecKey: AVVideoCodecType.h264,
      AVVideoWidthKey: NSNumber(value: width),
      AVVideoHeightKey: NSNumber(value: height),
      // The reader hands over upright frames of exactly this size.
      AVVideoScalingModeKey: AVVideoScalingModeResize,
      // Tagging the output as BT.709 is one half of the HDR to SDR
      // conversion; the video composition's colour properties are the other.
      AVVideoColorPropertiesKey: [
        AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
      ],
      AVVideoCompressionPropertiesKey: compression,
    ]
    return VerifiedVideoSettings(
      width: Int(width), height: Int(height), profileToken: profile, levelTimesTen: Int(level),
      bitrate: Int(bitrate), outputSettings: settings)
  }

  /// The AAC-LC output settings for [spec].
  static func audioSettings(for spec: PlatformJobSpec) throws -> [String: Any] {
    guard let sampleRate = spec.audioSampleRate, let channels = spec.audioChannels,
      let bitrate = spec.audioBitrate
    else {
      throw unsupported(
        "The job specification is incomplete: audio sample rate, channels and bitrate are required.")
    }
    return [
      AVFormatIDKey: NSNumber(value: kAudioFormatMPEG4AAC),
      AVSampleRateKey: NSNumber(value: sampleRate),
      AVNumberOfChannelsKey: NSNumber(value: channels),
      AVEncoderBitRateKey: NSNumber(value: bitrate),
    ]
  }

  /// The uncompressed format the reader mixes and resamples the source audio
  /// to before it is encoded.
  static func pcmSettings(sampleRate: Int64, channels: Int64) -> [String: Any] {
    return [
      AVFormatIDKey: NSNumber(value: kAudioFormatLinearPCM),
      AVSampleRateKey: NSNumber(value: sampleRate),
      AVNumberOfChannelsKey: NSNumber(value: channels),
      AVLinearPCMBitDepthKey: NSNumber(value: 16),
      AVLinearPCMIsFloatKey: false,
      AVLinearPCMIsBigEndianKey: false,
      AVLinearPCMIsNonInterleaved: false,
    ]
  }

  /// Confirms [settings] with the writer that is going to use them.
  static func require(
    _ writer: AVAssetWriter, accepts settings: [String: Any], for mediaType: AVMediaType,
    what: String
  ) throws {
    if !writer.canApply(outputSettings: settings, forMediaType: mediaType) {
      throw unsupported(
        "AVAssetWriter does not accept the \(what) settings for an MP4 file: \(describe(settings))",
        details: ["settings": describe(settings)])
    }
  }

  static func formatLevel(_ levelTimesTen: Int) -> String {
    return levelTimesTen % 10 == 0
      ? "\(levelTimesTen / 10)" : "\(levelTimesTen / 10).\(levelTimesTen % 10)"
  }

  private static func describe(_ settings: [String: Any]) -> String {
    return settings.keys.sorted().map { "\($0)=\(settings[$0] ?? "nil")" }.joined(separator: ", ")
  }

  private static func unsupported(_ message: String, details: ErrorDetails = [:])
    -> NormalizerError
  {
    return NormalizerError(ErrorCode.encoderConfigurationUnsupported, message, details: details)
  }
}
