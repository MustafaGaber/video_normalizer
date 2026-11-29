import AVFoundation
import Foundation
import os.log

/// Maps every failure to one of the stable codes in [ErrorCode].
///
/// No error may reach Dart unmapped: a code the Dart side does not know is a
/// bug. The classification follows the Android `ErrorMapper` wherever
/// AVFoundation has an equivalent of a Media3 error code.
enum ErrorMapper {
  /// Where in the pipeline a failure happened. It decides how an error that
  /// AVFoundation does not classify itself is reported.
  enum Stage {
    case analysis
    case reading
    case writing
    case remuxing
    case finalizing
  }

  private static let log = OSLog(subsystem: "video_normalizer", category: "errors")

  static func map(_ error: Error?, stage: Stage, sourceIsHdr: Bool = false) -> NormalizerError {
    guard let error = error else {
      return NormalizerError(
        defaultCode(for: stage), "The operation failed without an error from AVFoundation.",
        details: ["stage": name(of: stage)])
    }
    if let already = error as? NormalizerError {
      return already
    }
    let nsError = error as NSError
    var details: ErrorDetails = [
      "nativeDomain": nsError.domain,
      "nativeErrorCode": nsError.code,
      "nativeMessage": describe(nsError),
      "stage": name(of: stage),
    ]
    let code = classify(nsError, stage: stage, sourceIsHdr: sourceIsHdr)
    if code == ErrorCode.internal {
      let stack = Thread.callStackSymbols.joined(separator: "\n")
      details["stackTrace"] = stack
      os_log("Unmapped error: %{public}@\n%{public}@", log: log, type: .error, describe(nsError), stack)
    }
    return NormalizerError(code, describe(nsError), details: details, underlying: error)
  }

  private static func classify(_ error: NSError, stage: Stage, sourceIsHdr: Bool) -> String {
    // The underlying error often says more than the wrapper AVFoundation
    // puts around it (disk full, out of memory).
    if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
      let inner = classifyKnown(underlying)
      if let inner = inner {
        return inner
      }
    }
    if let known = classifyKnown(error) {
      return known
    }
    if error.domain == AVFoundationErrorDomain {
      switch error.code {
      case AVError.Code.fileFormatNotRecognized.rawValue, AVError.Code.fileFailedToParse.rawValue,
        AVError.Code.invalidSourceMedia.rawValue:
        return stage == .analysis ? ErrorCode.invalidInput : ErrorCode.unsupportedContainer
      case AVError.Code.decoderNotFound.rawValue:
        return ErrorCode.unsupportedVideoCodec
      case AVError.Code.decoderTemporarilyUnavailable.rawValue:
        return ErrorCode.decoderInitFailed
      case AVError.Code.decodeFailed.rawValue, AVError.Code.undecodableMediaData.rawValue:
        return ErrorCode.transcodingFailed
      case AVError.Code.encoderNotFound.rawValue, AVError.Code.encoderTemporarilyUnavailable.rawValue:
        return ErrorCode.encoderInitFailed
      case AVError.Code.unsupportedOutputSettings.rawValue:
        return ErrorCode.encoderConfigurationUnsupported
      case AVError.Code.invalidVideoComposition.rawValue:
        return sourceIsHdr ? ErrorCode.hdrConversionUnsupported : ErrorCode.transcodingFailed
      case AVError.Code.contentIsProtected.rawValue, AVError.Code.applicationIsNotAuthorized.rawValue,
        AVError.Code.contentIsNotAuthorized.rawValue:
        return ErrorCode.permissionDenied
      case AVError.Code.exportFailed.rawValue, AVError.Code.fileAlreadyExists.rawValue,
        AVError.Code.invalidOutputURLPathExtension.rawValue,
        AVError.Code.fileTypeDoesNotSupportSampleReferences.rawValue,
        AVError.Code.incompatibleAsset.rawValue:
        return ErrorCode.muxingFailed
      default:
        break
      }
    }
    return defaultCode(for: stage)
  }

  /// Errors whose meaning does not depend on the stage.
  private static func classifyKnown(_ error: NSError) -> String? {
    if error.domain == AVFoundationErrorDomain {
      switch error.code {
      case AVError.Code.diskFull.rawValue: return ErrorCode.insufficientStorage
      case AVError.Code.outOfMemory.rawValue: return ErrorCode.insufficientMemory
      default: return nil
      }
    }
    if error.domain == NSCocoaErrorDomain {
      switch error.code {
      case NSFileWriteOutOfSpaceError: return ErrorCode.insufficientStorage
      case NSFileReadNoPermissionError, NSFileWriteNoPermissionError: return ErrorCode.permissionDenied
      case NSFileNoSuchFileError, NSFileReadNoSuchFileError: return ErrorCode.invalidInput
      default: return nil
      }
    }
    if error.domain == NSPOSIXErrorDomain {
      switch error.code {
      case Int(ENOSPC): return ErrorCode.insufficientStorage
      case Int(ENOMEM): return ErrorCode.insufficientMemory
      case Int(EACCES), Int(EPERM): return ErrorCode.permissionDenied
      case Int(ENOENT): return ErrorCode.invalidInput
      default: return nil
      }
    }
    return nil
  }

  private static func defaultCode(for stage: Stage) -> String {
    switch stage {
    case .analysis: return ErrorCode.invalidInput
    case .reading: return ErrorCode.transcodingFailed
    case .writing: return ErrorCode.transcodingFailed
    case .remuxing, .finalizing: return ErrorCode.muxingFailed
    }
  }

  private static func name(of stage: Stage) -> String {
    switch stage {
    case .analysis: return "analysis"
    case .reading: return "reading"
    case .writing: return "writing"
    case .remuxing: return "remuxing"
    case .finalizing: return "finalizing"
    }
  }

  private static func describe(_ error: NSError) -> String {
    var text = "\(error.domain) \(error.code): \(error.localizedDescription)"
    if let reason = error.localizedFailureReason {
      text += " \(reason)"
    }
    var depth = 0
    var current = error.userInfo[NSUnderlyingErrorKey] as? NSError
    while let underlying = current, depth < 4 {
      text += " | \(underlying.domain) \(underlying.code): \(underlying.localizedDescription)"
      current = underlying.userInfo[NSUnderlyingErrorKey] as? NSError
      depth += 1
    }
    return text
  }

  /// An error for a state that should be impossible. Always logged with the
  /// native stack, as docs/ERRORS.md promises for `internal`.
  static func internalError(_ message: String) -> NormalizerError {
    let stack = Thread.callStackSymbols.joined(separator: "\n")
    os_log("Internal error: %{public}@\n%{public}@", log: log, type: .error, message, stack)
    return NormalizerError(ErrorCode.internal, message, details: ["stackTrace": stack])
  }
}
