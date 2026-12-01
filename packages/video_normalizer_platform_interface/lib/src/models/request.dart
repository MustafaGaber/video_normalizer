import 'dart:math';

import 'package:meta/meta.dart';

import 'configuration.dart';
import 'enums.dart';
import 'video_input.dart';

final RegExp _validId = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$');
final Random _random = Random();
int _sequence = 0;

/// Returns an id that is unique within this isolate and, in practice, across
/// isolates and app launches: a millisecond timestamp, a per-isolate counter
/// and 32 random bits.
String generateRequestId() {
  final int timestamp = DateTime.now().millisecondsSinceEpoch;
  _sequence = (_sequence + 1) & 0xFFFFFF;
  // Written as a literal: on the web `1 << 32` is 0, because JavaScript
  // shifts are 32-bit.
  final int random = _random.nextInt(0x100000000);
  return 'vn-${timestamp.toRadixString(36)}'
      '-${_sequence.toRadixString(36)}'
      '-${random.toRadixString(36)}';
}

/// One normalization job.
///
/// ```dart
/// final request = VideoNormalizationRequest(
///   input: VideoInput.file(pickedPath),
///   preset: VideoPreset.compatibility,
/// );
/// ```
@immutable
class VideoNormalizationRequest {
  /// Creates a request.
  ///
  /// [id] must be unique among requests that are active at the same time; one
  /// is generated when omitted. It may contain letters, digits, `.`, `_` and
  /// `-`, at most 64 characters, because it becomes part of a file name.
  ///
  /// [configuration] is required when [preset] is [VideoPreset.custom] and
  /// must be omitted otherwise. To adjust a built-in preset, copy its
  /// configuration and pass it with [VideoPreset.custom].
  ///
  /// Throws an [ArgumentError] when the arguments are inconsistent.
  VideoNormalizationRequest({
    String? id,
    required this.input,
    this.preset = VideoPreset.compatibility,
    VideoNormalizationConfiguration? configuration,
    this.skipPolicy = SkipPolicy.skipWhenCompliant,
    this.targetSizeBytes,
    this.metadataPolicy = MetadataPolicy.stripLocation,
    this.destination,
    this.timeout,
  }) : id = id ?? generateRequestId(),
       configuration = _resolveConfiguration(preset, configuration) {
    if (!_validId.hasMatch(this.id)) {
      throw ArgumentError.value(
        this.id,
        'id',
        'must be 1 to 64 characters from [A-Za-z0-9._-] and start with a letter or digit',
      );
    }
    final int? target = targetSizeBytes;
    if (target != null && target <= 0) {
      throw ArgumentError.value(target, 'targetSizeBytes', 'must be positive');
    }
    final Duration? limit = timeout;
    if (limit != null && limit <= Duration.zero) {
      throw ArgumentError.value(limit, 'timeout', 'must be positive');
    }
    final String? path = destination;
    if (path != null && path.isEmpty) {
      throw ArgumentError.value(path, 'destination', 'must not be empty');
    }
  }

  static VideoNormalizationConfiguration _resolveConfiguration(
    VideoPreset preset,
    VideoNormalizationConfiguration? configuration,
  ) {
    if (preset == VideoPreset.custom) {
      if (configuration == null) {
        throw ArgumentError('VideoPreset.custom requires a configuration');
      }
      return configuration;
    }
    if (configuration != null) {
      throw ArgumentError(
        'A configuration can only be combined with VideoPreset.custom; '
        'got VideoPreset.${preset.name}',
      );
    }
    return VideoNormalizationConfiguration.forPreset(preset);
  }

  /// Identifies this request in progress events, cancellation and logs.
  final String id;

  /// The video to normalize.
  final VideoInput input;

  /// The preset the output follows.
  final VideoPreset preset;

  /// The effective output specification: the preset's values, or the
  /// caller's when [preset] is [VideoPreset.custom].
  final VideoNormalizationConfiguration configuration;

  /// Whether compliant sources are skipped.
  final SkipPolicy skipPolicy;

  /// An upper bound for the output size in bytes, or null for none.
  ///
  /// The video bitrate is derived from it. When the target cannot be met at
  /// an acceptable quality, the request fails with `TargetSizeUnreachable`
  /// instead of producing an unusable video.
  final int? targetSizeBytes;

  /// What happens to location and device metadata.
  final MetadataPolicy metadataPolicy;

  /// Where to write the output on Android and iOS: an absolute file path.
  ///
  /// Null (the default) writes to the plugin's directory inside the app's
  /// cache or temporary directory. A destination equal to the source is
  /// rejected; an existing file at the destination is replaced only after
  /// the new output has been validated. Ignored on the web.
  final String? destination;

  /// Cancels the request with `NormalizationTimeout` when it has not finished
  /// after this long. Null (the default) means no limit.
  final Duration? timeout;

  @override
  String toString() =>
      'VideoNormalizationRequest($id, ${input.description}, '
      'preset ${preset.name}, skipPolicy ${skipPolicy.name}, '
      'metadataPolicy ${metadataPolicy.name}'
      '${targetSizeBytes == null ? '' : ', targetSizeBytes $targetSizeBytes'}'
      '${destination == null ? '' : ', destination $destination'}'
      '${timeout == null ? '' : ', timeout $timeout'})';
}
