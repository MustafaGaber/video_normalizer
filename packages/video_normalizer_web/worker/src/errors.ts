/** The error codes shared with the Dart side (`VideoNormalizationException`). */
export type ErrorCode =
  | 'invalid_input'
  | 'unsupported_container'
  | 'unsupported_video_codec'
  | 'unsupported_audio_codec'
  | 'encoder_configuration_unsupported'
  | 'hdr_conversion_unsupported'
  | 'decoder_init_failed'
  | 'encoder_init_failed'
  | 'transcoding_failed'
  | 'audio_processing_failed'
  | 'muxing_failed'
  | 'insufficient_memory'
  | 'output_validation_failed'
  | 'cancelled'
  | 'internal';

export type Details = Record<string, unknown>;

/** An error that already carries the code the Dart side will report. */
export class NormalizerError extends Error {
  readonly code: ErrorCode;
  readonly details: Details;

  constructor(code: ErrorCode, message: string, details: Details = {}) {
    super(message);
    this.name = 'NormalizerError';
    this.code = code;
    this.details = details;
  }
}

/** Describes any thrown value in a way that survives `postMessage`. */
export function describeError(error: unknown): { name: string; message: string; stack?: string } {
  if (error instanceof Error) {
    return { name: error.name, message: error.message, stack: error.stack };
  }
  return { name: 'unknown', message: String(error) };
}

/**
 * Converts anything thrown inside the worker into a [NormalizerError].
 *
 * [fallback] is the code of the stage in which the error surfaced; it is used
 * when the error itself says nothing more specific.
 */
export function toNormalizerError(error: unknown, fallback: ErrorCode, stage: string): NormalizerError {
  if (error instanceof NormalizerError) return error;
  const described = describeError(error);
  const text = `${described.name}: ${described.message}`;
  let code = fallback;
  if (described.name === 'QuotaExceededError' || /out of memory|allocation failed|Array buffer allocation/i.test(text)) {
    code = 'insufficient_memory';
  }
  return new NormalizerError(code, `${stage} failed: ${text}`, {
    stage,
    errorName: described.name,
    errorMessage: described.message,
    stack: described.stack,
  });
}
