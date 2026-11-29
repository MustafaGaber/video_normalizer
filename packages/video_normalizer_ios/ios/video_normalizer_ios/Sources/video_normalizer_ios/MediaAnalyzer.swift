import AVFoundation
import CoreMedia
import Foundation

/// The result of analysing a source: what crosses the channel, plus what the
/// native pipeline needs to process the same asset without loading it again.
struct MediaAnalysis {
  let info: PlatformVideoInfo
  /// The exact number of video frames, when the container index provides it.
  let videoFrameCount: Int64?
  let asset: AVURLAsset
  let duration: CMTime
  let videoTrack: AVAssetTrack
  let videoFormat: CMFormatDescription?
  /// Coded size, before the preferred transform.
  let naturalSize: CGSize
  let preferredTransform: CGAffineTransform
  let minFrameDuration: CMTime
  /// The part of the asset's timeline the video track covers.
  let videoTimeRange: CMTimeRange
  let audioTrack: AVAssetTrack?
  let audioFormat: CMFormatDescription?
}

/// Analyses video sources with AVFoundation and the MP4 box scanner.
///
/// Every field is read from the streams or the container index, never from
/// the file extension. A field that cannot be read stays nil. The rules and
/// tokens are those of the Android `MediaAnalyzer`, so that the Dart decision
/// engine sees the same description of the same file on both platforms.
final class MediaAnalyzer {
  /// Analyses [source].
  ///
  /// Throws `invalid_input` when the source is missing, unreadable, empty,
  /// truncated, has no video track or no duration, and `permission_denied`
  /// when it cannot be opened.
  func analyze(_ source: InputSource) async throws -> MediaAnalysis {
    let fileSize = try source.requireReadable()

    var scan: ContainerScan?
    if let bytes = try? FileByteSource(url: source.url) {
      scan = Mp4BoxScanner.scan(bytes)
      bytes.close()
    }
    if scan?.isTruncated == true {
      // The index promises media data that the file does not contain.
      // Processing it would yield a shorter video without saying so.
      throw NormalizerError.invalidInput(
        "The file is incomplete (it ends before its declared size): \(source.description)",
        reason: "truncated", details: ["source": source.description])
    }

    let asset = AVURLAsset(
      url: source.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    let (duration, tracks) = try await loadBasics(asset, source, container: scan?.container)

    var videoTracks = [AVAssetTrack]()
    var audioTracks = [AVAssetTrack]()
    var otherTracks = 0
    for track in tracks {
      if track.mediaType == .video {
        videoTracks.append(track)
      } else if track.mediaType == .audio {
        audioTracks.append(track)
      } else {
        otherTracks += 1
      }
    }
    guard let videoTrack = videoTracks.first else {
      throw NormalizerError.invalidInput(
        "The file has no video track: \(source.description)",
        reason: "no_video_track", details: ["source": source.description])
    }
    let durationSeconds = CMTimeGetSeconds(duration)
    guard duration.isNumeric, durationSeconds > 0 else {
      throw NormalizerError.invalidInput(
        "The video has no duration: \(source.description)",
        reason: "zero_duration", details: ["source": source.description])
    }

    // ---- video ----
    let video: VideoTrackProperties
    do {
      let loaded = try await videoTrack.load(
        .formatDescriptions, .naturalSize, .preferredTransform, .nominalFrameRate,
        .minFrameDuration, .estimatedDataRate, .timeRange)
      video = VideoTrackProperties(
        format: loaded.0.first, naturalSize: loaded.1, preferredTransform: loaded.2,
        nominalFrameRate: loaded.3, minFrameDuration: loaded.4, estimatedDataRate: loaded.5,
        timeRange: loaded.6)
    } catch {
      throw notAVideo(source, error, container: scan?.container)
    }

    var info = PlatformVideoInfo()
    info.container = scan?.container
    info.majorBrand = scan?.majorBrand
    info.isFastStart = scan?.isFastStart
    info.durationUs = Int64((durationSeconds * 1_000_000).rounded())
    info.fileSizeBytes = fileSize
    info.videoTrackCount = Int64(videoTracks.count)
    info.audioTrackCount = Int64(audioTracks.count)
    info.otherTrackCount = Int64(otherTracks)

    var config: VideoConfig?
    var transferFunction: String?
    if let format = video.format {
      let subType = MediaAnalyzer.fourCcString(CMFormatDescriptionGetMediaSubType(format))
      let extensions = CMFormatDescriptionGetExtensions(format) as? [String: Any] ?? [:]
      let atoms =
        extensions[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String]
        as? [String: Any] ?? [:]
      let isDolbyVision =
        subType == "dvh1" || subType == "dvhe" || atoms["dvcC"] != nil || atoms["dvvC"] != nil

      info.videoCodecRaw = subType
      info.videoCodec = isDolbyVision ? "dolby_vision" : MediaAnalyzer.videoCodecToken(subType)
      if let avcC = MediaAnalyzer.atomBytes(atoms["avcC"]) {
        config = CodecConfigParser.parseAvcC(avcC)
      } else if let hvcC = MediaAnalyzer.atomBytes(atoms["hvcC"]) {
        config = CodecConfigParser.parseHvcC(hvcC)
      }

      let dimensions = CMVideoFormatDescriptionGetDimensions(format)
      if dimensions.width > 0 && dimensions.height > 0 {
        info.width = Int64(dimensions.width)
        info.height = Int64(dimensions.height)
      }

      let primaries = extensions[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String
      transferFunction =
        extensions[kCMFormatDescriptionExtension_TransferFunction as String] as? String
      info.colorPrimaries = MediaAnalyzer.colorPrimariesToken(primaries)
      info.colorTransfer = MediaAnalyzer.colorTransferToken(transferFunction)
      if let fullRange = extensions[kCMFormatDescriptionExtension_FullRangeVideo as String]
        as? Bool
      {
        info.colorRange = fullRange ? "full" : "limited"
      }
      var bitDepth = config?.bitDepth
      if bitDepth == nil, let bits = extensions["BitsPerComponent"] as? Int, bits > 0 {
        bitDepth = bits
      }
      info.bitDepth = bitDepth.map { Int64($0) }
      info.hdrFormat = MediaAnalyzer.hdrFormatToken(
        isDolbyVision: isDolbyVision, transferFunction: transferFunction, bitDepth: bitDepth)
    }
    if info.width == nil, video.naturalSize.width > 0, video.naturalSize.height > 0 {
      info.width = Int64(video.naturalSize.width.rounded())
      info.height = Int64(video.naturalSize.height.rounded())
    }
    info.videoProfile = config?.profile
    info.videoLevel = config?.levelTimesTen.map { Int64($0) }
    info.rotationDegrees = Int64(MediaAnalyzer.rotationDegrees(video.preferredTransform))

    // Frame rates. The count comes from the sample table, which is exact.
    let videoStats = scan?.firstTrack("vide")
    let frameCount = videoStats.flatMap { $0.sampleCount > 0 ? $0.sampleCount : nil }
    let trackSeconds = CMTimeGetSeconds(video.timeRange.duration)
    var averageFrameRate: Double?
    if let count = frameCount, trackSeconds.isFinite, trackSeconds > 0 {
      averageFrameRate = Double(count) / trackSeconds
    } else if video.nominalFrameRate > 0 {
      // AVFoundation's "nominal" rate is the track's frames divided by its
      // duration, that is, the average.
      averageFrameRate = Double(video.nominalFrameRate)
    }
    info.averageFrameRate = averageFrameRate
    info.frameRate = MediaAnalyzer.nominalFrameRate(
      minFrameDuration: video.minFrameDuration, average: averageFrameRate)

    if let bitrate = videoStats?.bitrate {
      info.videoBitrate = bitrate
    } else if video.estimatedDataRate > 0 {
      info.videoBitrate = Int64(video.estimatedDataRate.rounded())
    }

    // ---- audio ----
    info.hasAudio = !audioTracks.isEmpty
    var audioFormat: CMFormatDescription?
    if let audioTrack = audioTracks.first {
      let loaded = try? await audioTrack.load(.formatDescriptions, .estimatedDataRate)
      audioFormat = loaded?.0.first
      if let format = audioFormat,
        let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee
      {
        let formatId = description.mFormatID
        info.audioCodecRaw = MediaAnalyzer.fourCcString(formatId)
        info.audioCodec = MediaAnalyzer.audioCodecToken(formatId)
        info.audioProfile = MediaAnalyzer.aacProfileToken(formatId)
        if description.mSampleRate > 0 {
          info.audioSampleRate = Int64(description.mSampleRate.rounded())
        }
        if description.mChannelsPerFrame > 0 {
          info.audioChannels = Int64(description.mChannelsPerFrame)
        }
      }
      if let bitrate = scan?.firstTrack("soun")?.bitrate {
        info.audioBitrate = bitrate
      } else if let rate = loaded?.1, rate > 0 {
        info.audioBitrate = Int64(rate.rounded())
      }
    }

    // ---- metadata ----
    info.hasLocationMetadata = scan?.hasLocationMetadata
    info.hasDeviceMetadata = scan?.hasDeviceMetadata

    return MediaAnalysis(
      info: info,
      videoFrameCount: frameCount,
      asset: asset,
      duration: duration,
      videoTrack: videoTrack,
      videoFormat: video.format,
      naturalSize: video.naturalSize,
      preferredTransform: video.preferredTransform,
      minFrameDuration: video.minFrameDuration,
      videoTimeRange: video.timeRange,
      audioTrack: audioTracks.first,
      audioFormat: audioFormat)
  }

  private struct VideoTrackProperties {
    let format: CMFormatDescription?
    let naturalSize: CGSize
    let preferredTransform: CGAffineTransform
    let nominalFrameRate: Float
    let minFrameDuration: CMTime
    let estimatedDataRate: Float
    let timeRange: CMTimeRange
  }

  private func loadBasics(_ asset: AVURLAsset, _ source: InputSource, container: String?)
    async throws -> (CMTime, [AVAssetTrack])
  {
    do {
      return try await asset.load(.duration, .tracks)
    } catch {
      throw notAVideo(source, error, container: container)
    }
  }

  /// Containers the box scanner recognises but AVFoundation does not read.
  static let unreadableContainers: Set<String> = ["webm", "matroska"]

  private func notAVideo(_ source: InputSource, _ cause: Error, container: String?)
    -> NormalizerError
  {
    if let container = container, MediaAnalyzer.unreadableContainers.contains(container) {
      // The file is a video, just not one this platform can open. That is a
      // different answer from "not a video", and Android does read these.
      return NormalizerError(
        ErrorCode.unsupportedContainer,
        "AVFoundation cannot read \(container) files: \(source.description)",
        details: ["container": container, "source": source.description],
        underlying: cause)
    }
    let nsError = cause as NSError
    if nsError.domain == NSCocoaErrorDomain
      && (nsError.code == NSFileReadNoPermissionError || nsError.code == NSFileWriteNoPermissionError)
    {
      return NormalizerError(
        ErrorCode.permissionDenied,
        "Access to \(source.description) was denied: \(cause.localizedDescription)",
        details: ["source": source.description], underlying: cause)
    }
    return NormalizerError(
      ErrorCode.invalidInput,
      "The file is not a readable video: \(source.description) (\(cause.localizedDescription))",
      details: ["reason": "not_a_video", "source": source.description],
      underlying: cause)
  }

  // MARK: - Pure helpers (unit tested)

  /// The nominal frame rate: the rate the recording runs at when it does not
  /// skip frames.
  ///
  /// AVFoundation offers the shortest frame duration and the average rate.
  /// For a constant frame rate the two agree to within timestamp jitter, and
  /// the average is the better number. When they differ by more than five
  /// percent the recording has a variable frame rate, and the shortest frame
  /// duration is its nominal rate.
  static func nominalFrameRate(minFrameDuration: CMTime, average: Double?) -> Double? {
    var peak: Double?
    if minFrameDuration.isNumeric {
      let seconds = CMTimeGetSeconds(minFrameDuration)
      if seconds.isFinite && seconds > 0 {
        peak = 1.0 / seconds
      }
    }
    guard let fastest = peak else { return average }
    guard let mean = average, mean > 0 else { return fastest }
    return abs(fastest - mean) / mean <= 0.05 ? mean : fastest
  }

  /// The clockwise rotation, in degrees, that a player applies for upright
  /// display: 0, 90, 180 or 270.
  static func rotationDegrees(_ transform: CGAffineTransform) -> Int {
    let degrees = atan2(Double(transform.b), Double(transform.a)) * 180.0 / Double.pi
    var quarterTurns = Int((degrees / 90.0).rounded()) % 4
    if quarterTurns < 0 {
      quarterTurns += 4
    }
    return quarterTurns * 90
  }

  static func fourCcString(_ code: FourCharCode) -> String {
    let bytes: [UInt8] = [
      UInt8((code >> 24) & 0xFF), UInt8((code >> 16) & 0xFF), UInt8((code >> 8) & 0xFF),
      UInt8(code & 0xFF),
    ]
    return String(bytes: bytes, encoding: .isoLatin1) ?? "????"
  }

  static func videoCodecToken(_ subType: String) -> String {
    switch subType {
    case "avc1", "avc3": return "h264"
    case "hvc1", "hev1": return "hevc"
    case "dvh1", "dvhe": return "dolby_vision"
    case "vp08": return "vp8"
    case "vp09": return "vp9"
    case "av01": return "av1"
    case "mp4v": return "mpeg4"
    case "s263", "h263": return "h263"
    default: return subType.trimmingCharacters(in: .whitespaces).lowercased()
    }
  }

  static func audioCodecToken(_ formatId: AudioFormatID) -> String {
    switch formatId {
    case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2,
      kAudioFormatMPEG4AAC_LD, kAudioFormatMPEG4AAC_ELD, kAudioFormatMPEGD_USAC:
      return "aac"
    case kAudioFormatMPEGLayer3: return "mp3"
    case kAudioFormatOpus: return "opus"
    case kAudioFormatLinearPCM: return "pcm"
    case kAudioFormatAMR: return "amr_nb"
    case kAudioFormatAMR_WB: return "amr_wb"
    case kAudioFormatAC3: return "ac3"
    case kAudioFormatEnhancedAC3: return "eac3"
    case kAudioFormatFLAC: return "flac"
    case kAudioFormatAppleLossless: return "alac"
    default: return fourCcString(formatId).trimmingCharacters(in: .whitespaces).lowercased()
    }
  }

  /// The AAC object type as a token, or nil for audio that is not AAC.
  static func aacProfileToken(_ formatId: AudioFormatID) -> String? {
    switch formatId {
    case kAudioFormatMPEG4AAC: return "lc"
    case kAudioFormatMPEG4AAC_HE: return "he"
    case kAudioFormatMPEG4AAC_HE_V2: return "he_v2"
    case kAudioFormatMPEG4AAC_LD: return "ld"
    case kAudioFormatMPEG4AAC_ELD: return "eld"
    case kAudioFormatMPEGD_USAC: return "xhe"
    default: return nil
    }
  }

  // The values below are those of Core Video's colour constants
  // (kCVImageBufferColorPrimaries_*, kCVImageBufferTransferFunction_*).

  static func colorPrimariesToken(_ value: String?) -> String? {
    guard let value = value else { return nil }
    switch value {
    case "ITU_R_709_2": return "bt709"
    case "EBU_3213": return "bt601_625"
    case "SMPTE_C": return "bt601_525"
    case "ITU_R_2020": return "bt2020"
    case "P3_D65", "DCI_P3": return "p3"
    default: return value.lowercased()
    }
  }

  static func colorTransferToken(_ value: String?) -> String? {
    guard let value = value else { return nil }
    switch value {
    case "ITU_R_709_2": return "bt709"
    case "IEC_sRGB": return "srgb"
    case "SMPTE_ST_2084_PQ": return "pq"
    case "ITU_R_2100_HLG": return "hlg"
    case "Linear": return "linear"
    case "ITU_R_2020": return "bt2020"
    case "SMPTE_240M_1995": return "smpte240m"
    default: return value.lowercased()
    }
  }

  /// `sdr`, `hlg`, `hdr10` or `dolby_vision`; nil when the dynamic range
  /// cannot be told, which is not the same as SDR.
  static func hdrFormatToken(isDolbyVision: Bool, transferFunction: String?, bitDepth: Int?)
    -> String?
  {
    if isDolbyVision {
      return "dolby_vision"
    }
    if let transfer = transferFunction {
      switch transfer {
      case "SMPTE_ST_2084_PQ": return "hdr10"
      case "ITU_R_2100_HLG": return "hlg"
      default: return "sdr"
      }
    }
    // No transfer function is signalled. An 8-bit stream is SDR; for a
    // deeper stream the dynamic range is genuinely unknown.
    return bitDepth == 8 ? "sdr" : nil
  }

  /// A sample-description atom arrives as `Data`, or as an array of `Data`
  /// when the description holds several atoms of one type.
  static func atomBytes(_ value: Any?) -> [UInt8]? {
    if let data = value as? Data {
      return [UInt8](data)
    }
    if let list = value as? [Data], let first = list.first {
      return [UInt8](first)
    }
    return nil
  }
}
