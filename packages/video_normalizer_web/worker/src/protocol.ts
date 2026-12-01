// The messages exchanged between the Dart side and the worker.
// Every field is JSON-compatible except the Blobs.

/** What analysis found. Field names and tokens match Dart's `VideoInfo`. */
export interface MediaInfo {
  container: string | null;
  majorBrand: string | null;
  isFastStart: boolean | null;
  durationUs: number | null;
  fileSize: number | null;
  videoTrackCount: number | null;
  audioTrackCount: number | null;
  otherTrackCount: number | null;
  videoCodec: string | null;
  videoCodecRaw: string | null;
  videoProfile: string | null;
  videoLevel: number | null;
  width: number | null;
  height: number | null;
  rotationDegrees: number | null;
  frameRate: number | null;
  averageFrameRate: number | null;
  videoBitrate: number | null;
  bitDepth: number | null;
  colorPrimaries: string | null;
  colorTransfer: string | null;
  colorRange: string | null;
  hdrFormat: string | null;
  hasAudio: boolean | null;
  audioCodec: string | null;
  audioCodecRaw: string | null;
  audioProfile: string | null;
  audioSampleRate: number | null;
  audioChannels: number | null;
  audioBitrate: number | null;
  hasLocationMetadata: boolean | null;
  hasDeviceMetadata: boolean | null;
  /** Not part of `VideoInfo`: the exact number of video samples, when known. */
  videoFrameCount: number | null;
}

export interface AudioSettings {
  mode: 'none' | 'passthrough' | 'encode';
  sampleRate: number | null;
  channels: number | null;
  bitrate: number | null;
}

export interface TranscodeSettings {
  width: number;
  height: number;
  videoBitrate: number;
  /** `baseline`, `main` or `high`. */
  profile: string;
  /** The level times ten: 31 for Level 3.1. */
  level: number;
  keyframeIntervalSeconds: number;
  frameRateMode: 'keep' | 'decimate' | 'cap';
  decimationFactor: number;
  frameRateCap: number | null;
  /** The frame rate the output is expected to have; the encoder's `framerate`. */
  expectedFrameRate: number;
  sourceIsHdr: boolean;
  /** `fail` or `passThrough`. */
  hdrFallback: string;
}

export interface InspectRequest {
  type: 'inspect';
  blob: Blob;
}

export interface RunRequest {
  type: 'run';
  blob: Blob;
  action: 'remux' | 'transcode';
  settings: TranscodeSettings | null;
  audio: AudioSettings;
  stripLocationMetadata: boolean;
}

export interface CancelRequest {
  type: 'cancel';
}

export type Request = InspectRequest | RunRequest | CancelRequest;

/** Counters that let a test verify that nothing was leaked. */
export interface RunStatistics {
  videoFramesDecoded: number;
  videoFramesEncoded: number;
  videoFramesDropped: number;
  videoPacketsWritten: number;
  audioSamplesDecoded: number;
  audioPacketsWritten: number;
  /** Decoded frames and audio samples that were obtained but not closed. Must be 0. */
  openVideoFrames: number;
  openAudioSamples: number;
  /** Whether frames went through an OffscreenCanvas (scaling, rotation, HDR). */
  usedCanvas: boolean;
  /** The configuration passed to `VideoEncoder.configure`, when one was used. */
  videoEncoderConfig: Record<string, unknown> | null;
  audioEncoderConfig: Record<string, unknown> | null;
  /** The highest `performance.memory.usedJSHeapSize` seen in the worker, or null. */
  peakJsHeapBytes: number | null;
  indexBytes: number | null;
  mediabunnyVersion: string;
}

export type Response =
  | { type: 'ready' }
  | { type: 'inspected'; info: MediaInfo }
  | { type: 'progress'; stage: string; fraction: number | null }
  | { type: 'done'; blob: Blob; info: MediaInfo; sourceFrameCount: number | null; warnings: { code: string; message: string }[]; statistics: RunStatistics }
  | { type: 'error'; code: string; message: string; details: Record<string, unknown> };
