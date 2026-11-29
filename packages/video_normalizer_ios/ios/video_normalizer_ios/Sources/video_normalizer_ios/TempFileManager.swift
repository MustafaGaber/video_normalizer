import Foundation

/// Where a job writes: a partial file while working, renamed when validated.
struct OutputFiles {
  /// Written while the job runs. Never exposed to the caller.
  let partial: URL
  /// The name the output gets once it has passed validation.
  let final: URL
  /// Whether the output lives in the plugin's own directory.
  let managed: Bool
}

/// Owns the plugin's directory inside the app's temporary directory and
/// decides where each job writes.
///
/// A job always writes to `<name>.part.mp4` and renames it to `<name>.mp4`
/// only after validation, so a partially written file is never visible under
/// a name the caller receives. (The partial name keeps the `.mp4` extension
/// because `AVAssetWriter` and `AVAssetExportSession` look at it.)
enum TempFileManager {
  static let directoryName = "video_normalizer"
  static let fileExtension = "mp4"
  static let partialMarker = ".part"

  /// `NSTemporaryDirectory()/video_normalizer`.
  static var directory: URL {
    return URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
      .appendingPathComponent(directoryName, isDirectory: true)
  }

  /// Resolves the files for [requestId], creating the directory if needed.
  ///
  /// - Parameters:
  ///   - destination: a caller-supplied absolute path, or nil for the managed
  ///     directory.
  ///   - source: the input, which must never be overwritten.
  static func outputFor(requestId: String, destination: String?, source: InputSource) throws
    -> OutputFiles
  {
    guard let destination = destination else {
      try ensureDirectory(directory)
      return OutputFiles(
        partial: directory.appendingPathComponent("\(requestId)\(partialMarker).\(fileExtension)"),
        final: directory.appendingPathComponent("\(requestId).\(fileExtension)"),
        managed: true)
    }

    guard destination.hasPrefix("/") else {
      throw NormalizerError.invalidInput(
        "The destination is not an absolute path: \(destination)",
        reason: "relative_destination", details: ["destination": destination])
    }
    let final = URL(fileURLWithPath: destination)
    if sameFile(source.url, final) {
      throw NormalizerError.invalidInput(
        "The destination is the source file; the source is never overwritten: \(destination)",
        reason: "destination_is_source", details: ["destination": destination])
    }
    var isDirectory: ObjCBool = false
    if FileManager.default.fileExists(atPath: final.path, isDirectory: &isDirectory),
      isDirectory.boolValue
    {
      throw NormalizerError.invalidInput(
        "The destination is a directory: \(destination)",
        reason: "destination_is_directory", details: ["destination": destination])
    }
    let parent = final.deletingLastPathComponent()
    try ensureDirectory(parent)
    let name = final.deletingPathExtension().lastPathComponent
    return OutputFiles(
      partial: parent.appendingPathComponent("\(name)\(partialMarker).\(fileExtension)"),
      final: final,
      managed: false)
  }

  /// Free bytes on the volume that holds [url], or nil when the system does
  /// not say.
  static func availableBytes(at url: URL) -> Int64? {
    let directory = url.deletingLastPathComponent()
    if let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
      let capacity = values.volumeAvailableCapacityForImportantUsage, capacity > 0
    {
      return capacity
    }
    if let attributes = try? FileManager.default.attributesOfFileSystem(forPath: directory.path),
      let free = attributes[.systemFreeSize] as? NSNumber
    {
      return free.int64Value
    }
    return nil
  }

  /// Whether [url] lives directly inside the managed directory.
  static func isManaged(_ url: URL) -> Bool {
    return url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path
      == directory.standardizedFileURL.resolvingSymlinksInPath().path
  }

  /// Deletes every file in the managed directory except those in [keep].
  /// Returns the number of files removed.
  static func cleanup(keep: Set<String>) -> Int {
    let manager = FileManager.default
    guard
      let files = try? manager.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: [.isRegularFileKey], options: [])
    else {
      return 0
    }
    let protectedPaths = Set(keep.map { canonicalPath($0) })
    var removed = 0
    for file in files {
      let isRegular = (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile
      if isRegular != true {
        continue
      }
      if protectedPaths.contains(canonicalPath(file.path)) {
        continue
      }
      if (try? manager.removeItem(at: file)) != nil {
        removed += 1
      }
    }
    return removed
  }

  static func canonicalPath(_ path: String) -> String {
    return URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
  }

  private static func ensureDirectory(_ directory: URL) throws {
    do {
      try FileManager.default.createDirectory(
        at: directory, withIntermediateDirectories: true, attributes: nil)
    } catch {
      throw NormalizerError(
        ErrorCode.permissionDenied,
        "The output directory cannot be created: \(directory.path)",
        details: ["directory": directory.path], underlying: error)
    }
  }

  private static func sameFile(_ a: URL, _ b: URL) -> Bool {
    return canonicalPath(a.path) == canonicalPath(b.path)
  }
}
