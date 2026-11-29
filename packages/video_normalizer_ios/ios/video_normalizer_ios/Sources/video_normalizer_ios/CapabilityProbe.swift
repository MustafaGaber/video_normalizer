import AVFoundation
import Foundation
import VideoToolbox

/// Reports what this device can encode, independent of any particular input.
///
/// Whether H.264 and AAC can be written is asked of `AVAssetWriter`, the same
/// component the transcoder uses. VideoToolbox is consulted only for the
/// names of the H.264 encoders. Values that cannot be queried (the largest
/// picture size, the highest level per profile) are reported as unknown, not
/// assumed.
enum CapabilityProbe {
  /// The engine this plugin is built on.
  static let backend = "avfoundation (AVAssetReader/AVAssetWriter)"

  static func capabilities() -> PlatformCapabilities {
    let h264 = canWrite(
      mediaType: .video,
      settings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: NSNumber(value: 1280),
        AVVideoHeightKey: NSNumber(value: 720),
      ])
    let aac = canWrite(
      mediaType: .audio,
      settings: [
        AVFormatIDKey: NSNumber(value: kAudioFormatMPEG4AAC),
        AVSampleRateKey: NSNumber(value: 48_000),
        AVNumberOfChannelsKey: NSNumber(value: 2),
        AVEncoderBitRateKey: NSNumber(value: 128_000),
      ])

    var encoders = [PlatformEncoderInfo]()
    var hardware: Bool?
    for encoder in h264Encoders() {
      encoders.append(
        PlatformEncoderInfo(
          name: encoder.name, codec: "h264", isHardwareAccelerated: encoder.isHardware))
      if let isHardware = encoder.isHardware {
        hardware = (hardware ?? false) || isHardware
      }
    }
    if encoders.isEmpty && h264 {
      encoders.append(
        PlatformEncoderInfo(name: "AVAssetWriter H.264", codec: "h264", isHardwareAccelerated: nil))
    }
    if aac {
      encoders.append(
        PlatformEncoderInfo(name: "AVAssetWriter AAC", codec: "aac", isHardwareAccelerated: nil))
    }

    let version = ProcessInfo.processInfo.operatingSystemVersion
    return PlatformCapabilities(
      platform: "ios",
      osVersion: "\(version.majorVersion).\(version.minorVersion)",
      encoders: encoders,
      canEncodeH264: h264,
      canEncodeAac: aac,
      maxEncodeWidth: nil,
      maxEncodeHeight: nil,
      hasHardwareH264Encoder: hardware,
      // The video composition converts to the colour space it is given
      // (BT.709) on every iOS version this plugin supports. How good the
      // result looks has to be judged on a device; see docs/handoff/IOS.md.
      supportsHdrToSdrToneMapping: true,
      hdrToneMappingDetail: nil,
      backend: backend)
  }

  /// Whether an MP4 asset writer accepts [settings]. No file is created: a
  /// writer touches the disk only when it starts writing.
  private static func canWrite(mediaType: AVMediaType, settings: [String: Any]) -> Bool {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("video_normalizer_probe_\(UUID().uuidString).mp4")
    guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else {
      return false
    }
    return writer.canApply(outputSettings: settings, forMediaType: mediaType)
  }

  private struct EncoderDescription {
    let name: String
    let isHardware: Bool?
  }

  /// The H.264 encoders VideoToolbox lists, hardware first.
  private static func h264Encoders() -> [EncoderDescription] {
    var list: CFArray?
    guard VTCopyVideoEncoderList(nil, &list) == noErr, let entries = list as? [[String: Any]]
    else {
      return []
    }
    var result = [EncoderDescription]()
    for entry in entries {
      guard let codecType = entry[kVTVideoEncoderList_CodecType as String] as? NSNumber,
        codecType.uint32Value == kCMVideoCodecType_H264
      else {
        continue
      }
      let name =
        (entry[kVTVideoEncoderList_EncoderName as String] as? String)
        ?? (entry[kVTVideoEncoderList_DisplayName as String] as? String) ?? "H.264"
      // The key exists on newer systems only; where it is missing the answer
      // is unknown, not "software".
      let isHardware = entry["IsHardwareAccelerated"] as? Bool
      result.append(EncoderDescription(name: name, isHardware: isHardware))
    }
    return result.sorted { ($0.isHardware ?? false) && !($1.isHardware ?? false) }
  }
}
