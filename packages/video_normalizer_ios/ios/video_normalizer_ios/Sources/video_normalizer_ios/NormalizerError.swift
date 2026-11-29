import Foundation

/// The stable error codes shared with Android and the Dart side.
///
/// They are documented in docs/ERRORS.md. A code that is not in this list
/// must never cross the channel.
enum ErrorCode {
  static let invalidInput = "invalid_input"
  static let unsupportedContainer = "unsupported_container"
  static let unsupportedVideoCodec = "unsupported_video_codec"
  static let unsupportedAudioCodec = "unsupported_audio_codec"
  static let encoderConfigurationUnsupported = "encoder_configuration_unsupported"
  static let hdrConversionUnsupported = "hdr_conversion_unsupported"
  static let decoderInitFailed = "decoder_init_failed"
  static let encoderInitFailed = "encoder_init_failed"
  static let transcodingFailed = "transcoding_failed"
  static let audioProcessingFailed = "audio_processing_failed"
  static let muxingFailed = "muxing_failed"
  static let insufficientStorage = "insufficient_storage"
  static let insufficientMemory = "insufficient_memory"
  static let permissionDenied = "permission_denied"
  static let uriAccessFailed = "uri_access_failed"
  static let outputValidationFailed = "output_validation_failed"
  static let cancelled = "cancelled"
  static let `internal` = "internal"
}

/// Values the channel codec can encode: strings, numbers, booleans, and
/// arrays and dictionaries of those.
typealias ErrorDetails = [String: any Sendable]

/// A failure with one of the stable codes of [ErrorCode].
///
/// Every error that reaches Dart is one of these, converted with
/// [toPigeonError]. Anything else is mapped by `ErrorMapper` first.
struct NormalizerError: Error {
  let code: String
  let message: String
  let details: ErrorDetails
  let underlying: Error?

  init(
    _ code: String,
    _ message: String,
    details: ErrorDetails = [:],
    underlying: Error? = nil
  ) {
    self.code = code
    self.message = message
    self.details = details
    self.underlying = underlying
  }

  /// The same error with [extra] merged into its details.
  func adding(details extra: ErrorDetails) -> NormalizerError {
    var merged = details
    for (key, value) in extra {
      merged[key] = value
    }
    return NormalizerError(code, message, details: merged, underlying: underlying)
  }

  /// The form that crosses the channel.
  func toPigeonError() -> VideoNormalizerPigeonError {
    return VideoNormalizerPigeonError(
      code: code,
      message: message,
      details: details.isEmpty ? nil : details
    )
  }

  /// Shorthand for the most common failure.
  static func invalidInput(_ message: String, reason: String, details: ErrorDetails = [:])
    -> NormalizerError
  {
    var all = details
    all["reason"] = reason
    return NormalizerError(ErrorCode.invalidInput, message, details: all)
  }

  static func cancelled(requestId: String) -> NormalizerError {
    return NormalizerError(
      ErrorCode.cancelled,
      "The request \(requestId) was cancelled.",
      details: ["requestId": requestId]
    )
  }
}
