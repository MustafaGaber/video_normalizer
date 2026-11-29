import 'package:meta/meta.dart';

/// The base of every error this package reports.
///
/// The hierarchy is sealed: a `switch` over an exception can be exhaustive.
/// Each subclass has one stable [code]; the same codes are produced by the
/// Android, iOS and web implementations.
///
/// ```dart
/// try {
///   await VideoNormalizer.instance.normalize(request);
/// } on NormalizationCancelled {
///   // the user changed their mind
/// } on InsufficientStorage catch (e) {
///   showMessage('Free up space and try again');
/// } on VideoNormalizationException catch (e) {
///   report(e.code, e.message, e.details);
/// }
/// ```
@immutable
sealed class VideoNormalizationException implements Exception {
  /// Creates an exception.
  const VideoNormalizationException(
    this.message, {
    this.platform,
    this.details,
    this.cause,
  });

  /// Creates the exception that belongs to [code].
  ///
  /// An unknown [code] yields an [InternalError] whose details record it,
  /// because a platform reporting a code outside the documented set is a bug.
  factory VideoNormalizationException.fromCode(
    String code, {
    String? message,
    String? platform,
    Map<String, Object?>? details,
    Object? cause,
  }) {
    final String text = message ?? code;
    switch (code) {
      case InvalidInput.errorCode:
        return InvalidInput(
          text,
          platform: platform,
          details: details,
          cause: cause,
        );
      case UnsupportedContainer.errorCode:
        return UnsupportedContainer(
          text,
          platform: platform,
          details: details,
          cause: cause,
        );
      case UnsupportedVideoCodec.errorCode:
        return UnsupportedVideoCodec(
          text,
          platform: platform,
          details: details,
          cause: cause,
        );
      case UnsupportedAudioCodec.errorCode:
        return UnsupportedAudioCodec(
          text,
          platform: platform,
          details: details,
          cause: cause,
        );
      case EncoderConfigurationUnsupported.errorCode:
        return EncoderConfigurationUnsupported(
          text,
          platform: platform,
          details: details,
          cause: cause,
        );
      case HdrConversionUnsupported.errorCode:
        return HdrConversionUnsupported(
          text,
          platform: platform,
          details: details,
          cause: cause,
        );
      case DecoderInitFailed.errorCode:
        return DecoderInitFailed(
          text,
          platform: platform,
          details: details,
          cause: cause,
        );
      case EncoderInitFailed.errorCode:
        return EncoderInitFailed(
          text,
          platform: platform,
          details: details,
          cause: cause,
        );
      case TranscodingFailed.errorCode:
        return TranscodingFailed(
          text,
          platform: platform,
          details: details,
          cause: cause,
        );
      case AudioProcessingFailed.errorCode:
        return AudioProcessingFailed(
          text,
          platform: platform,
          details: details,
          cause: cause,
        );
      case MuxingFailed.errorCode:
        return MuxingFailed(
          text,
          platform: platform,
          details: details,
          cause: cause,
        );
      case InsufficientStorage.errorCode:
        return InsufficientStorage(
          text,
          platform: platform,
          details: details,
          cause: cause,
        );
      case InsufficientMemory.errorCode:
        return InsufficientMemory(
          text,
          platform: platform,
          details: details,
          cause: cause,
        );
      case PermissionDenied.errorCode:
        return PermissionDenied(
          text,
          platform: platform,
          details: details,
          cause: cause,
        );
      case UriAccessFailed.errorCode:
        return UriAccessFailed(
          text,
          platform: platform,
          details: details,
          cause: cause,
        );
      case BrowserCapabilityError.errorCode:
        return BrowserCapabilityError(
          text,
          platform: platform,
          details: details,
          cause: cause,
        );
      case WorkerInitFailed.errorCode:
        return WorkerInitFailed(
          text,
          platform: platform,
          details: details,
          cause: cause,
        );
      case TargetSizeUnreachable.errorCode:
        return TargetSizeUnreachable(
          text,
          smallestAchievableBytes: _asInt(details?['smallestAchievableBytes']),
          platform: platform,
          details: details,
          cause: cause,
        );
      case OutputValidationFailed.errorCode:
        return OutputValidationFailed(
          text,
          platform: platform,
          details: details,
          cause: cause,
        );
      case NormalizationCancelled.errorCode:
        return NormalizationCancelled(
          text,
          platform: platform,
          details: details,
          cause: cause,
        );
      case NormalizationTimeout.errorCode:
        return NormalizationTimeout(
          text,
          platform: platform,
          details: details,
          cause: cause,
        );
      case InternalError.errorCode:
        return InternalError(
          text,
          platform: platform,
          details: details,
          cause: cause,
        );
    }
    return InternalError(
      'Unknown error code "$code": $text',
      platform: platform,
      details: <String, Object?>{...?details, 'unknownCode': code},
      cause: cause,
    );
  }

  /// Every code a platform may report, in documentation order.
  static const List<String> allCodes = <String>[
    InvalidInput.errorCode,
    UnsupportedContainer.errorCode,
    UnsupportedVideoCodec.errorCode,
    UnsupportedAudioCodec.errorCode,
    EncoderConfigurationUnsupported.errorCode,
    HdrConversionUnsupported.errorCode,
    DecoderInitFailed.errorCode,
    EncoderInitFailed.errorCode,
    TranscodingFailed.errorCode,
    AudioProcessingFailed.errorCode,
    MuxingFailed.errorCode,
    InsufficientStorage.errorCode,
    InsufficientMemory.errorCode,
    PermissionDenied.errorCode,
    UriAccessFailed.errorCode,
    BrowserCapabilityError.errorCode,
    WorkerInitFailed.errorCode,
    TargetSizeUnreachable.errorCode,
    OutputValidationFailed.errorCode,
    NormalizationCancelled.errorCode,
    NormalizationTimeout.errorCode,
    InternalError.errorCode,
  ];

  /// A stable, machine-readable identifier such as `invalid_input`.
  String get code;

  /// A human-readable description in English.
  final String message;

  /// `android`, `ios`, `web`, or `dart` for errors raised before the platform
  /// was involved. Null when unknown.
  final String? platform;

  /// Additional structured information, for example the native error code.
  final Map<String, Object?>? details;

  /// The underlying error, when there is one.
  final Object? cause;

  /// Whether trying again may succeed without changing the input or the
  /// configuration, for example after freeing storage.
  bool get recoverable;

  @override
  String toString() {
    final StringBuffer buffer = StringBuffer('$runtimeType($code');
    if (platform != null) {
      buffer.write(', $platform');
    }
    buffer.write('): $message');
    if (details != null && details!.isNotEmpty) {
      buffer.write(' $details');
    }
    return buffer.toString();
  }
}

int? _asInt(Object? value) =>
    value is int ? value : (value is num ? value.toInt() : null);

/// The file is missing, unreadable, empty, has no duration, or is not a video.
final class InvalidInput extends VideoNormalizationException {
  /// Creates the exception.
  const InvalidInput(
    super.message, {
    super.platform,
    super.details,
    super.cause,
  });

  /// The stable code of this error.
  static const String errorCode = 'invalid_input';

  @override
  String get code => errorCode;

  @override
  bool get recoverable => false;
}

/// The platform cannot read the source's container.
final class UnsupportedContainer extends VideoNormalizationException {
  /// Creates the exception.
  const UnsupportedContainer(
    super.message, {
    super.platform,
    super.details,
    super.cause,
  });

  /// The stable code of this error.
  static const String errorCode = 'unsupported_container';

  @override
  String get code => errorCode;

  @override
  bool get recoverable => false;
}

/// The platform cannot decode the source's video codec.
final class UnsupportedVideoCodec extends VideoNormalizationException {
  /// Creates the exception.
  const UnsupportedVideoCodec(
    super.message, {
    super.platform,
    super.details,
    super.cause,
  });

  /// The stable code of this error.
  static const String errorCode = 'unsupported_video_codec';

  @override
  String get code => errorCode;

  @override
  bool get recoverable => false;
}

/// The platform cannot decode the source's audio codec.
final class UnsupportedAudioCodec extends VideoNormalizationException {
  /// Creates the exception.
  const UnsupportedAudioCodec(
    super.message, {
    super.platform,
    super.details,
    super.cause,
  });

  /// The stable code of this error.
  static const String errorCode = 'unsupported_audio_codec';

  @override
  String get code => errorCode;

  @override
  bool get recoverable => false;
}

/// The resolved settings were rejected by the live encoder.
///
/// Raised before any decoding starts. The output configuration is never
/// replaced by a different one to make the request succeed.
final class EncoderConfigurationUnsupported
    extends VideoNormalizationException {
  /// Creates the exception.
  const EncoderConfigurationUnsupported(
    super.message, {
    super.platform,
    super.details,
    super.cause,
  });

  /// The stable code of this error.
  static const String errorCode = 'encoder_configuration_unsupported';

  @override
  String get code => errorCode;

  @override
  bool get recoverable => false;
}

/// The source is HDR and this device has no way to tone-map it to SDR.
///
/// `HdrFallback.passThrough` is the explicit opt-in to continue anyway.
final class HdrConversionUnsupported extends VideoNormalizationException {
  /// Creates the exception.
  const HdrConversionUnsupported(
    super.message, {
    super.platform,
    super.details,
    super.cause,
  });

  /// The stable code of this error.
  static const String errorCode = 'hdr_conversion_unsupported';

  @override
  String get code => errorCode;

  @override
  bool get recoverable => false;
}

/// A decoder could not be created at run time.
final class DecoderInitFailed extends VideoNormalizationException {
  /// Creates the exception.
  const DecoderInitFailed(
    super.message, {
    super.platform,
    super.details,
    super.cause,
  });

  /// The stable code of this error.
  static const String errorCode = 'decoder_init_failed';

  @override
  String get code => errorCode;

  @override
  bool get recoverable => true;
}

/// An encoder could not be created at run time.
final class EncoderInitFailed extends VideoNormalizationException {
  /// Creates the exception.
  const EncoderInitFailed(
    super.message, {
    super.platform,
    super.details,
    super.cause,
  });

  /// The stable code of this error.
  static const String errorCode = 'encoder_init_failed';

  @override
  String get code => errorCode;

  @override
  bool get recoverable => true;
}

/// Decoding, frame processing or encoding failed part-way through.
final class TranscodingFailed extends VideoNormalizationException {
  /// Creates the exception.
  const TranscodingFailed(
    super.message, {
    super.platform,
    super.details,
    super.cause,
  });

  /// The stable code of this error.
  static const String errorCode = 'transcoding_failed';

  @override
  String get code => errorCode;

  @override
  bool get recoverable => true;
}

/// Audio decoding, resampling or encoding failed part-way through.
final class AudioProcessingFailed extends VideoNormalizationException {
  /// Creates the exception.
  const AudioProcessingFailed(
    super.message, {
    super.platform,
    super.details,
    super.cause,
  });

  /// The stable code of this error.
  static const String errorCode = 'audio_processing_failed';

  @override
  String get code => errorCode;

  @override
  bool get recoverable => true;
}

/// Writing the MP4 container failed.
final class MuxingFailed extends VideoNormalizationException {
  /// Creates the exception.
  const MuxingFailed(
    super.message, {
    super.platform,
    super.details,
    super.cause,
  });

  /// The stable code of this error.
  static const String errorCode = 'muxing_failed';

  @override
  String get code => errorCode;

  @override
  bool get recoverable => true;
}

/// There is not enough free storage for the output.
///
/// Raised by a check before processing starts (1.5 times the estimated output
/// size is required) or when the device runs out of space while writing.
final class InsufficientStorage extends VideoNormalizationException {
  /// Creates the exception.
  const InsufficientStorage(
    super.message, {
    super.platform,
    super.details,
    super.cause,
  });

  /// The stable code of this error.
  static const String errorCode = 'insufficient_storage';

  @override
  String get code => errorCode;

  @override
  bool get recoverable => true;
}

/// The device or the browser tab ran out of memory.
final class InsufficientMemory extends VideoNormalizationException {
  /// Creates the exception.
  const InsufficientMemory(
    super.message, {
    super.platform,
    super.details,
    super.cause,
  });

  /// The stable code of this error.
  static const String errorCode = 'insufficient_memory';

  @override
  String get code => errorCode;

  @override
  bool get recoverable => true;
}

/// Access to the file or URI was refused.
final class PermissionDenied extends VideoNormalizationException {
  /// Creates the exception.
  const PermissionDenied(
    super.message, {
    super.platform,
    super.details,
    super.cause,
  });

  /// The stable code of this error.
  static const String errorCode = 'permission_denied';

  @override
  String get code => errorCode;

  @override
  bool get recoverable => true;
}

/// A content URI or security-scoped URL could not be opened.
final class UriAccessFailed extends VideoNormalizationException {
  /// Creates the exception.
  const UriAccessFailed(
    super.message, {
    super.platform,
    super.details,
    super.cause,
  });

  /// The stable code of this error.
  static const String errorCode = 'uri_access_failed';

  @override
  String get code => errorCode;

  @override
  bool get recoverable => true;
}

/// The browser lacks something the web implementation requires.
///
/// Raised before any processing starts. `details['missing']` lists the
/// missing capabilities.
final class BrowserCapabilityError extends VideoNormalizationException {
  /// Creates the exception.
  const BrowserCapabilityError(
    super.message, {
    super.platform,
    super.details,
    super.cause,
  });

  /// The stable code of this error.
  static const String errorCode = 'browser_capability_missing';

  @override
  String get code => errorCode;

  @override
  bool get recoverable => false;

  /// The names of the missing capabilities.
  List<String> get missing {
    final Object? value = details?['missing'];
    return value is List
        ? value.whereType<String>().toList(growable: false)
        : const <String>[];
  }
}

/// The web worker could not be started.
final class WorkerInitFailed extends VideoNormalizationException {
  /// Creates the exception.
  const WorkerInitFailed(
    super.message, {
    super.platform,
    super.details,
    super.cause,
  });

  /// The stable code of this error.
  static const String errorCode = 'worker_init_failed';

  @override
  String get code => errorCode;

  @override
  bool get recoverable => true;
}

/// The requested target file size cannot be met at an acceptable quality.
final class TargetSizeUnreachable extends VideoNormalizationException {
  /// Creates the exception.
  const TargetSizeUnreachable(
    super.message, {
    this.smallestAchievableBytes,
    super.platform,
    super.details,
    super.cause,
  });

  /// The stable code of this error.
  static const String errorCode = 'target_size_unreachable';

  /// The smallest output size, in bytes, that the quality floor allows.
  final int? smallestAchievableBytes;

  @override
  String get code => errorCode;

  @override
  bool get recoverable => false;
}

/// The produced file does not match the resolved settings. It was deleted.
///
/// `details['mismatches']` maps each differing field to its expected and
/// actual value.
final class OutputValidationFailed extends VideoNormalizationException {
  /// Creates the exception.
  const OutputValidationFailed(
    super.message, {
    super.platform,
    super.details,
    super.cause,
  });

  /// The stable code of this error.
  static const String errorCode = 'output_validation_failed';

  @override
  String get code => errorCode;

  @override
  bool get recoverable => false;

  /// The differing fields, each with `expected` and `actual`.
  Map<String, Object?> get mismatches {
    final Object? value = details?['mismatches'];
    if (value is Map) {
      return value.map(
        (Object? key, Object? v) => MapEntry<String, Object?>('$key', v),
      );
    }
    return const <String, Object?>{};
  }
}

/// The request was cancelled by the caller.
final class NormalizationCancelled extends VideoNormalizationException {
  /// Creates the exception.
  const NormalizationCancelled(
    super.message, {
    super.platform,
    super.details,
    super.cause,
  });

  /// The stable code of this error.
  static const String errorCode = 'cancelled';

  @override
  String get code => errorCode;

  @override
  bool get recoverable => true;
}

/// The request's `timeout` elapsed. The job was cancelled and cleaned up.
final class NormalizationTimeout extends VideoNormalizationException {
  /// Creates the exception.
  const NormalizationTimeout(
    super.message, {
    super.platform,
    super.details,
    super.cause,
  });

  /// The stable code of this error.
  static const String errorCode = 'timeout';

  @override
  String get code => errorCode;

  @override
  bool get recoverable => true;
}

/// Anything that could not be mapped to a more specific error. Always a bug
/// worth reporting; `details` carries the native error and stack.
final class InternalError extends VideoNormalizationException {
  /// Creates the exception.
  const InternalError(
    super.message, {
    super.platform,
    super.details,
    super.cause,
  });

  /// The stable code of this error.
  static const String errorCode = 'internal';

  @override
  String get code => errorCode;

  @override
  bool get recoverable => false;
}
