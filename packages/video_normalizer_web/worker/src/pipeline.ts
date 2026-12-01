// Runs one job: remux or transcode, move the index to the front, read the
// result back. Everything here runs inside the dedicated worker.

import {
  AudioSampleSink,
  AudioSampleSource,
  EncodedAudioPacketSource,
  EncodedPacket,
  EncodedPacketSink,
  EncodedVideoPacketSource,
  Mp4OutputFormat,
  Output,
  StreamTarget,
  VideoSampleSink,
  type AudioSample,
  type InputAudioTrack,
  type StreamTargetChunk,
  type VideoSample,
} from 'mediabunny';

import { openSource, type OpenedSource } from './analyze.ts';
import { BlobSink } from './blob_sink.ts';
import { avcCodecString } from './codec_config.ts';
import { NormalizerError, toNormalizerError, type ErrorCode } from './errors.ts';
import { moveIndexToFront } from './faststart.ts';
import { FrameSelector, TrackSynchronizer } from './frames.ts';
import { levelLimits, levelViolation, parseSps, readAvcRecord, setInBandLevel, setRecordLevel } from './sps.ts';
import type { AudioSettings, MediaInfo, RunRequest, RunStatistics, TranscodeSettings } from './protocol.ts';

declare const __MEDIABUNNY_VERSION__: string;

const OUTPUT_CHUNK_BYTES = 4 * 1024 * 1024;
const PROGRESS_INTERVAL_MS = 250;
/** Frames waiting inside the encoder before the decoder is slowed down. */
const MAX_ENCODE_QUEUE = 4;
/** Encoded packets waiting for the muxer before the encoder is slowed down. */
const MAX_PENDING_WRITES = 16;
export const AAC_LC_CODEC = 'mp4a.40.2';
/** What every transcoded output is: BT.709, limited range. */
const BT709: VideoColorSpaceInit = { primaries: 'bt709', transfer: 'bt709', matrix: 'bt709', fullRange: false };

export interface RunContext {
  isCancelled(): boolean;
  progress(stage: string, fraction: number | null): void;
}

export interface RunResult {
  blob: Blob;
  info: MediaInfo;
  /** The number of video samples in the source, when its index says. */
  sourceFrameCount: number | null;
  warnings: { code: string; message: string }[];
  statistics: RunStatistics;
}

/** The exact configuration handed to `VideoEncoder`. */
export function videoEncoderConfig(settings: TranscodeSettings): VideoEncoderConfig {
  return {
    codec: avcCodecString(settings.profile, settings.level),
    width: settings.width,
    height: settings.height,
    bitrate: settings.videoBitrate,
    bitrateMode: 'variable',
    framerate: settings.expectedFrameRate,
    latencyMode: 'quality',
    hardwareAcceleration: 'no-preference',
    avc: { format: 'avc' },
  };
}

/** The configuration `AudioEncoder` must accept for [audio]. */
export function audioEncoderConfig(audio: AudioSettings): AudioEncoderConfig {
  return {
    codec: AAC_LC_CODEC,
    sampleRate: audio.sampleRate ?? 48000,
    numberOfChannels: audio.channels ?? 2,
    bitrate: audio.bitrate ?? 128000,
  };
}

function cancelled(): NormalizerError {
  return new NormalizerError('cancelled', 'The job was cancelled.');
}

function heapBytes(): number | null {
  const memory = (performance as unknown as { memory?: { usedJSHeapSize?: number } }).memory;
  return typeof memory?.usedJSHeapSize === 'number' ? memory.usedJSHeapSize : null;
}

class Job {
  private readonly request: RunRequest;
  private readonly context: RunContext;
  private readonly statistics: RunStatistics = {
    videoFramesDecoded: 0,
    videoFramesEncoded: 0,
    videoFramesDropped: 0,
    videoPacketsWritten: 0,
    audioSamplesDecoded: 0,
    audioPacketsWritten: 0,
    openVideoFrames: 0,
    openAudioSamples: 0,
    usedCanvas: false,
    videoEncoderConfig: null,
    audioEncoderConfig: null,
    peakJsHeapBytes: null,
    indexBytes: null,
    mediabunnyVersion: __MEDIABUNNY_VERSION__,
  };
  private readonly synchronizer = new TrackSynchronizer(1);
  private readonly sink = new BlobSink();
  private readonly warnings: { code: string; message: string }[] = [];
  private failure: NormalizerError | null = null;
  private lastProgressAt = 0;
  private lastFraction = 0;
  private durationSeconds = 1;
  private stage = 'preparing';

  constructor(request: RunRequest, context: RunContext) {
    this.request = request;
    this.context = context;
  }

  /** Records the first failure and lets every waiting producer wind down. */
  private fail(error: unknown, fallback: ErrorCode, stage: string): void {
    this.failure ??= toNormalizerError(error, fallback, stage);
    this.synchronizer.releaseAll();
  }

  private get stopping(): boolean {
    if (this.failure === null && this.context.isCancelled()) this.fail(cancelled(), 'cancelled', 'cancel');
    return this.failure !== null;
  }

  private reportProgress(timestampSeconds: number): void {
    const now = performance.now();
    if (now - this.lastProgressAt < PROGRESS_INTERVAL_MS) return;
    this.lastProgressAt = now;
    const heap = heapBytes();
    if (heap !== null) this.statistics.peakJsHeapBytes = Math.max(this.statistics.peakJsHeapBytes ?? 0, heap);
    const fraction = Math.min(1, Math.max(this.lastFraction, timestampSeconds / this.durationSeconds));
    this.lastFraction = fraction;
    this.context.progress(this.stage, fraction);
  }

  async run(): Promise<RunResult> {
    const { request, context } = this;
    context.progress('preparing', null);
    const source = await openSource(request.blob);
    let output: Output | null = null;
    try {
      this.durationSeconds = Math.max(source.endTimestamp - source.startTimestamp, 1e-6);
      const transcoding = request.action === 'transcode';
      const settings = request.settings;
      if (transcoding && settings === null) {
        throw new NormalizerError('internal', 'A transcode job arrived without settings.');
      }
      await this.checkBeforeStart(source, transcoding ? settings : null);
      if (this.stopping) throw this.failure!;

      const writable = new WritableStream<StreamTargetChunk>({
        write: (chunk) => {
          this.sink.write(chunk.data, chunk.position);
        },
      });
      output = new Output({
        format: new Mp4OutputFormat({ fastStart: false }),
        target: new StreamTarget(writable, { chunked: true, chunkSize: OUTPUT_CHUNK_BYTES }),
      });

      const videoSource = new EncodedVideoPacketSource('avc');
      // Transcoded frames are upright; a remux keeps the source's orientation.
      output.addVideoTrack(videoSource, transcoding ? { rotation: 0 } : { rotation: source.info.rotationDegrees as 0 | 90 | 180 | 270 });
      this.synchronizer.declare('video');

      const audioTrack = request.audio.mode === 'none' ? null : source.audioTrack;
      let audioPump: (() => Promise<void>) | null = null;
      if (audioTrack && request.audio.mode === 'passthrough') {
        const audioSource = new EncodedAudioPacketSource('aac');
        output.addAudioTrack(audioSource);
        audioPump = () => this.copyAudio(audioTrack, audioSource, source.startTimestamp);
      } else if (audioTrack && request.audio.mode === 'encode') {
        const config = audioEncoderConfig(request.audio);
        const audioSource = new AudioSampleSource({
          codec: 'aac',
          fullCodecString: AAC_LC_CODEC,
          bitrate: config.bitrate,
          transform: { numberOfChannels: config.numberOfChannels, sampleRate: config.sampleRate },
          onEncoderConfig: (used) => {
            this.statistics.audioEncoderConfig = { ...used } as Record<string, unknown>;
          },
          onEncodedPacket: () => {
            this.statistics.audioPacketsWritten++;
          },
        });
        output.addAudioTrack(audioSource);
        audioPump = () => this.encodeAudio(audioTrack, audioSource, source.startTimestamp);
      }
      if (audioPump) this.synchronizer.declare('audio');

      await output.start();
      this.stage = transcoding ? 'transcoding' : 'remuxing';
      context.progress(this.stage, 0);

      const videoPump = transcoding
        ? this.transcodeVideo(source, settings!, videoSource)
        : this.copyVideo(source, videoSource);
      await Promise.all([
        videoPump.finally(() => this.synchronizer.close('video')),
        audioPump ? audioPump().finally(() => this.synchronizer.close('audio')) : Promise.resolve(),
      ]);
      if (this.stopping) throw this.failure!;

      context.progress('finalizing', null);
      try {
        await output.finalize();
      } catch (error) {
        throw toNormalizerError(error, 'muxing_failed', 'finalizing');
      }
      const written = this.sink.toBlob('video/mp4');
      this.sink.clear();
      const relocated = await moveIndexToFront(written);
      this.statistics.indexBytes = relocated.indexBytes;
      if (this.stopping) throw this.failure!;

      context.progress('validating', null);
      let info: MediaInfo;
      try {
        const reopened = await openSource(relocated.blob);
        info = reopened.info;
        reopened.input.dispose();
      } catch (error) {
        const reason = error instanceof Error ? error.message : String(error);
        throw new NormalizerError('output_validation_failed', `The output cannot be read back: ${reason}`, {
          mismatches: { readable: { expected: true, actual: reason } },
        });
      }
      const heap = heapBytes();
      if (heap !== null) this.statistics.peakJsHeapBytes = Math.max(this.statistics.peakJsHeapBytes ?? 0, heap);
      return {
        blob: relocated.blob,
        info,
        sourceFrameCount: source.info.videoFrameCount,
        warnings: this.warnings,
        statistics: this.statistics,
      };
    } catch (error) {
      this.sink.clear();
      if (output && output.state !== 'finalized' && output.state !== 'canceled') {
        await output.cancel().catch(() => undefined);
      }
      throw this.failure ?? toNormalizerError(error, 'internal', this.stage);
    } finally {
      source.input.dispose();
    }
  }

  /**
   * Confirms decoders and encoders against the live browser before any
   * decoding starts. Nothing is substituted: an unsupported combination is
   * an error.
   */
  private async checkBeforeStart(source: OpenedSource, settings: TranscodeSettings | null): Promise<void> {
    const { info, videoTrack, audioTrack } = source;
    const audio = this.request.audio;
    if (settings === null) {
      if (info.videoCodec !== 'h264') {
        throw new NormalizerError('internal', `Only H.264 can be copied into the output, not ${info.videoCodec}.`);
      }
    } else {
      const codec = await videoTrack.getCodec();
      const decodable = codec !== null && (await videoTrack.canDecode().catch(() => false));
      if (!decodable) {
        throw new NormalizerError(
          'unsupported_video_codec',
          `This browser cannot decode the source's video (${info.videoCodecRaw ?? info.videoCodec ?? 'unknown codec'}).`,
          { codec: info.videoCodec, codecString: info.videoCodecRaw },
        );
      }
      const config = videoEncoderConfig(settings);
      let supported = false;
      let reason: string | null = null;
      try {
        supported = (await VideoEncoder.isConfigSupported(config)).supported === true;
      } catch (error) {
        reason = String(error);
      }
      if (!supported) {
        throw new NormalizerError(
          'encoder_configuration_unsupported',
          `This browser's H.264 encoder does not accept ${config.codec} at ${config.width}x${config.height}, ` +
            `${config.bitrate} bit/s, ${config.framerate} fps.`,
          { ...config, reason },
        );
      }
      if (settings.sourceIsHdr && typeof OffscreenCanvas === 'undefined' && settings.hdrFallback !== 'passThrough') {
        throw new NormalizerError('hdr_conversion_unsupported', 'HDR input needs OffscreenCanvas, which this browser lacks.');
      }
    }

    if (audio.mode === 'none') return;
    if (audioTrack === null) {
      throw new NormalizerError('unsupported_audio_codec', "The source's audio track cannot be read by this browser.", {
        codec: info.audioCodec,
      });
    }
    if (audio.mode === 'passthrough') {
      if ((await audioTrack.getCodec()) !== 'aac') {
        throw new NormalizerError('internal', `Only AAC can be copied into the output, not ${info.audioCodec}.`);
      }
      return;
    }
    const decodable = (await audioTrack.getCodec()) !== null && (await audioTrack.canDecode().catch(() => false));
    if (!decodable) {
      throw new NormalizerError(
        'unsupported_audio_codec',
        `This browser cannot decode the source's audio (${info.audioCodecRaw ?? info.audioCodec ?? 'unknown codec'}).`,
        { codec: info.audioCodec, codecString: info.audioCodecRaw },
      );
    }
    const config = audioEncoderConfig(audio);
    let supported = false;
    try {
      supported = typeof AudioEncoder !== 'undefined' && (await AudioEncoder.isConfigSupported(config)).supported === true;
    } catch {
      supported = false;
    }
    if (!supported) {
      throw new NormalizerError(
        'encoder_configuration_unsupported',
        `This browser's AAC encoder does not accept ${config.sampleRate} Hz, ${config.numberOfChannels} channel(s), ${config.bitrate} bit/s.`,
        { ...config },
      );
    }
  }

  // ---- video: decode, select, scale, encode ----

  private async transcodeVideo(
    source: OpenedSource,
    settings: TranscodeSettings,
    target: EncodedVideoPacketSource,
  ): Promise<void> {
    const config = videoEncoderConfig(settings);
    this.statistics.videoEncoderConfig = { ...config } as Record<string, unknown>;
    const start = source.startTimestamp;
    const selector = new FrameSelector(settings.frameRateMode, settings.decimationFactor, settings.frameRateCap);
    const convertHdr = settings.sourceIsHdr && typeof OffscreenCanvas !== 'undefined';

    // Exact times of the frames inside the encoder, keyed by the integer
    // microsecond timestamp WebCodecs carries.
    const timings = new Map<number, { timestamp: number; duration: number }>();
    let writes: Promise<void> = Promise.resolve();
    let pendingWrites = 0;
    let lastKeyInterval = -1;
    let inBand: { level: number; nalLengthSize: number } | null = null;
    let encoder: VideoEncoder | null = null;
    let canvas: OffscreenCanvas | null = null;
    let context2d: OffscreenCanvasRenderingContext2D | null = null;

    try {
      try {
        encoder = new VideoEncoder({
          output: (chunk, meta) => {
            try {
              const exact = timings.get(chunk.timestamp);
              timings.delete(chunk.timestamp);
              const base = EncodedPacket.fromEncodedChunk(chunk);
              const packet = exact ? base.clone({ timestamp: exact.timestamp, duration: exact.duration }) : base;
              let packetMeta: EncodedVideoChunkMetadata | undefined;
              if (meta?.decoderConfig) {
                const corrected = this.confirmDeclaredLevel(meta.decoderConfig, settings);
                if (corrected.inBandLevel !== null) inBand = { level: corrected.inBandLevel, nalLengthSize: corrected.nalLengthSize };
                // The colour tags of the container come from here. The pixels
                // are BT.709 limited range on both paths (see makeFrame).
                packetMeta = { decoderConfig: { ...meta.decoderConfig, description: corrected.description, colorSpace: BT709 } };
              }
              if (inBand !== null && packet.type === 'key') setInBandLevel(packet.data, inBand.nalLengthSize, inBand.level);
              pendingWrites++;
              writes = writes
                .then(() => target.add(packet, packetMeta))
                .then(() => {
                  this.statistics.videoPacketsWritten++;
                })
                .catch((error) => this.fail(error, 'muxing_failed', 'muxing'))
                .finally(() => {
                  pendingWrites--;
                });
            } catch (error) {
              this.fail(error, 'muxing_failed', 'muxing');
            }
          },
          error: (error) => {
            this.fail(error, this.statistics.videoFramesEncoded === 0 ? 'encoder_init_failed' : 'transcoding_failed', 'video encoding');
          },
        });
        encoder.configure(config);
      } catch (error) {
        throw toNormalizerError(error, 'encoder_init_failed', 'video encoder setup');
      }

      const sink = new VideoSampleSink(source.videoTrack);
      const samples = sink.samples(start);
      try {
        for (;;) {
          let next: IteratorResult<VideoSample, void>;
          try {
            next = await samples.next();
          } catch (error) {
            throw toNormalizerError(
              error,
              this.statistics.videoFramesDecoded === 0 ? 'decoder_init_failed' : 'transcoding_failed',
              'video decoding',
            );
          }
          if (next.done) break;
          const sample = next.value;
          this.statistics.openVideoFrames++;
          try {
            if (this.stopping) break;
            if (sample.timestamp < start) continue;
            this.statistics.videoFramesDecoded++;
            if (!selector.keep(sample.timestamp)) {
              this.statistics.videoFramesDropped++;
              continue;
            }
            const timestamp = sample.timestamp - start;
            const microseconds = Math.round(timestamp * 1_000_000);
            // One kept frame in n stands for n source frames.
            const duration = sample.duration * (settings.frameRateMode === 'decimate' ? settings.decimationFactor : 1);
            const durationMicroseconds = Math.max(0, Math.round(duration * 1_000_000));
            timings.set(microseconds, { timestamp, duration });

            // A decoded frame goes to the encoder untouched only when it is
            // already upright, of the output size and BT.709 limited range.
            // Everything else is drawn to a canvas, where the browser
            // converts it to sRGB, which shares BT.709's primaries.
            const colour = sample.colorSpace;
            const isBt709 =
              colour.primaries === 'bt709' && colour.transfer === 'bt709' && colour.matrix === 'bt709' && colour.fullRange === false;
            const needsCanvas =
              convertHdr ||
              !isBt709 ||
              sample.rotation !== 0 ||
              sample.flip ||
              sample.displayWidth !== settings.width ||
              sample.displayHeight !== settings.height;
            let frame: VideoFrame;
            if (needsCanvas) {
              if (canvas === null) {
                canvas = new OffscreenCanvas(settings.width, settings.height);
                context2d = canvas.getContext('2d', { alpha: false });
                if (context2d === null) throw new NormalizerError('transcoding_failed', 'No 2D context for scaling.');
                context2d.imageSmoothingEnabled = true;
                context2d.imageSmoothingQuality = 'high';
                this.statistics.usedCanvas = true;
              }
              // draw() applies the rotation and flip of the source, so the
              // pixels that reach the encoder are upright.
              sample.draw(context2d!, 0, 0, settings.width, settings.height);
              frame = new VideoFrame(canvas, { timestamp: microseconds, duration: durationMicroseconds, alpha: 'discard' });
            } else {
              const decoded = sample.toVideoFrame();
              try {
                frame = new VideoFrame(decoded, { timestamp: microseconds, duration: durationMicroseconds });
              } finally {
                decoded.close();
              }
            }
            this.statistics.openVideoFrames++;
            try {
              const keyInterval =
                settings.keyframeIntervalSeconds > 0 ? Math.floor(timestamp / settings.keyframeIntervalSeconds) : -1;
              const keyFrame = this.statistics.videoFramesEncoded === 0 || keyInterval !== lastKeyInterval;
              lastKeyInterval = keyInterval;
              encoder.encode(frame, { keyFrame });
              this.statistics.videoFramesEncoded++;
            } catch (error) {
              throw toNormalizerError(
                error,
                this.statistics.videoFramesEncoded === 0 ? 'encoder_init_failed' : 'transcoding_failed',
                'video encoding',
              );
            } finally {
              frame.close();
              this.statistics.openVideoFrames--;
            }

            // Backpressure: first the encoder, then the muxer.
            while (encoder.encodeQueueSize > MAX_ENCODE_QUEUE && !this.stopping) {
              const waiting = encoder;
              await new Promise<void>((resolve) => {
                const timer = setTimeout(resolve, 200);
                waiting.addEventListener('dequeue', () => {
                  clearTimeout(timer);
                  resolve();
                }, { once: true });
              });
            }
            if (pendingWrites > MAX_PENDING_WRITES) await writes;
            this.reportProgress(timestamp);
            await this.synchronizer.advance('video', timestamp);
          } finally {
            sample.close();
            this.statistics.openVideoFrames--;
          }
        }
      } finally {
        // Ends the decoder and closes frames it decoded ahead.
        await samples.return().catch(() => undefined);
      }

      if (!this.stopping) {
        try {
          await encoder.flush();
        } catch (error) {
          this.fail(error, 'transcoding_failed', 'video encoding');
        }
        await writes;
        if (!this.stopping && this.statistics.videoFramesEncoded === 0) {
          this.fail(
            new NormalizerError('transcoding_failed', 'The source produced no video frames.', { reason: 'no_frames' }),
            'transcoding_failed',
            'video decoding',
          );
        }
      }
    } catch (error) {
      this.fail(error, 'transcoding_failed', 'video transcoding');
    } finally {
      if (encoder && encoder.state !== 'closed') encoder.close();
      await writes.catch(() => undefined);
      if (canvas) {
        // Releases the backing store without waiting for garbage collection.
        canvas.width = 0;
        canvas.height = 0;
      }
    }
  }

  /**
   * Compares the level the encoder declares with the one that was asked for.
   *
   * A lower level is fine. A higher one is corrected when the stream stays
   * inside the limits of the requested level, and is an error otherwise.
   */
  private confirmDeclaredLevel(
    decoderConfig: VideoDecoderConfig,
    settings: TranscodeSettings,
  ): { description: Uint8Array | undefined; inBandLevel: number | null; nalLengthSize: number } {
    const unchanged = { description: undefined as Uint8Array | undefined, inBandLevel: null, nalLengthSize: 4 };
    const source = decoderConfig.description;
    if (!source) return unchanged;
    const bytes =
      source instanceof ArrayBuffer
        ? new Uint8Array(source.slice(0))
        : new Uint8Array((source as ArrayBufferView).buffer.slice(
            (source as ArrayBufferView).byteOffset,
            (source as ArrayBufferView).byteOffset + (source as ArrayBufferView).byteLength,
          ) as ArrayBuffer);
    unchanged.description = bytes;
    const record = readAvcRecord(bytes);
    const sps = record ? parseSps(bytes.subarray(record.spsRanges[0]!.start, record.spsRanges[0]!.end)) : null;
    if (!record || !sps) return unchanged; // Validation reads the level back and decides.
    unchanged.nalLengthSize = record.nalLengthSize;
    if (sps.levelIdc <= settings.level) return unchanged;
    const limits = levelLimits(settings.level);
    const violation = limits ? levelViolation(sps, limits, settings.expectedFrameRate, settings.videoBitrate) : 'an unknown level';
    if (violation !== null) {
      throw new NormalizerError(
        'encoder_configuration_unsupported',
        `This browser's H.264 encoder produced a Level ${sps.levelIdc / 10} stream that does not fit the requested ` +
          `Level ${settings.level / 10}: ${violation}.`,
        { requestedLevel: settings.level, declaredLevel: sps.levelIdc, violation },
      );
    }
    setRecordLevel(bytes, record, settings.level);
    this.warnings.push({
      code: 'h264_level_declaration_corrected',
      message:
        `The browser's encoder declared H.264 Level ${sps.levelIdc / 10}; the stream stays within Level ` +
        `${settings.level / 10} (${sps.widthInMacroblocks}x${sps.heightInMacroblocks} macroblocks, ` +
        `${sps.maxNumRefFrames} reference frame(s)), so the declaration was set to the requested level.`,
    });
    return { description: bytes, inBandLevel: settings.level, nalLengthSize: record.nalLengthSize };
  }

  // ---- video: copy ----

  private async copyVideo(source: OpenedSource, target: EncodedVideoPacketSource): Promise<void> {
    try {
      const decoderConfig = await source.videoTrack.getDecoderConfig();
      if (decoderConfig === null) throw new NormalizerError('muxing_failed', 'The video track has no decoder configuration.');
      const start = source.startTimestamp;
      const sink = new EncodedPacketSink(source.videoTrack);
      let first = true;
      for await (const packet of sink.packets()) {
        if (this.stopping) break;
        const timestamp = packet.timestamp - start;
        await target.add(packet.clone({ timestamp }), first ? { decoderConfig } : undefined);
        first = false;
        this.statistics.videoPacketsWritten++;
        this.reportProgress(timestamp);
        await this.synchronizer.advance('video', timestamp);
      }
      if (first && !this.stopping) throw new NormalizerError('muxing_failed', 'The video track has no packets.');
    } catch (error) {
      this.fail(error, 'muxing_failed', 'video copy');
    }
  }

  // ---- audio ----

  private async copyAudio(track: InputAudioTrack, target: EncodedAudioPacketSource, start: number): Promise<void> {
    try {
      const decoderConfig = await track.getDecoderConfig();
      if (decoderConfig === null) throw new NormalizerError('muxing_failed', 'The audio track has no decoder configuration.');
      const sink = new EncodedPacketSink(track);
      let first = true;
      for await (const packet of sink.packets()) {
        if (this.stopping) break;
        // Packets that end before the output starts are never presented.
        if (packet.timestamp + packet.duration <= start) continue;
        const timestamp = packet.timestamp - start;
        await target.add(packet.clone({ timestamp }), first ? { decoderConfig } : undefined);
        first = false;
        this.statistics.audioPacketsWritten++;
        await this.synchronizer.advance('audio', timestamp);
      }
    } catch (error) {
      this.fail(error, 'muxing_failed', 'audio copy');
    }
  }

  private async encodeAudio(track: InputAudioTrack, target: AudioSampleSource, start: number): Promise<void> {
    try {
      const sink = new AudioSampleSink(track);
      const samples = sink.samples(start);
      try {
        for (;;) {
          let next: IteratorResult<AudioSample, void>;
          try {
            next = await samples.next();
          } catch (error) {
            throw toNormalizerError(
              error,
              this.statistics.audioSamplesDecoded === 0 ? 'decoder_init_failed' : 'audio_processing_failed',
              'audio decoding',
            );
          }
          if (next.done) break;
          let sample = next.value;
          this.statistics.openAudioSamples++;
          try {
            if (this.stopping) break;
            if (sample.timestamp < start) {
              // Cut the part that lies before the start of the output.
              const skip = Math.round((start - sample.timestamp) * sample.sampleRate);
              if (skip >= sample.numberOfFrames) continue;
              const trimmed = sample.trim(skip, sample.numberOfFrames);
              sample.close();
              sample = trimmed;
              sample.setTimestamp(start);
            }
            this.statistics.audioSamplesDecoded++;
            const timestamp = sample.timestamp - start;
            sample.setTimestamp(timestamp);
            await target.add(sample);
            await this.synchronizer.advance('audio', timestamp);
          } finally {
            sample.close();
            this.statistics.openAudioSamples--;
          }
        }
      } finally {
        await samples.return().catch(() => undefined);
      }
    } catch (error) {
      this.fail(error, 'audio_processing_failed', 'audio processing');
    }
  }
}

/** Runs [request] to completion. Throws a [NormalizerError]. */
export function runJob(request: RunRequest, context: RunContext): Promise<RunResult> {
  return new Job(request, context).run();
}
