import Foundation

/// A video source: a file on disk, given as an absolute path or a `file://`
/// URL.
///
/// The source is only ever opened for reading. URLs handed out by the
/// document picker are security-scoped; access to them is started when a job
/// or an analysis begins and stopped when it ends ([access]).
final class InputSource {
  /// The file URL AVFoundation opens.
  let url: URL

  /// A short description for error messages.
  var description: String { return url.path }

  private init(url: URL) {
    self.url = url
  }

  /// Builds a source from the channel message, validating its shape.
  static func from(_ input: PlatformInput) throws -> InputSource {
    let value = input.value
    if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      throw NormalizerError.invalidInput("The input is empty.", reason: "empty_input")
    }
    switch input.kind {
    case .filePath:
      guard value.hasPrefix("/") else {
        throw NormalizerError.invalidInput(
          "Not an absolute path: \(value)", reason: "relative_path", details: ["path": value])
      }
      return InputSource(url: URL(fileURLWithPath: value))
    case .fileUrl:
      guard let url = URL(string: value), url.isFileURL, !url.path.isEmpty else {
        throw NormalizerError.invalidInput(
          "Not a file:// URL: \(value)", reason: "not_a_file_url")
      }
      return InputSource(url: url)
    case .contentUri:
      throw NormalizerError.invalidInput(
        "content:// URIs exist on Android only: \(value)", reason: "not_a_file_url")
    }
  }

  /// Starts access to a security-scoped URL and returns the token that ends
  /// it. For ordinary files this does nothing.
  func access() -> SecurityScopedAccess {
    return SecurityScopedAccess(url: url)
  }

  /// Checks that the source exists, is a regular readable file and is not
  /// empty, and returns its size in bytes.
  func requireReadable() throws -> Int64 {
    let path = url.path
    let manager = FileManager.default
    var isDirectory: ObjCBool = false
    guard manager.fileExists(atPath: path, isDirectory: &isDirectory) else {
      throw NormalizerError.invalidInput(
        "The file does not exist: \(path)", reason: "not_found", details: ["path": path])
    }
    if isDirectory.boolValue {
      throw NormalizerError.invalidInput(
        "Not a regular file: \(path)", reason: "not_a_file", details: ["path": path])
    }
    guard manager.isReadableFile(atPath: path) else {
      throw NormalizerError(
        ErrorCode.permissionDenied, "The file cannot be read: \(path)", details: ["path": path])
    }
    let size: Int64
    do {
      let attributes = try manager.attributesOfItem(atPath: path)
      size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
    } catch {
      throw NormalizerError(
        ErrorCode.permissionDenied,
        "The file cannot be read: \(path) (\(error.localizedDescription))",
        details: ["path": path],
        underlying: error)
    }
    if size <= 0 {
      throw NormalizerError.invalidInput(
        "The file is empty: \(path)", reason: "empty", details: ["path": path])
    }
    return size
  }
}

/// Keeps a security-scoped resource accessible until [stop] is called or the
/// token is released.
final class SecurityScopedAccess {
  private let url: URL
  private var active: Bool

  init(url: URL) {
    self.url = url
    // Returns false for URLs that are not security-scoped; that is fine, and
    // in that case there is nothing to stop either.
    self.active = url.startAccessingSecurityScopedResource()
  }

  func stop() {
    if active {
      url.stopAccessingSecurityScopedResource()
      active = false
    }
  }

  deinit {
    stop()
  }
}
