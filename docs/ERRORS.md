# Errors

Every failure is a `VideoNormalizationException`. The hierarchy is sealed, each
subclass has one stable `code`, and the same codes are produced on every
platform. Native code maps each failure to one of these codes; a code outside
this list reaching Dart is treated as a bug and becomes `internal` with the
offending code recorded in `details['unknownCode']`.

```dart
try {
  final result = await VideoNormalizer.instance.normalize(request);
} on NormalizationCancelled {
  // the user changed their mind
} on InsufficientStorage catch (e) {
  showMessage('Free up ${e.details?['requiredBytes']} bytes and try again');
} on HdrConversionUnsupported {
  // offer HdrFallback.passThrough, or ask for another recording
} on VideoNormalizationException catch (e) {
  report(e.code, e.message, e.details); // every error has these
}
```

Every exception carries:

| Field | Meaning |
|---|---|
| `code` | Stable, machine-readable identifier (below) |
| `message` | English description, including the native error text |
| `platform` | `android`, `ios`, `web`, or `dart` when raised before the platform was involved |
| `details` | Structured extras, for example `reason`, `nativeErrorCode`, `requiredBytes` |
| `cause` | The underlying error object, when there is one |
| `recoverable` | Whether trying again may succeed without changing the input or configuration |

## Codes

| Code | Class | Raised when | Recoverable |
|---|---|---|---|
| `invalid_input` | `InvalidInput` | The source is missing, unreadable, empty, truncated, has no video track or no duration; or the destination equals the source. Raised during analysis, before any codec exists. | no |
| `unsupported_container` | `UnsupportedContainer` | The platform cannot read the source's container | no |
| `unsupported_video_codec` | `UnsupportedVideoCodec` | The platform cannot decode the source's video | no |
| `unsupported_audio_codec` | `UnsupportedAudioCodec` | The platform cannot decode the source's audio | no |
| `encoder_configuration_unsupported` | `EncoderConfigurationUnsupported` | The resolved settings were rejected by the live encoder, before any decoding started. The output configuration is never replaced by another one to make the request succeed. | no |
| `hdr_conversion_unsupported` | `HdrConversionUnsupported` | The source is HDR and this device has no tone-mapping path. `HdrFallback.passThrough` is the explicit opt-in to continue anyway. | no |
| `decoder_init_failed` | `DecoderInitFailed` | A decoder could not be created at run time | yes |
| `encoder_init_failed` | `EncoderInitFailed` | An encoder could not be created at run time | yes |
| `transcoding_failed` | `TranscodingFailed` | Decoding, frame processing or encoding failed part-way through | yes |
| `audio_processing_failed` | `AudioProcessingFailed` | Audio decoding, resampling or encoding failed | yes |
| `muxing_failed` | `MuxingFailed` | Writing the MP4 container failed, or the validated file could not be moved to its final name | yes |
| `insufficient_storage` | `InsufficientStorage` | The free-space pre-check failed (1.5 × the estimated output is required), or the device ran out of space while writing | yes |
| `insufficient_memory` | `InsufficientMemory` | The device or the browser tab ran out of memory | yes |
| `permission_denied` | `PermissionDenied` | Access to the file or URI was refused | yes |
| `uri_access_failed` | `UriAccessFailed` | A content URI or security-scoped URL could not be opened | yes |
| `browser_capability_missing` | `BrowserCapabilityError` | The browser lacks something the web implementation needs. Raised before any processing starts; `missing` lists what. | no |
| `worker_init_failed` | `WorkerInitFailed` | The web worker could not be started | yes |
| `target_size_unreachable` | `TargetSizeUnreachable` | The requested target size cannot be met at an acceptable quality; `smallestAchievableBytes` says what can be | no |
| `output_validation_failed` | `OutputValidationFailed` | The produced file does not match the resolved settings. It was deleted; `mismatches` lists each differing field with its expected and actual value. On Android, `details['fastStart']` says why the index could not be moved to the front, and `details['engineFallback']` what Media3 changed on its own, when either is the cause. | no |
| `cancelled` | `NormalizationCancelled` | `cancel(id)` was called | yes |
| `timeout` | `NormalizationTimeout` | The request's `timeout` elapsed; the job was cancelled and cleaned up | yes |
| `internal` | `InternalError` | Anything unmapped. Always a bug worth reporting; `details['stackTrace']` holds the native stack, which is also logged. | no |

## `invalid_input` reasons

`details['reason']` narrows `invalid_input` down:

| Reason | Meaning |
|---|---|
| `not_found` | The file does not exist |
| `not_a_file` | The path is a directory or a special file |
| `empty` | The file has zero bytes |
| `truncated` | A box in the file claims more bytes than the file holds: the copy or download was interrupted |
| `not_a_video` | The platform's demuxer could not open the data |
| `no_video_track` | The file has no video track |
| `zero_duration` | No track reports a duration |
| `relative_path`, `not_a_file_url`, `not_a_content_uri`, `empty_input` | The input string has the wrong shape |
| `destination_is_source`, `relative_destination`, `destination_is_directory`, `no_parent` | The destination is unusable. The source is never overwritten. |
| `duplicate_request_id` | Another request with this id is active in the same process |

## Android: how Media3 errors are mapped

`ErrorMapper.kt` maps every `ExportException.errorCode`:

| Media3 `ERROR_CODE_…` | Code |
|---|---|
| `IO_FILE_NOT_FOUND`, `IO_UNSPECIFIED`, `IO_READ_POSITION_OUT_OF_RANGE` | `invalid_input` |
| `IO_NO_PERMISSION` | `permission_denied` |
| `IO_NETWORK_*`, `IO_BAD_HTTP_STATUS`, `IO_INVALID_HTTP_CONTENT_TYPE`, `IO_CLEARTEXT_NOT_PERMITTED` | `uri_access_failed` |
| `DECODER_INIT_FAILED` | `decoder_init_failed` |
| `DECODING_FAILED` | `transcoding_failed`, or `audio_processing_failed` for an audio codec. For a video decoder whose declared capabilities do not cover the source (10-bit HEVC, the frame size, the size at the source's frame rate): `unsupported_video_codec`, with what is missing in `details['reason']` |
| `DECODING_FORMAT_UNSUPPORTED` | `unsupported_video_codec`, `unsupported_audio_codec`, or `hdr_conversion_unsupported` for an HDR source whose error text names HDR or tone mapping |
| `ENCODER_INIT_FAILED` | `encoder_init_failed` |
| `ENCODING_FAILED` | `transcoding_failed`, or `audio_processing_failed` for an audio codec |
| `ENCODING_FORMAT_UNSUPPORTED` | `encoder_configuration_unsupported` |
| `VIDEO_FRAME_PROCESSING_FAILED` | `transcoding_failed`, or `hdr_conversion_unsupported` as above |
| `AUDIO_PROCESSING_FAILED` | `audio_processing_failed` |
| `MUXING_FAILED`, `MUXING_TIMEOUT`, `MUXING_APPEND` | `muxing_failed` |
| `UNSPECIFIED`, `FAILED_RUNTIME_CHECK`, anything else | `internal` |

Two causes override the table wherever they appear in the cause chain:
`OutOfMemoryError` becomes `insufficient_memory`, and an `ENOSPC` I/O error
becomes `insufficient_storage`. The Media3 error code, its name, the full
message chain and the codec involved are always in `details`
(`nativeErrorCode`, `nativeErrorName`, `nativeMessage`, `codec`).

## Warnings are not errors

A successful result may carry `VideoNormalizationWarning`s. They exist so that
nothing is ever substituted silently:

| Code | Meaning |
|---|---|
| `encoder_level_lowered` | The encoder does not support the requested H.264 level; its highest lower level was used |
| `h264_level_declaration_corrected` | Web: the browser's encoder declared a higher H.264 level than requested; the stream was checked against the requested level's limits and its declaration set to that level (D-058) |
| `rotation_metadata_used` | The encoder rejected the upright portrait size; the video was encoded in landscape with rotation metadata and still plays upright |
| `hdr_not_tone_mapped` | HDR was encoded without tone mapping because `HdrFallback.passThrough` was requested and no tone-mapping path exists |
| `downscaled_for_target_size` | The resolution was lowered by one tier to reach the target size |
| `target_size_exceeded` | The output is larger than the target; encoder rate control is approximate |
| `output_larger_than_source` | The output is more than 1 % larger than the source |
| `audio_passthrough_unavailable` | Compliant audio had to be re-encoded |
| `metadata_not_fully_removable` | Some metadata could not be removed on this platform |

## Programming errors

Misuse of the API is reported with Dart's ordinary error types, synchronously,
because no input could make the call valid:

* `ArgumentError` — an invalid `VideoNormalizationConfiguration`, an id with
  characters that cannot be part of a file name, a configuration combined with
  a non-custom preset.
* `StateError` — `normalize()` with an id that is already active.
* `RangeError` — `setMaxConcurrentJobs()` with a value other than 1 or 2.
* `UnsupportedError` — `VideoOutput.objectUrl()` or `download()` outside the
  web.
