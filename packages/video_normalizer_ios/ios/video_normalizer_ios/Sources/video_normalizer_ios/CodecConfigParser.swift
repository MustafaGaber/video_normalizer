// This file uses the Swift standard library only, on purpose: it can be
// type-checked and unit tested on any platform that has a Swift compiler.

/// What a codec configuration record says about a video stream.
struct VideoConfig: Equatable {
  /// A lower-case profile token, for example `main` or `high10`.
  let profile: String?
  /// The level multiplied by ten: 31 for H.264 Level 3.1.
  let levelTimesTen: Int?
  let bitDepth: Int?
}

/// Reads profile, level and bit depth straight from codec configuration
/// records: the `avcC` and `hvcC` atoms that Core Media exposes in a format
/// description's sample-description extensions.
///
/// The tokens and rules are those of the Android implementation
/// (`CodecConfigParser.kt`), so that both platforms report the same values
/// for the same file. Everything here is pure and has no Apple dependencies.
enum CodecConfigParser {
  /// H.264 profiles whose SPS carries chroma format and bit depth fields.
  private static let avcHighProfileIdcs: Set<Int> = [
    100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135,
  ]

  /// Parses an `avcC` atom payload (AVCDecoderConfigurationRecord).
  ///
  /// Layout: version, profile, compatibility, level, 6 reserved bits and the
  /// NAL length size, 3 reserved bits and the number of SPS, then for each
  /// SPS a 16-bit length and the NAL unit.
  static func parseAvcC(_ record: [UInt8]) -> VideoConfig? {
    guard record.count >= 6 else { return nil }
    let spsCount = Int(record[5] & 0x1F)
    if spsCount >= 1, record.count >= 8 {
      let length = (Int(record[6]) << 8) | Int(record[7])
      if length > 1, record.count >= 8 + length {
        if let config = parseAvcSps(Array(record[8..<(8 + length)])) {
          return config
        }
      }
    }
    // No usable SPS: the record's own header still names profile and level.
    return avcConfig(
      profileIdc: Int(record[1]), constraints: Int(record[2]), levelIdc: Int(record[3]),
      bitDepth: avcHighProfileIdcs.contains(Int(record[1])) ? nil : 8)
  }

  /// Parses an H.264 SPS NAL unit, including its one-byte NAL header.
  static func parseAvcSps(_ nal: [UInt8]) -> VideoConfig? {
    let rbsp = unescape(nal, start: 1)
    guard rbsp.count >= 3 else { return nil }
    let profileIdc = Int(rbsp[0])
    var bitDepth: Int? = 8
    if avcHighProfileIdcs.contains(profileIdc) {
      var bits = BitReader(rbsp, startByte: 3)
      bitDepth = nil
      if bits.readUnsignedExpGolomb() != nil,  // seq_parameter_set_id
        let chromaFormatIdc = bits.readUnsignedExpGolomb()
      {
        var ok = true
        if chromaFormatIdc == 3 {
          ok = bits.readBits(1) != nil  // separate_colour_plane_flag
        }
        if ok, let depthMinus8 = bits.readUnsignedExpGolomb() {
          bitDepth = depthMinus8 + 8
        }
      }
    }
    return avcConfig(
      profileIdc: profileIdc, constraints: Int(rbsp[1]), levelIdc: Int(rbsp[2]), bitDepth: bitDepth)
  }

  private static func avcConfig(profileIdc: Int, constraints: Int, levelIdc: Int, bitDepth: Int?)
    -> VideoConfig
  {
    let constraintSet1 = constraints & 0x40 != 0
    let constraintSet3 = constraints & 0x10 != 0
    let profile: String
    switch profileIdc {
    case 66: profile = constraintSet1 ? "constrained_baseline" : "baseline"
    case 77: profile = "main"
    case 88: profile = "extended"
    case 100: profile = "high"
    case 110: profile = "high10"
    case 122: profile = "high422"
    case 244: profile = "high444"
    default: profile = "profile_\(profileIdc)"
    }
    // Level 1b is signalled as level_idc 11 with constraint_set3 in the
    // Baseline, Main and Extended profiles, and as level_idc 9 otherwise.
    let level: Int
    if levelIdc == 9 {
      level = 10
    } else if levelIdc == 11 && constraintSet3 && [66, 77, 88].contains(profileIdc) {
      level = 10
    } else {
      level = levelIdc
    }
    return VideoConfig(profile: profile, levelTimesTen: level, bitDepth: bitDepth)
  }

  /// Parses an `hvcC` atom payload (HEVCDecoderConfigurationRecord).
  ///
  /// Byte 1 holds the profile space, tier and profile idc; byte 12 the level
  /// idc (thirty times the level number); byte 17 the luma bit depth minus 8.
  static func parseHvcC(_ record: [UInt8]) -> VideoConfig? {
    guard record.count >= 13 else { return nil }
    let profileIdc = Int(record[1] & 0x1F)
    let levelIdc = Int(record[12])
    let profile: String
    switch profileIdc {
    case 1: profile = "main"
    case 2: profile = "main10"
    case 3: profile = "main_still_picture"
    case 4: profile = "rext"
    default: profile = "profile_\(profileIdc)"
    }
    var bitDepth: Int?
    if record.count >= 18 {
      bitDepth = Int(record[17] & 0x07) + 8
    } else if profileIdc == 1 || profileIdc == 3 {
      bitDepth = 8
    } else if profileIdc == 2 {
      bitDepth = 10
    }
    return VideoConfig(profile: profile, levelTimesTen: levelIdc / 3, bitDepth: bitDepth)
  }

  /// Maps an MPEG-4 audio object type to the token used on the channel.
  static func aacProfileToken(objectType: Int) -> String {
    switch objectType {
    case 1: return "main"
    case 2: return "lc"
    case 5: return "he"
    case 29: return "he_v2"
    case 23: return "ld"
    case 39: return "eld"
    case 42: return "xhe"
    default: return "aot_\(objectType)"
    }
  }

  /// Removes emulation prevention bytes (`00 00 03` becomes `00 00`).
  private static func unescape(_ nal: [UInt8], start: Int) -> [UInt8] {
    var out = [UInt8]()
    guard nal.count > start else { return out }
    out.reserveCapacity(nal.count - start)
    var zeros = 0
    for index in start..<nal.count {
      let byte = nal[index]
      if zeros >= 2 && byte == 3 {
        zeros = 0
        continue
      }
      out.append(byte)
      zeros = byte == 0 ? zeros + 1 : 0
    }
    return out
  }

  /// Reads bits most-significant first. Returns nil when the data runs out.
  private struct BitReader {
    private let data: [UInt8]
    private var bitPosition: Int

    init(_ data: [UInt8], startByte: Int) {
      self.data = data
      self.bitPosition = startByte * 8
    }

    mutating func readBits(_ count: Int) -> Int? {
      var value = 0
      for _ in 0..<count {
        let byteIndex = bitPosition >> 3
        if byteIndex >= data.count {
          return nil
        }
        let bit = (Int(data[byteIndex]) >> (7 - (bitPosition & 7))) & 1
        value = (value << 1) | bit
        bitPosition += 1
      }
      return value
    }

    mutating func readUnsignedExpGolomb() -> Int? {
      var leadingZeros = 0
      while true {
        guard let bit = readBits(1) else { return nil }
        if bit != 0 {
          break
        }
        leadingZeros += 1
        if leadingZeros > 31 {
          return nil
        }
      }
      if leadingZeros == 0 {
        return 0
      }
      guard let rest = readBits(leadingZeros) else { return nil }
      return (1 << leadingZeros) - 1 + rest
    }
  }
}
