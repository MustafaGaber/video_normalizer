// This file uses the Swift standard library only, on purpose: it can be
// type-checked and unit tested on any platform that has a Swift compiler.
// Reading from a file is in FileByteSource.swift.

/// Random-access bytes. Lets the scanner run on files and, in tests, on
/// arrays.
protocol ByteSource {
  var size: Int64 { get }

  /// Reads up to [length] bytes at [position]. The result is shorter when
  /// the data ends first, and empty when [position] is past the end.
  func read(at position: Int64, length: Int) -> [UInt8]
}

/// A [ByteSource] over bytes in memory.
struct ArrayByteSource: ByteSource {
  let bytes: [UInt8]

  var size: Int64 { return Int64(bytes.count) }

  func read(at position: Int64, length: Int) -> [UInt8] {
    guard position >= 0, position < Int64(bytes.count), length > 0 else { return [] }
    let start = Int(position)
    let end = min(bytes.count, start + length)
    return Array(bytes[start..<end])
  }
}

/// Sample-table totals of one track, read from `stsz` and `mdhd`.
struct TrackSampleStats: Equatable {
  /// `vide`, `soun`, or another handler type.
  let handlerType: String
  let sampleCount: Int64
  let totalSampleBytes: Int64
  let timescale: Int64
  let durationInTimescale: Int64

  var durationUs: Int64? {
    guard timescale > 0, durationInTimescale > 0 else { return nil }
    return durationInTimescale * 1_000_000 / timescale
  }

  /// The exact average bitrate of the track's samples, in bits per second.
  var bitrate: Int64? {
    guard let duration = durationUs, totalSampleBytes > 0 else { return nil }
    return totalSampleBytes * 8 * 1_000_000 / duration
  }
}

/// What the box structure of a file says, without touching any media data.
struct ContainerScan {
  /// `mp4`, `mov`, `3gp`, `webm`, `matroska`, or nil when unrecognised.
  var container: String?
  var majorBrand: String?
  var compatibleBrands: [String] = []
  var moovOffset: Int64?
  var mdatOffset: Int64?
  var isFragmented = false
  /// Metadata entries that reveal where the video was recorded.
  var locationEntries: [String] = []
  /// Metadata entries that identify the recording device or its software.
  var deviceEntries: [String] = []
  var tracks: [TrackSampleStats] = []
  var topLevelBoxes: [String] = []
  /// Whether a top-level box claims more bytes than the file holds, which
  /// means the file was cut short (an interrupted copy or download).
  var isTruncated = false

  /// Whether `moov` precedes the media data; nil outside ISO BMFF.
  var isFastStart: Bool? {
    guard let moov = moovOffset else { return nil }
    guard let mdat = mdatOffset else { return isFragmented ? true : nil }
    return moov < mdat
  }

  var hasLocationMetadata: Bool { return !locationEntries.isEmpty }
  var hasDeviceMetadata: Bool { return !deviceEntries.isEmpty }

  func firstTrack(_ handlerType: String) -> TrackSampleStats? {
    return tracks.first { $0.handlerType == handlerType }
  }
}

/// Reads the box structure of an ISO base media file (MP4, MOV, 3GP).
///
/// It answers questions AVFoundation does not answer directly: whether the
/// index precedes the media data (fast-start), which brand the file declares,
/// whether location or device metadata is present in any of the places
/// cameras put it, the exact number and size of each track's samples, and
/// whether the file was cut short. Only box headers and a few small boxes are
/// read; media data is never touched, so the cost does not depend on the file
/// size.
///
/// This is a line-by-line port of the Android implementation
/// (`Mp4BoxScanner.kt`), so that both platforms agree on every answer.
enum Mp4BoxScanner {
  private static let maxBoxesPerLevel = 4096
  private static let maxSmallBoxBytes: Int64 = 1 << 20
  private static let tableChunkBytes = 64 * 1024

  private static let ebmlMagic: [UInt8] = [0x1A, 0x45, 0xDF, 0xA3]
  private static let xmpUuid: [UInt8] = [
    0xBE, 0x7A, 0xCF, 0xCB, 0x97, 0xA9, 0x42, 0xE8, 0x9C, 0x71, 0x99, 0x94, 0x91, 0xE3, 0xAF, 0xAC,
  ]

  private static let topLevelTypes: Set<String> = [
    "ftyp", "styp", "moov", "mdat", "free", "skip", "wide", "pnot", "sidx", "moof", "mfra", "uuid",
    "meta",
  ]
  private static let metaChildTypes: Set<String> = [
    "hdlr", "keys", "ilst", "mhdr", "free", "skip", "xml ", "dinf", "iloc",
  ]

  // "\u{A9}" is the copyright sign that starts QuickTime user-data types.
  private static let locationBoxes: Set<String> = ["\u{A9}xyz", "loci"]
  private static let deviceBoxes: Set<String> = ["\u{A9}mak", "\u{A9}mod", "\u{A9}swr", "XMP_"]
  private static let deviceKeys: Set<String> = [
    "com.apple.quicktime.make",
    "com.apple.quicktime.model",
    "com.apple.quicktime.software",
    "com.android.manufacturer",
    "com.android.model",
    "com.android.version",
  ]

  /// Whether a QuickTime metadata key reveals a location.
  static func isLocationKey(_ key: String) -> Bool {
    return key.hasPrefix("com.apple.quicktime.location")
  }

  /// Whether a QuickTime metadata key identifies the device or its software.
  static func isDeviceKey(_ key: String) -> Bool {
    return deviceKeys.contains(key)
  }

  private struct Box {
    let type: String
    let start: Int64
    let headerSize: Int
    /// The end of the box, clamped to its parent.
    let end: Int64
    /// Where the box ends according to its own header.
    let declaredEnd: Int64

    var bodyStart: Int64 { return start + Int64(headerSize) }
    var bodySize: Int64 { return end - bodyStart }
  }

  /// Scans [source]. Never throws for malformed input; it returns what it
  /// could read.
  static func scan(_ source: ByteSource) -> ContainerScan {
    var scan = ContainerScan()
    let magic = source.read(at: 0, length: 64)
    if magic.count >= 4, Array(magic[0..<4]) == ebmlMagic {
      // The document type follows within the first few dozen bytes.
      scan.container = contains(magic, Array("webm".utf8)) ? "webm" : "matroska"
      return scan
    }
    scan.container = scanTopLevel(source, &scan)
    return scan
  }

  private static func scanTopLevel(_ source: ByteSource, _ scan: inout ContainerScan) -> String? {
    var recognised = false
    forEachBox(source, start: 0, end: source.size) { box in
      if scan.topLevelBoxes.isEmpty && !topLevelTypes.contains(box.type) {
        return false  // Not an ISO base media file.
      }
      recognised = true
      scan.topLevelBoxes.append(box.type)
      if box.declaredEnd > source.size {
        scan.isTruncated = true
      }
      switch box.type {
      case "ftyp":
        readBrands(source, box, &scan)
      case "moov":
        if scan.moovOffset == nil {
          scan.moovOffset = box.start
          scanMoov(source, box, &scan)
        }
      case "mdat":
        if scan.mdatOffset == nil {
          scan.mdatOffset = box.start
        }
      case "moof":
        scan.isFragmented = true
      case "uuid":
        if isXmpUuid(source, box) {
          scan.deviceEntries.append("uuid:xmp")
        }
      default:
        break
      }
      return true
    }
    if !recognised {
      return nil
    }
    guard let brand = scan.majorBrand else {
      return scan.moovOffset != nil ? "mov" : nil
    }
    if brand == "qt  " {
      return "mov"
    }
    if brand.hasPrefix("3gp") || brand.hasPrefix("3g2") {
      return "3gp"
    }
    return "mp4"
  }

  private static func readBrands(_ source: ByteSource, _ box: Box, _ scan: inout ContainerScan) {
    let length = Int(min(box.bodySize, 4096))
    if length < 8 {
      return
    }
    let bytes = source.read(at: box.bodyStart, length: length)
    if bytes.count < 8 {
      return
    }
    scan.majorBrand = fourCc(bytes, 0)
    var offset = 8
    while offset + 4 <= bytes.count {
      scan.compatibleBrands.append(fourCc(bytes, offset))
      offset += 4
    }
  }

  private static func scanMoov(_ source: ByteSource, _ moov: Box, _ scan: inout ContainerScan) {
    forEachBox(source, start: moov.bodyStart, end: moov.end) { box in
      switch box.type {
      case "udta":
        scanUserData(source, box, &scan)
      case "meta":
        scanMeta(source, box, &scan)
      case "trak":
        scanTrack(source, box, &scan)
      case "mvex":
        scan.isFragmented = true
      case "uuid":
        if isXmpUuid(source, box) {
          scan.deviceEntries.append("uuid:xmp")
        }
      default:
        break
      }
      return true
    }
  }

  private static func scanUserData(_ source: ByteSource, _ udta: Box, _ scan: inout ContainerScan)
  {
    forEachBox(source, start: udta.bodyStart, end: udta.end) { box in
      if locationBoxes.contains(box.type) {
        scan.locationEntries.append("udta:\(box.type)")
      } else if deviceBoxes.contains(box.type) {
        scan.deviceEntries.append("udta:\(box.type)")
      } else if box.type == "meta" {
        scanMeta(source, box, &scan)
      }
      return true
    }
  }

  /// `meta` is a full box (four bytes of version and flags) in ISO files but
  /// a plain container in QuickTime files. The first child tells which.
  private static func scanMeta(_ source: ByteSource, _ meta: Box, _ scan: inout ContainerScan) {
    let probe = source.read(at: meta.bodyStart, length: 8)
    if probe.count < 8 {
      return
    }
    let childrenStart =
      metaChildTypes.contains(fourCc(probe, 4)) ? meta.bodyStart : meta.bodyStart + 4
    forEachBox(source, start: childrenStart, end: meta.end) { box in
      switch box.type {
      case "keys":
        readKeys(source, box, &scan)
      case "ilst":
        forEachBox(source, start: box.bodyStart, end: box.end) { item in
          if locationBoxes.contains(item.type) {
            scan.locationEntries.append("ilst:\(item.type)")
          } else if deviceBoxes.contains(item.type) {
            scan.deviceEntries.append("ilst:\(item.type)")
          }
          return true
        }
      default:
        break
      }
      return true
    }
  }

  private static func readKeys(_ source: ByteSource, _ keys: Box, _ scan: inout ContainerScan) {
    if keys.bodySize < 8 || keys.bodySize > maxSmallBoxBytes {
      return
    }
    let length = Int(keys.bodySize)
    let bytes = source.read(at: keys.bodyStart, length: length)
    if bytes.count < length {
      return
    }
    let count = uint32(bytes, 4)
    var offset = 8
    var index: Int64 = 0
    while index < count && offset + 8 <= length {
      let entrySize = Int(uint32(bytes, offset))
      if entrySize < 8 || offset + entrySize > length {
        break
      }
      let key = String(decoding: bytes[(offset + 8)..<(offset + entrySize)], as: UTF8.self)
      if isLocationKey(key) {
        scan.locationEntries.append("keys:\(key)")
      } else if isDeviceKey(key) {
        scan.deviceEntries.append("keys:\(key)")
      }
      offset += entrySize
      index += 1
    }
  }

  private static func scanTrack(_ source: ByteSource, _ trak: Box, _ scan: inout ContainerScan) {
    var handler: String?
    var timescale: Int64 = 0
    var duration: Int64 = 0
    var sampleCount: Int64 = 0
    var sampleBytes: Int64 = 0
    forEachBox(source, start: trak.bodyStart, end: trak.end) { level1 in
      if level1.type != "mdia" {
        return true
      }
      forEachBox(source, start: level1.bodyStart, end: level1.end) { mdia in
        switch mdia.type {
        case "mdhd":
          let bytes = source.read(at: mdia.bodyStart, length: Int(min(36, mdia.bodySize)))
          if bytes.count >= 20 && bytes[0] == 0 {
            timescale = uint32(bytes, 12)
            duration = uint32(bytes, 16)
          } else if bytes.count >= 32 && bytes[0] == 1 {
            timescale = uint32(bytes, 20)
            duration = uint64(bytes, 24)
          }
        case "hdlr":
          let bytes = source.read(at: mdia.bodyStart, length: 12)
          if bytes.count == 12 {
            handler = fourCc(bytes, 8)
          }
        case "minf":
          forEachBox(source, start: mdia.bodyStart, end: mdia.end) { minf in
            if minf.type == "stbl" {
              forEachBox(source, start: minf.bodyStart, end: minf.end) { stbl in
                if stbl.type == "stsz", let sizes = readSampleSizes(source, stbl) {
                  sampleCount = sizes.count
                  sampleBytes = sizes.total
                } else if stbl.type == "stz2", let sizes = readCompactSampleSizes(source, stbl) {
                  sampleCount = sizes.count
                  sampleBytes = sizes.total
                }
                return true
              }
            }
            return true
          }
        default:
          break
        }
        return true
      }
      return true
    }
    guard let type = handler else {
      return
    }
    scan.tracks.append(
      TrackSampleStats(
        handlerType: type,
        sampleCount: sampleCount,
        totalSampleBytes: sampleBytes,
        timescale: timescale,
        durationInTimescale: duration))
  }

  /// Returns the sample count and the sum of all sample sizes of an `stsz` box.
  private static func readSampleSizes(_ source: ByteSource, _ stsz: Box) -> (
    count: Int64, total: Int64
  )? {
    if stsz.bodySize < 12 {
      return nil
    }
    let header = source.read(at: stsz.bodyStart, length: 12)
    if header.count < 12 {
      return nil
    }
    let uniformSize = uint32(header, 4)
    let count = uint32(header, 8)
    if uniformSize != 0 {
      return (count, uniformSize * count)
    }
    let tableBytes = count * 4
    if tableBytes > stsz.bodySize - 12 {
      return nil
    }
    var total: Int64 = 0
    var position = stsz.bodyStart + 12
    var remaining = tableBytes
    while remaining > 0 {
      let length = Int(min(remaining, Int64(tableChunkBytes)))
      let chunk = source.read(at: position, length: length)
      if chunk.count < length {
        return nil
      }
      var offset = 0
      while offset + 4 <= length {
        total += uint32(chunk, offset)
        offset += 4
      }
      position += Int64(length)
      remaining -= Int64(length)
    }
    return (count, total)
  }

  /// As [readSampleSizes], for the compact `stz2` variant.
  private static func readCompactSampleSizes(_ source: ByteSource, _ stz2: Box) -> (
    count: Int64, total: Int64
  )? {
    if stz2.bodySize < 12 {
      return nil
    }
    let header = source.read(at: stz2.bodyStart, length: 12)
    if header.count < 12 {
      return nil
    }
    let fieldSize = Int(header[7])
    let count = uint32(header, 8)
    let tableBytes: Int64
    switch fieldSize {
    case 4:
      tableBytes = (count + 1) / 2
    case 8:
      tableBytes = count
    case 16:
      tableBytes = count * 2
    default:
      return nil
    }
    if tableBytes > stz2.bodySize - 12 || tableBytes > maxSmallBoxBytes * 16 {
      return nil
    }
    let table = source.read(at: stz2.bodyStart + 12, length: Int(tableBytes))
    if table.count < Int(tableBytes) {
      return nil
    }
    var total: Int64 = 0
    for index in 0..<Int(count) {
      switch fieldSize {
      case 4:
        let byte = Int(table[index / 2])
        total += Int64(index % 2 == 0 ? byte >> 4 : byte & 0x0F)
      case 8:
        total += Int64(table[index])
      default:
        total += Int64((Int(table[index * 2]) << 8) | Int(table[index * 2 + 1]))
      }
    }
    return (count, total)
  }

  private static func isXmpUuid(_ source: ByteSource, _ box: Box) -> Bool {
    if box.bodySize < 16 {
      return false
    }
    return source.read(at: box.bodyStart, length: 16) == xmpUuid
  }

  /// Calls [visit] for each box between [start] and [end] until it returns
  /// false, the data ends, or a header is malformed.
  private static func forEachBox(
    _ source: ByteSource, start: Int64, end: Int64, _ visit: (Box) -> Bool
  ) {
    let limit = min(end, source.size)
    var position = start
    var visited = 0
    while position + 8 <= limit && visited < maxBoxesPerLevel {
      let header = source.read(at: position, length: 8)
      if header.count < 8 {
        return
      }
      var size = uint32(header, 0)
      let type = fourCc(header, 4)
      var headerSize = 8
      if size == 1 {
        let large = source.read(at: position + 8, length: 8)
        if large.count < 8 {
          return
        }
        size = uint64(large, 0)
        headerSize = 16
      } else if size == 0 {
        size = limit - position  // The box extends to the end of its parent.
      }
      if size < Int64(headerSize) {
        return
      }
      // A box that claims to be longer than its parent is truncated; clamp
      // it so that its position is still recorded.
      let declaredEnd = position &+ size
      let boxEnd = min(declaredEnd, limit)
      if !visit(
        Box(type: type, start: position, headerSize: headerSize, end: boxEnd, declaredEnd: declaredEnd))
      {
        return
      }
      if boxEnd <= position || declaredEnd <= position {
        return
      }
      position = declaredEnd
      visited += 1
    }
  }

  /// Four bytes as text. Box types are Latin-1: the copyright sign that
  /// starts QuickTime user-data types is the single byte 0xA9.
  private static func fourCc(_ bytes: [UInt8], _ offset: Int) -> String {
    var text = ""
    for byte in bytes[offset..<(offset + 4)] {
      text.unicodeScalars.append(Unicode.Scalar(byte))
    }
    return text
  }

  /// Whether [needle] occurs in [haystack].
  private static func contains(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
    guard !needle.isEmpty, haystack.count >= needle.count else { return false }
    for start in 0...(haystack.count - needle.count)
    where Array(haystack[start..<(start + needle.count)]) == needle {
      return true
    }
    return false
  }

  private static func uint32(_ bytes: [UInt8], _ offset: Int) -> Int64 {
    return (Int64(bytes[offset]) << 24) | (Int64(bytes[offset + 1]) << 16)
      | (Int64(bytes[offset + 2]) << 8) | Int64(bytes[offset + 3])
  }

  /// Reads eight bytes as a signed 64-bit value. A value with the top bit
  /// set is not a size any real file has; it comes out negative and is
  /// rejected by the callers' range checks.
  private static func uint64(_ bytes: [UInt8], _ offset: Int) -> Int64 {
    let high = UInt64(bitPattern: uint32(bytes, offset))
    let low = UInt64(bitPattern: uint32(bytes, offset + 4))
    return Int64(bitPattern: (high << 32) | low)
  }
}
