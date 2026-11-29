import Foundation

/// A [ByteSource] over an open file, for the MP4 box scanner.
final class FileByteSource: ByteSource {
  private let handle: FileHandle
  let size: Int64

  init(url: URL) throws {
    let opened = try FileHandle(forReadingFrom: url)
    let end = (try? opened.seekToEnd()) ?? 0
    handle = opened
    size = Int64(end)
  }

  func read(at position: Int64, length: Int) -> [UInt8] {
    guard position >= 0, position < size, length > 0 else { return [] }
    do {
      try handle.seek(toOffset: UInt64(position))
      let data = try handle.read(upToCount: length) ?? Data()
      return [UInt8](data)
    } catch {
      return []
    }
  }

  func close() {
    try? handle.close()
  }

  deinit {
    try? handle.close()
  }
}
