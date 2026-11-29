import AVFoundation
import CoreMedia
import XCTest

@testable import video_normalizer_ios

// Unit tests of the iOS implementation of video_normalizer.
//
// STATUS: written on Windows, never compiled or run. docs/handoff/IOS.md says
// how to run them and what to send back.
//
// The pure tests need nothing. The fixture tests need the fixtures made by
// tool/make_fixtures.sh and the environment variable VN_FIXTURES pointing at
// that directory; they are skipped without it. On the simulator the tests can
// read the Mac's file system directly:
//
//   TEST_RUNNER_VN_FIXTURES="$PWD/fixtures" xcodebuild test \
//       -workspace packages/video_normalizer/example/ios/Runner.xcworkspace \
//       -scheme Runner -destination 'platform=iOS Simulator,name=iPhone 16'

// MARK: - Building MP4 boxes

private func u32(_ value: Int) -> [UInt8] {
  return [
    UInt8((value >> 24) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF),
    UInt8(value & 0xFF),
  ]
}

private func fourCc(_ type: String) -> [UInt8] {
  return [UInt8](type.data(using: .isoLatin1)!)
}

private func box(_ type: String, _ payload: [UInt8]...) -> [UInt8] {
  let body = payload.flatMap { $0 }
  return u32(8 + body.count) + fourCc(type) + body
}

private func ftyp(_ major: String, _ compatible: String...) -> [UInt8] {
  return box("ftyp", fourCc(major), u32(512), compatible.flatMap { fourCc($0) })
}

private func stsz(_ sizes: Int...) -> [UInt8] {
  return box("stsz", u32(0), u32(0), u32(sizes.count), sizes.flatMap { u32($0) })
}

private func trak(_ handler: String, timescale: Int, duration: Int, sampleSizes: [UInt8]) -> [UInt8]
{
  let mdhd = box("mdhd", u32(0), u32(0), u32(0), u32(timescale), u32(duration), u32(0))
  let hdlr = box("hdlr", u32(0), u32(0), fourCc(handler), [UInt8](repeating: 0, count: 13))
  return box(
    "trak", box("tkhd", [UInt8](repeating: 0, count: 84)),
    box("mdia", mdhd, hdlr, box("minf", box("stbl", sampleSizes))))
}

private let videoTrak = trak("vide", timescale: 30000, duration: 300_000, sampleSizes: stsz(1000, 2000, 3000))
private let audioTrak = trak(
  "soun", timescale: 48000, duration: 480_000,
  sampleSizes: box("stsz", u32(0), u32(100), u32(469)))
private let mdat = box("mdat", [UInt8](repeating: 0, count: 64))

private func scan(_ boxes: [UInt8]...) -> ContainerScan {
  return Mp4BoxScanner.scan(ArrayByteSource(bytes: boxes.flatMap { $0 }))
}

// MARK: - Mp4BoxScanner

final class Mp4BoxScannerTests: XCTestCase {
  func testFastStartIsMoovBeforeMdat() {
    let fast = scan(ftyp("isom", "isom", "mp42"), box("moov", videoTrak, audioTrak), mdat)
    XCTAssertEqual(fast.container, "mp4")
    XCTAssertEqual(fast.majorBrand, "isom")
    XCTAssertEqual(fast.isFastStart, true)
    XCTAssertEqual(fast.topLevelBoxes, ["ftyp", "moov", "mdat"])
    XCTAssertFalse(fast.isTruncated)

    let slow = scan(ftyp("isom"), mdat, box("moov", videoTrak))
    XCTAssertEqual(slow.isFastStart, false)
  }

  func testBrandsDecideTheContainer() {
    XCTAssertEqual(scan(ftyp("qt  "), box("moov", videoTrak), mdat).container, "mov")
    XCTAssertEqual(scan(ftyp("3gp4"), box("moov", videoTrak), mdat).container, "3gp")
    XCTAssertEqual(scan(ftyp("mp42"), box("moov", videoTrak), mdat).container, "mp4")
    // A QuickTime file may have no ftyp at all.
    XCTAssertEqual(scan(box("moov", videoTrak), mdat).container, "mov")
  }

  func testSampleTablesGiveCountsAndBitrates() {
    let result = scan(ftyp("isom"), box("moov", videoTrak, audioTrak), mdat)
    let video = result.firstTrack("vide")
    XCTAssertEqual(video?.sampleCount, 3)
    XCTAssertEqual(video?.totalSampleBytes, 6000)
    XCTAssertEqual(video?.durationUs, 10_000_000)
    XCTAssertEqual(video?.bitrate, 4800)
    let audio = result.firstTrack("soun")
    XCTAssertEqual(audio?.sampleCount, 469)
    XCTAssertEqual(audio?.totalSampleBytes, 46_900)
  }

  func testLocationAndDeviceMetadataAreFoundWhereCamerasPutThem() {
    // Android: a location box in the user data.
    let text = [UInt8]("+37.7749-122.4194/".utf8)
    let xyz = box("\u{A9}xyz", [0, UInt8(text.count), 0x15, 0xC7], text)
    let android = scan(ftyp("isom"), box("moov", videoTrak, box("udta", xyz)), mdat)
    XCTAssertTrue(android.hasLocationMetadata)
    XCTAssertFalse(android.hasDeviceMetadata)

    // iPhone: QuickTime metadata keys.
    func keys(_ names: String...) -> [UInt8] {
      let entries = names.flatMap { name -> [UInt8] in
        let value = [UInt8](name.utf8)
        return u32(8 + value.count) + fourCc("mdta") + value
      }
      return box("keys", u32(0), u32(names.count), entries)
    }
    let meta = box(
      "meta", box("hdlr", [UInt8](repeating: 0, count: 25)),
      keys("com.apple.quicktime.location.ISO6709", "com.apple.quicktime.make"))
    let iphone = scan(ftyp("qt  "), box("moov", videoTrak, meta), mdat)
    XCTAssertTrue(iphone.hasLocationMetadata)
    XCTAssertTrue(iphone.hasDeviceMetadata)

    let clean = scan(ftyp("isom"), box("moov", videoTrak), mdat)
    XCTAssertFalse(clean.hasLocationMetadata)
    XCTAssertFalse(clean.hasDeviceMetadata)
  }

  func testATruncatedFileIsRecognised() {
    let whole = ftyp("isom") + box("moov", videoTrak) + box("mdat", [UInt8](repeating: 1, count: 1000))
    let cut = Array(whole[0..<(whole.count - 400)])
    XCTAssertTrue(Mp4BoxScanner.scan(ArrayByteSource(bytes: cut)).isTruncated)
    XCTAssertFalse(Mp4BoxScanner.scan(ArrayByteSource(bytes: whole)).isTruncated)
  }

  func testOtherFormatsAreNotMistakenForMp4() {
    let ebml: [UInt8] = [0x1A, 0x45, 0xDF, 0xA3]
    XCTAssertEqual(
      Mp4BoxScanner.scan(ArrayByteSource(bytes: ebml + [UInt8]("....webm".utf8))).container, "webm")
    XCTAssertEqual(
      Mp4BoxScanner.scan(ArrayByteSource(bytes: ebml + [UInt8]("matroska".utf8))).container,
      "matroska")
    XCTAssertNil(Mp4BoxScanner.scan(ArrayByteSource(bytes: [UInt8]("This is not a video.".utf8))).container)
    XCTAssertNil(Mp4BoxScanner.scan(ArrayByteSource(bytes: [])).container)
  }

  func testFragmentedFilesAreMarked() {
    let fragmented = scan(ftyp("iso5"), box("moov", videoTrak, box("mvex")), box("moof"), mdat)
    XCTAssertTrue(fragmented.isFragmented)
  }
}

// MARK: - CodecConfigParser

final class CodecConfigParserTests: XCTestCase {
  private func avcC(sps: [UInt8]) -> [UInt8] {
    return [1, sps[1], sps[2], sps[3], 0xFF, 0xE1, UInt8(sps.count >> 8), UInt8(sps.count & 0xFF)]
      + sps + [1, 0, 4, 0x68, 0xEE, 0x3C, 0x80]
  }

  func testH264MainLevel31() {
    let config = CodecConfigParser.parseAvcC(avcC(sps: [0x67, 77, 0x40, 31, 0xE8, 0x40]))
    XCTAssertEqual(config, VideoConfig(profile: "main", levelTimesTen: 31, bitDepth: 8))
  }

  func testH264ConstrainedBaseline() {
    let config = CodecConfigParser.parseAvcC(avcC(sps: [0x67, 66, 0xC0, 30, 0xE8, 0x40]))
    XCTAssertEqual(config?.profile, "constrained_baseline")
    XCTAssertEqual(config?.levelTimesTen, 30)
  }

  func testH264HighReadsTheBitDepthFromTheSps() {
    // After profile, constraints and level: seq_parameter_set_id ue(0) = 1,
    // chroma_format_idc ue(1) = 010, bit_depth_luma_minus8 ue(0) = 1.
    let high = CodecConfigParser.parseAvcC(avcC(sps: [0x67, 100, 0x00, 40, 0b1010_1000, 0x00]))
    XCTAssertEqual(high, VideoConfig(profile: "high", levelTimesTen: 40, bitDepth: 8))
    // bit_depth_luma_minus8 ue(2) = 011.
    let high10 = CodecConfigParser.parseAvcC(avcC(sps: [0x67, 110, 0x00, 41, 0b1010_0110, 0x00]))
    XCTAssertEqual(high10, VideoConfig(profile: "high10", levelTimesTen: 41, bitDepth: 10))
  }

  func testHevcMain10() {
    var record = [UInt8](repeating: 0, count: 23)
    record[0] = 1
    record[1] = 0x02  // profile space 0, main tier, profile idc 2
    record[12] = 120  // level 4.0
    record[17] = 0xFA  // 10-bit luma
    record[18] = 0xFA
    XCTAssertEqual(
      CodecConfigParser.parseHvcC(record),
      VideoConfig(profile: "main10", levelTimesTen: 40, bitDepth: 10))
    record[1] = 0x01
    record[17] = 0xF8
    XCTAssertEqual(
      CodecConfigParser.parseHvcC(record),
      VideoConfig(profile: "main", levelTimesTen: 40, bitDepth: 8))
  }

  func testGarbageGivesNothing() {
    XCTAssertNil(CodecConfigParser.parseAvcC([1, 2, 3]))
    XCTAssertNil(CodecConfigParser.parseHvcC([1, 2, 3]))
  }

  func testAacObjectTypes() {
    XCTAssertEqual(CodecConfigParser.aacProfileToken(objectType: 2), "lc")
    XCTAssertEqual(CodecConfigParser.aacProfileToken(objectType: 5), "he")
    XCTAssertEqual(CodecConfigParser.aacProfileToken(objectType: 29), "he_v2")
    XCTAssertEqual(MediaAnalyzer.aacProfileToken(kAudioFormatMPEG4AAC), "lc")
    XCTAssertEqual(MediaAnalyzer.aacProfileToken(kAudioFormatMPEG4AAC_HE), "he")
    XCTAssertNil(MediaAnalyzer.aacProfileToken(kAudioFormatLinearPCM))
    XCTAssertEqual(MediaAnalyzer.audioCodecToken(kAudioFormatLinearPCM), "pcm")
    XCTAssertEqual(MediaAnalyzer.audioCodecToken(kAudioFormatMPEG4AAC_HE), "aac")
  }
}

// MARK: - Analysis helpers

final class AnalysisHelperTests: XCTestCase {
  func testRotationFromThePreferredTransform() {
    XCTAssertEqual(MediaAnalyzer.rotationDegrees(.identity), 0)
    XCTAssertEqual(
      MediaAnalyzer.rotationDegrees(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)), 90)
    XCTAssertEqual(
      MediaAnalyzer.rotationDegrees(CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 1920, ty: 1080)),
      180)
    XCTAssertEqual(
      MediaAnalyzer.rotationDegrees(CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 1920)), 270)
  }

  func testNominalFrameRate() {
    let thirtieth = CMTime(value: 1, timescale: 30)
    // Constant: the average is used.
    XCTAssertEqual(MediaAnalyzer.nominalFrameRate(minFrameDuration: thirtieth, average: 30)!, 30, accuracy: 0.001)
    // Jitter of a few percent does not make a constant rate look faster.
    XCTAssertEqual(
      MediaAnalyzer.nominalFrameRate(minFrameDuration: CMTime(value: 32, timescale: 1000), average: 30)!,
      30, accuracy: 0.001)
    // Variable: frames were skipped, the nominal rate is the fastest one.
    XCTAssertEqual(MediaAnalyzer.nominalFrameRate(minFrameDuration: thirtieth, average: 22.5)!, 30, accuracy: 0.001)
    // Only one of the two is known.
    XCTAssertEqual(MediaAnalyzer.nominalFrameRate(minFrameDuration: .invalid, average: 25), 25)
    XCTAssertEqual(MediaAnalyzer.nominalFrameRate(minFrameDuration: thirtieth, average: nil)!, 30, accuracy: 0.001)
    XCTAssertNil(MediaAnalyzer.nominalFrameRate(minFrameDuration: .invalid, average: nil))
  }

  func testColourAndHdrTokens() {
    XCTAssertEqual(MediaAnalyzer.colorPrimariesToken("ITU_R_709_2"), "bt709")
    XCTAssertEqual(MediaAnalyzer.colorPrimariesToken("ITU_R_2020"), "bt2020")
    XCTAssertEqual(MediaAnalyzer.colorTransferToken("ITU_R_2100_HLG"), "hlg")
    XCTAssertEqual(MediaAnalyzer.colorTransferToken("SMPTE_ST_2084_PQ"), "pq")
    XCTAssertNil(MediaAnalyzer.colorTransferToken(nil))

    XCTAssertEqual(
      MediaAnalyzer.hdrFormatToken(isDolbyVision: false, transferFunction: "ITU_R_2100_HLG", bitDepth: 10),
      "hlg")
    XCTAssertEqual(
      MediaAnalyzer.hdrFormatToken(isDolbyVision: false, transferFunction: "SMPTE_ST_2084_PQ", bitDepth: 10),
      "hdr10")
    XCTAssertEqual(
      MediaAnalyzer.hdrFormatToken(isDolbyVision: true, transferFunction: "ITU_R_2100_HLG", bitDepth: 10),
      "dolby_vision")
    XCTAssertEqual(
      MediaAnalyzer.hdrFormatToken(isDolbyVision: false, transferFunction: "ITU_R_709_2", bitDepth: 8), "sdr")
    // Untagged 8-bit is SDR; untagged 10-bit is unknown, not SDR.
    XCTAssertEqual(MediaAnalyzer.hdrFormatToken(isDolbyVision: false, transferFunction: nil, bitDepth: 8), "sdr")
    XCTAssertNil(MediaAnalyzer.hdrFormatToken(isDolbyVision: false, transferFunction: nil, bitDepth: 10))
  }

  func testCodecTokens() {
    XCTAssertEqual(MediaAnalyzer.videoCodecToken("avc1"), "h264")
    XCTAssertEqual(MediaAnalyzer.videoCodecToken("hvc1"), "hevc")
    XCTAssertEqual(MediaAnalyzer.videoCodecToken("hev1"), "hevc")
    XCTAssertEqual(MediaAnalyzer.videoCodecToken("apcn"), "apcn")
    XCTAssertEqual(MediaAnalyzer.fourCcString(0x6176_6331), "avc1")
  }
}

// MARK: - Transcoder helpers

final class TranscoderHelperTests: XCTestCase {
  func testEverySecondFrameIsKeptWhenHalving() {
    var selector = FrameSelector(decimationFactor: 2, frameRateCap: nil)
    let kept = (0..<10).filter { selector.keep(presentationSeconds: Double($0) / 60.0) }
    XCTAssertEqual(kept, [0, 2, 4, 6, 8])
  }

  func testTheCapDropsByTimestampAndNeverExceedsTheRate() {
    var selector = FrameSelector(decimationFactor: nil, frameRateCap: 30)
    // One second of 50 fps.
    let kept = (0..<50).filter { selector.keep(presentationSeconds: Double($0) * 0.02) }
    XCTAssertEqual(kept.count, 25)
    XCTAssertEqual(Array(kept.prefix(4)), [0, 2, 4, 6])
  }

  func testNothingIsDroppedAtOrBelowTheCap() {
    var exact = FrameSelector(decimationFactor: 1, frameRateCap: 30)
    XCTAssertEqual((0..<90).filter { exact.keep(presentationSeconds: Double($0) / 30.0) }.count, 90)
    // Timestamps rounded to milliseconds: 0.033, 0.067, 0.100, ...
    var rounded = FrameSelector(decimationFactor: nil, frameRateCap: 30)
    let times = (0..<90).map { (Double($0) * 1000.0 / 30.0).rounded() / 1000.0 }
    XCTAssertEqual(times.filter { rounded.keep(presentationSeconds: $0) }.count, 90)
    var none = FrameSelector(decimationFactor: nil, frameRateCap: nil)
    XCTAssertEqual((0..<10).filter { none.keep(presentationSeconds: Double($0) / 240.0) }.count, 10)
  }

  func testAPortraitRecordingIsRenderedUprightAndScaled() {
    // What an iPhone held upright records: 1920x1080 pixels, turned by 90 degrees.
    let natural = CGSize(width: 1920, height: 1080)
    let render = CGSize(width: 720, height: 1280)
    for preferred in [
      CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0),
      // The same rotation without the translation some writers leave out.
      CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0),
    ] {
      let transform = AssetTranscoder.uprightTransform(
        naturalSize: natural, preferredTransform: preferred, renderSize: render)
      let frame = CGRect(origin: .zero, size: natural).applying(transform)
      XCTAssertEqual(frame.minX, 0, accuracy: 0.001)
      XCTAssertEqual(frame.minY, 0, accuracy: 0.001)
      XCTAssertEqual(frame.width, 720, accuracy: 0.001)
      XCTAssertEqual(frame.height, 1280, accuracy: 0.001)
    }
    // Landscape, 1080p to 720p: a plain scale.
    let landscape = AssetTranscoder.uprightTransform(
      naturalSize: natural, preferredTransform: .identity, renderSize: CGSize(width: 1280, height: 720))
    XCTAssertEqual(landscape.a, 1280.0 / 1920.0, accuracy: 0.0001)
    XCTAssertEqual(landscape.d, 720.0 / 1080.0, accuracy: 0.0001)
    XCTAssertEqual(landscape.b, 0, accuracy: 0.0001)
  }

  func testTheCompositionAlwaysGetsAValidFrameDuration() {
    let sixtieth = CMTime(value: 1, timescale: 60)
    XCTAssertEqual(AssetTranscoder.frameDuration(minFrameDuration: sixtieth, sourceFrameRate: 30), sixtieth)
    XCTAssertEqual(
      CMTimeGetSeconds(AssetTranscoder.frameDuration(minFrameDuration: .invalid, sourceFrameRate: 25)),
      0.04, accuracy: 0.0001)
    XCTAssertEqual(
      AssetTranscoder.frameDuration(minFrameDuration: .invalid, sourceFrameRate: nil),
      CMTime(value: 1, timescale: 30))
  }
}

// MARK: - Encoder settings

private func compatibilitySpec(
  _ id: String, path: String, width: Int64 = 1280, height: Int64 = 720,
  audio: PlatformAudioMode = .passthrough
) -> PlatformJobSpec {
  // What the Dart resolver produces for the Compatibility preset.
  var spec = PlatformJobSpec(
    requestId: id, input: PlatformInput(kind: .filePath, value: path), action: .transcode,
    stripLocationMetadata: true, sourceIsHdr: false, allowHdrPassThrough: false, audioMode: audio)
  spec.width = width
  spec.height = height
  spec.videoBitrate = Int64((0.08 * Double(width * height) * 30).rounded())
  spec.h264Profile = "main"
  spec.h264Level = 31
  spec.keyframeIntervalSeconds = 2
  spec.maxBFrames = 0
  spec.expectedFrameRate = 30
  if audio == .encode {
    spec.audioSampleRate = 48_000
    spec.audioChannels = 2
    spec.audioBitrate = 128_000
  }
  return spec
}

final class EncoderSettingsTests: XCTestCase {
  func testProfileLevelStrings() {
    XCTAssertEqual(EncoderSettings.profileLevel(profile: "main", levelTimesTen: 31), "H264_Main_3_1")
    XCTAssertEqual(EncoderSettings.profileLevel(profile: "high", levelTimesTen: 40), "H264_High_4_0")
    XCTAssertEqual(EncoderSettings.profileLevel(profile: "baseline", levelTimesTen: 30), "H264_Baseline_3_0")
    // The same strings AVFoundation exports.
    XCTAssertEqual(EncoderSettings.profileLevel(profile: "main", levelTimesTen: 31), AVVideoProfileLevelH264Main31)
    XCTAssertEqual(EncoderSettings.profileLevel(profile: "high", levelTimesTen: 40), AVVideoProfileLevelH264High40)
    XCTAssertNil(EncoderSettings.profileLevel(profile: "main", levelTimesTen: 13))
    XCTAssertNil(EncoderSettings.profileLevel(profile: "high10", levelTimesTen: 31))
  }

  func testCompatibilitySettings() throws {
    let video = try EncoderSettings.videoSettings(for: compatibilitySpec("settings", path: "/x.mp4"))
    XCTAssertEqual(video.width, 1280)
    XCTAssertEqual(video.height, 720)
    XCTAssertEqual(video.bitrate, 2_211_840)
    let compression = video.outputSettings[AVVideoCompressionPropertiesKey] as? [String: Any]
    XCTAssertEqual(compression?[AVVideoProfileLevelKey] as? String, "H264_Main_3_1")
    XCTAssertEqual((compression?[AVVideoAverageBitRateKey] as? NSNumber)?.intValue, 2_211_840)
    XCTAssertEqual((compression?[AVVideoMaxKeyFrameIntervalDurationKey] as? NSNumber)?.doubleValue, 2)
    XCTAssertEqual(compression?[AVVideoAllowFrameReorderingKey] as? Bool, false)
    let colour = video.outputSettings[AVVideoColorPropertiesKey] as? [String: String]
    XCTAssertEqual(colour?[AVVideoColorPrimariesKey], AVVideoColorPrimaries_ITU_R_709_2)
    XCTAssertEqual(colour?[AVVideoTransferFunctionKey], AVVideoTransferFunction_ITU_R_709_2)
    XCTAssertEqual(colour?[AVVideoYCbCrMatrixKey], AVVideoYCbCrMatrix_ITU_R_709_2)

    // The writer that will be used must accept exactly these settings.
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("vn_settings_test.mp4")
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    XCTAssertTrue(writer.canApply(outputSettings: video.outputSettings, forMediaType: .video))
    let audio = try EncoderSettings.audioSettings(
      for: compatibilitySpec("settings", path: "/x.mp4", audio: .encode))
    XCTAssertTrue(writer.canApply(outputSettings: audio, forMediaType: .audio))
  }

  func testAnIncompleteSpecificationIsRejectedBeforeAnythingStarts() {
    var spec = compatibilitySpec("incomplete", path: "/x.mp4")
    spec.h264Level = nil
    XCTAssertThrowsError(try EncoderSettings.videoSettings(for: spec)) { error in
      XCTAssertEqual((error as? NormalizerError)?.code, ErrorCode.encoderConfigurationUnsupported)
    }
    spec.h264Level = 13
    XCTAssertThrowsError(try EncoderSettings.videoSettings(for: spec))
  }
}

// MARK: - Output validation (comparison only)

final class OutputValidatorTests: XCTestCase {
  private func output() -> PlatformVideoInfo {
    var info = PlatformVideoInfo()
    info.container = "mp4"
    info.isFastStart = true
    info.durationUs = 10_000_000
    info.videoTrackCount = 1
    info.audioTrackCount = 1
    info.otherTrackCount = 0
    info.videoCodec = "h264"
    info.videoProfile = "main"
    info.videoLevel = 31
    info.width = 1280
    info.height = 720
    info.rotationDegrees = 0
    info.frameRate = 30
    info.averageFrameRate = 30
    info.bitDepth = 8
    info.hdrFormat = "sdr"
    info.hasAudio = true
    info.audioCodec = "aac"
    info.audioProfile = "lc"
    info.audioSampleRate = 48_000
    info.audioChannels = 2
    info.hasLocationMetadata = false
    info.hasDeviceMetadata = false
    return info
  }

  private func fields(
    _ info: PlatformVideoInfo, frames: Int64? = 300, sourceFrames: Int64? = 300,
    spec: PlatformJobSpec? = nil
  ) throws -> [String] {
    let job = spec ?? compatibilitySpec("validate", path: "/x.mp4")
    var source = output()
    source.width = 1920
    source.height = 1080
    let video = try EncoderSettings.videoSettings(for: job)
    return OutputValidator.compare(
      info: info, outputFrameCount: frames, spec: job, sourceInfo: source, video: video,
      sourceFrameCount: sourceFrames
    ).map { $0.field }
  }

  func testAMatchingOutputHasNoMismatch() throws {
    XCTAssertEqual(try fields(output()), [])
  }

  func testEveryDifferenceIsNamed() throws {
    var info = output()
    info.isFastStart = false
    info.videoLevel = 32
    info.width = 1920
    info.height = 1080
    info.bitDepth = 10
    info.hdrFormat = "hlg"
    info.hasLocationMetadata = true
    XCTAssertEqual(
      try fields(info),
      ["isFastStart", "videoLevel", "displayWidth", "displayHeight", "bitDepth", "hdrFormat", "hasLocationMetadata"])
  }

  func testALowerLevelIsAcceptedAHigherOneIsNot() throws {
    var info = output()
    info.videoLevel = 30
    XCTAssertEqual(try fields(info), [])
    info.videoLevel = 40
    XCTAssertEqual(try fields(info), ["videoLevel"])
  }

  func testFrameCountsAreExactWithinTwoFrames() throws {
    XCTAssertEqual(try fields(output(), frames: 299), [])
    XCTAssertEqual(try fields(output(), frames: 290), ["frameCount"])
    // Halving 60 fps: 600 source frames become 300.
    var halving = compatibilitySpec("halve", path: "/x.mp4")
    halving.frameDecimationFactor = 2
    XCTAssertEqual(try fields(output(), frames: 300, sourceFrames: 600, spec: halving), [])
    XCTAssertEqual(try fields(output(), frames: 600, sourceFrames: 600, spec: halving), ["frameCount"])
  }

  func testDurationToleranceIsFortyMilliseconds() throws {
    var info = output()
    info.durationUs = 10_039_000
    XCTAssertEqual(try fields(info), [])
    info.durationUs = 10_041_000
    XCTAssertEqual(try fields(info), ["durationUs"])
  }

  func testRotationMetadataIsNotAccepted() throws {
    var info = output()
    info.width = 720
    info.height = 1280
    info.rotationDegrees = 90
    // Displayed as 1280x720, but the pixels are not upright.
    XCTAssertEqual(try fields(info), ["rotationDegrees"])
  }
}

// MARK: - Fixtures through the real pipeline

/// The P0 fixtures through AVFoundation, with the assertions the Android
/// suite makes. Skipped unless VN_FIXTURES names the fixture directory.
final class FixtureTests: XCTestCase {
  private func fixture(_ name: String) throws -> String {
    guard let directory = ProcessInfo.processInfo.environment["VN_FIXTURES"], !directory.isEmpty
    else {
      throw XCTSkip("Set VN_FIXTURES to the directory made by tool/make_fixtures.sh.")
    }
    let path = (directory as NSString).appendingPathComponent(name)
    guard FileManager.default.fileExists(atPath: path) else {
      throw XCTSkip("Fixture \(name) is missing in \(directory).")
    }
    return path
  }

  private func inspect(_ path: String) async throws -> MediaAnalysis {
    return try await MediaAnalyzer().analyze(
      try InputSource.from(PlatformInput(kind: .filePath, value: path)))
  }

  private func run(_ spec: PlatformJobSpec) async throws -> PlatformJobResult {
    return try await withCheckedThrowingContinuation { continuation in
      JobRegistry.shared.submit(spec) { result in
        continuation.resume(with: result.mapError { $0 as Error })
      }
    }
  }

  /// What every output of the Compatibility preset must be.
  private func assertStandardOutput(
    _ info: PlatformVideoInfo, width: Int64, height: Int64, sourceDurationUs: Int64?,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(info.container, "mp4", file: file, line: line)
    XCTAssertEqual(info.isFastStart, true, file: file, line: line)
    XCTAssertEqual(info.videoCodec, "h264", file: file, line: line)
    XCTAssertEqual(info.videoProfile, "main", file: file, line: line)
    XCTAssertLessThanOrEqual(info.videoLevel ?? 99, 31, file: file, line: line)
    XCTAssertEqual(info.width, width, file: file, line: line)
    XCTAssertEqual(info.height, height, file: file, line: line)
    XCTAssertEqual(info.rotationDegrees, 0, file: file, line: line)
    XCTAssertLessThanOrEqual(info.averageFrameRate ?? 99, 30.1, file: file, line: line)
    XCTAssertEqual(info.bitDepth, 8, file: file, line: line)
    XCTAssertEqual(info.hdrFormat, "sdr", file: file, line: line)
    XCTAssertEqual(info.colorPrimaries, "bt709", file: file, line: line)
    XCTAssertEqual(info.colorTransfer, "bt709", file: file, line: line)
    XCTAssertEqual(info.audioCodec, "aac", file: file, line: line)
    XCTAssertEqual(info.audioProfile, "lc", file: file, line: line)
    XCTAssertEqual(info.videoTrackCount, 1, file: file, line: line)
    XCTAssertEqual(info.audioTrackCount, 1, file: file, line: line)
    XCTAssertEqual(info.otherTrackCount, 0, file: file, line: line)
    XCTAssertEqual(info.hasLocationMetadata, false, file: file, line: line)
    XCTAssertEqual(info.hasDeviceMetadata, false, file: file, line: line)
    if let source = sourceDurationUs, let duration = info.durationUs {
      XCTAssertLessThanOrEqual(abs(duration - source), 40_000, "duration", file: file, line: line)
    }
  }

  private func release(_ result: PlatformJobResult) {
    try? FileManager.default.removeItem(atPath: result.outputPath)
    JobRegistry.shared.releaseOutput(result.outputPath)
  }

  func testH264_1080pBecomes720p() async throws {
    let path = try fixture("h264_1080p30_aac.mp4")
    let source = try await inspect(path)
    XCTAssertEqual(source.info.videoProfile, "high")
    XCTAssertEqual(source.info.width, 1920)
    XCTAssertEqual(source.info.isFastStart, true)

    let result = try await run(compatibilitySpec("ios-1080p", path: path))
    defer { release(result) }
    assertStandardOutput(
      result.outputInfo, width: 1280, height: 720, sourceDurationUs: source.info.durationUs)
    // The output is read again here, independently of the validator.
    let reread = try await inspect(result.outputPath)
    assertStandardOutput(reread.info, width: 1280, height: 720, sourceDurationUs: source.info.durationUs)
    XCTAssertEqual(reread.videoFrameCount, source.videoFrameCount)
    // The source was not touched.
    let sourceAfterwards = try await inspect(path)
    XCTAssertEqual(sourceAfterwards.info.fileSizeBytes, source.info.fileSizeBytes)
  }

  func testHevc4k60Becomes720p30() async throws {
    let path = try fixture("android_hevc_4k60.mp4")
    let source = try await inspect(path)
    XCTAssertEqual(source.info.videoCodec, "hevc")
    XCTAssertEqual(source.info.width, 3840)
    XCTAssertEqual(source.info.frameRate ?? 0, 60, accuracy: 0.1)

    var spec = compatibilitySpec("ios-4k60", path: path)
    spec.frameDecimationFactor = 2
    spec.sourceFrameRate = source.info.frameRate
    let result = try await run(spec)
    defer { release(result) }
    assertStandardOutput(
      result.outputInfo, width: 1280, height: 720, sourceDurationUs: source.info.durationUs)
    XCTAssertEqual(result.outputInfo.averageFrameRate ?? 0, 30, accuracy: 0.2)
  }

  func testIphoneHdrPortraitComesOutSdrAndUpright() async throws {
    let path = try fixture("iphone_hevc_hdr_portrait.mov")
    let source = try await inspect(path)
    XCTAssertEqual(source.info.container, "mov")
    XCTAssertEqual(source.info.videoCodec, "hevc")
    XCTAssertEqual(source.info.videoProfile, "main10")
    XCTAssertEqual(source.info.bitDepth, 10)
    XCTAssertEqual(source.info.hdrFormat, "hlg")
    XCTAssertEqual(source.info.rotationDegrees, 90)

    var spec = compatibilitySpec("ios-hdr", path: path, width: 720, height: 1280)
    spec.sourceIsHdr = true
    let result = try await run(spec)
    defer { release(result) }
    // 8-bit, BT.709, rotation 0 with upright pixels.
    assertStandardOutput(
      result.outputInfo, width: 720, height: 1280, sourceDurationUs: source.info.durationUs)
  }

  func testACompliantFileIsRecognisedAsSuch() async throws {
    // Whether to skip is decided in Dart. Natively, the analysis must report
    // every property that decision is based on.
    let info = try await inspect(try fixture("h264_720p30_aac_compliant.mp4")).info
    assertStandardOutput(info, width: 1280, height: 720, sourceDurationUs: nil)
  }

  func testTheGpsFixtureIsRemuxedWithoutItsLocation() async throws {
    let path = try fixture("h264_720p30_aac_gps.mp4")
    let source = try await inspect(path)
    XCTAssertEqual(source.info.hasLocationMetadata, true)

    var spec = PlatformJobSpec(
      requestId: "ios-gps", input: PlatformInput(kind: .filePath, value: path), action: .remux,
      stripLocationMetadata: true, sourceIsHdr: false, allowHdrPassThrough: false,
      audioMode: .passthrough)
    spec.sourceDurationUs = source.info.durationUs
    let result = try await run(spec)
    defer { release(result) }
    assertStandardOutput(
      result.outputInfo, width: 1280, height: 720, sourceDurationUs: source.info.durationUs)
    // A remux copies the samples: same count, same level.
    let reread = try await inspect(result.outputPath)
    XCTAssertEqual(reread.videoFrameCount, source.videoFrameCount)
    XCTAssertEqual(reread.info.videoLevel, source.info.videoLevel)
    XCTAssertEqual(reread.info.hasLocationMetadata, false)
  }

  func testCancellingLeavesNoFileAndReportsCancelled() async throws {
    let path = try fixture("h264_1080p_2min.mp4")
    let spec = compatibilitySpec("ios-cancel", path: path)
    let finished = expectation(description: "job ended")
    var outcome: Result<PlatformJobResult, NormalizerError>?
    JobRegistry.shared.submit(spec) { result in
      outcome = result
      finished.fulfill()
    }
    try await Task.sleep(nanoseconds: 2_000_000_000)
    let started = Date()
    let cancelled = expectation(description: "cancel returned")
    JobRegistry.shared.cancel("ios-cancel") { wasActive in
      XCTAssertTrue(wasActive)
      cancelled.fulfill()
    }
    await fulfillment(of: [cancelled, finished], timeout: 10)
    XCTAssertLessThan(Date().timeIntervalSince(started), 2.0, "cancellation must finish within 2 s")
    guard case .failure(let error)? = outcome else {
      return XCTFail("the job should have been cancelled")
    }
    XCTAssertEqual(error.code, ErrorCode.cancelled)
    let directory = TempFileManager.directory.path
    let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
    XCTAssertFalse(leftovers.contains { $0.hasPrefix("ios-cancel") }, "left behind: \(leftovers)")
  }

  func testErrorFixturesRaiseInvalidInput() async throws {
    for (name, reason) in [
      ("empty.mp4", "empty"), ("notavideo.mp4", "not_a_video"), ("truncated.mp4", "truncated"),
      ("truncated_faststart.mp4", "truncated"),
    ] {
      let path = try fixture(name)
      do {
        _ = try await inspect(path)
        XCTFail("\(name) should not be analysable")
      } catch let error as NormalizerError {
        XCTAssertEqual(error.code, ErrorCode.invalidInput, name)
        XCTAssertEqual(error.details["reason"] as? String, reason, name)
      }
    }
    do {
      _ = try await inspect("/nonexistent/video.mp4")
      XCTFail("a missing file should not be analysable")
    } catch let error as NormalizerError {
      XCTAssertEqual(error.details["reason"] as? String, "not_found")
    }
  }
}
