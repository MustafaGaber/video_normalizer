// Analysis: everything that can be said about a video without decoding it.
//
// Sources of truth, in this order: the streams' own configuration records,
// the container's box structure (boxes.ts), and the demuxer's track
// information. The file name is never consulted. A value that none of them
// provides stays null; nothing is defaulted.

import {
  ALL_FORMATS,
  BlobSource,
  EncodedPacketSink,
  Input,
  MATROSKA,
  MP4,
  QTFF,
  WEBM,
  type InputAudioTrack,
  type InputVideoTrack,
} from 'mediabunny';

import { BlobReader, isFastStart, scanContainer, trackBitrate, trackDurationUs, type ContainerScan } from './boxes.ts';
import { parseAacProfile, aacProfileToken, parseAvcC, parseCodecString, parseHvcC, type VideoConfig } from './codec_config.ts';
import { NormalizerError } from './errors.ts';
import { nominalFrameRate } from './frames.ts';
import type { MediaInfo } from './protocol.ts';

const NOMINAL_RATE_SAMPLES = 240;
const DOLBY_VISION_ENTRIES = new Set(['dvh1', 'dvhe', 'dva1', 'dvav']);

/** An opened source: its description and the handles needed to process it. */
export interface OpenedSource {
  input: Input;
  scan: ContainerScan;
  info: MediaInfo;
  videoTrack: InputVideoTrack;
  audioTrack: InputAudioTrack | null;
  /** The presentation time at which the output starts, in seconds. */
  startTimestamp: number;
  /** The end of the last sample of any used track, in seconds. */
  endTimestamp: number;
}

function invalid(reason: string, message: string, extra: Record<string, unknown> = {}): NormalizerError {
  return new NormalizerError('invalid_input', message, { reason, ...extra });
}

function toBytes(data: AllowSharedBufferSource | undefined): Uint8Array | null {
  if (!data) return null;
  if (data instanceof ArrayBuffer || (typeof SharedArrayBuffer !== 'undefined' && data instanceof SharedArrayBuffer)) {
    return new Uint8Array(data);
  }
  const view = data as ArrayBufferView;
  return new Uint8Array(view.buffer, view.byteOffset, view.byteLength);
}

function finiteOrNull(value: number | null | undefined): number | null {
  return value !== null && value !== undefined && Number.isFinite(value) && value > 0 ? value : null;
}

export function videoCodecToken(codec: string | null, internalId: unknown): string {
  switch (codec) {
    case 'avc': return 'h264';
    case 'hevc': return 'hevc';
    case 'vp8': return 'vp8';
    case 'vp9': return 'vp9';
    case 'av1': return 'av1';
  }
  const id = typeof internalId === 'string' ? internalId.trim().toLowerCase() : '';
  if (id === 'mp4v' || id.startsWith('v_mpeg4')) return 'mpeg4';
  if (id === 's263' || id === 'h263') return 'h263';
  return codec ?? 'other';
}

export function audioCodecToken(codec: string | null, internalId: unknown): string {
  switch (codec) {
    case 'aac': return 'aac';
    case 'mp3': return 'mp3';
    case 'opus': return 'opus';
    case 'vorbis': return 'vorbis';
    case 'flac': return 'flac';
    case 'ac3': return 'ac3';
    case 'eac3': return 'eac3';
  }
  if (codec !== null && codec.startsWith('pcm-')) return 'pcm';
  const id = typeof internalId === 'string' ? internalId.trim().toLowerCase() : '';
  if (id === 'samr') return 'amr_nb';
  if (id === 'sawb') return 'amr_wb';
  if (id === 'alac') return 'alac';
  return codec ?? 'other';
}

export function colorPrimariesToken(primaries: string | null | undefined): string | null {
  switch (primaries) {
    case null: case undefined: return null;
    case 'bt709': return 'bt709';
    case 'bt470bg': return 'bt601_625';
    case 'smpte170m': return 'bt601_525';
    case 'bt2020': return 'bt2020';
    default: return primaries;
  }
}

export function colorTransferToken(transfer: string | null | undefined): string | null {
  switch (transfer) {
    case null: case undefined: return null;
    case 'bt709': case 'smpte170m': return 'bt709';
    case 'iec61966-2-1': return 'srgb';
    case 'linear': return 'linear';
    case 'pq': return 'pq';
    case 'hlg': return 'hlg';
    default: return transfer;
  }
}

/** The same rule as on Android: the transfer function decides, then the bit depth. */
export function hdrFormatToken(isDolbyVision: boolean, transfer: string | null, bitDepth: number | null): string | null {
  if (isDolbyVision) return 'dolby_vision';
  if (transfer === 'pq') return 'hdr10';
  if (transfer === 'hlg') return 'hlg';
  if (transfer !== null) return 'sdr';
  // No transfer function is signalled. An 8-bit stream is SDR; for a deeper
  // stream the dynamic range is genuinely unknown.
  return bitDepth === 8 ? 'sdr' : null;
}

async function videoConfigOf(track: InputVideoTrack, codec: string | null): Promise<VideoConfig | null> {
  const decoderConfig = await track.getDecoderConfig().catch(() => null);
  const description = toBytes(decoderConfig?.description);
  if (codec === 'avc' && description) {
    const parsed = parseAvcC(description);
    if (parsed) return parsed;
  }
  if (codec === 'hevc' && description) {
    const parsed = parseHvcC(description);
    if (parsed) return parsed;
  }
  const codecString = decoderConfig?.codec ?? (await track.getCodecParameterString().catch(() => null));
  if (!codecString) return null;
  const match = /^avc[13]\.([0-9a-fA-F]{2})([0-9a-fA-F]{2})([0-9a-fA-F]{2})$/.exec(codecString);
  if (match) {
    const [profile, constraints, level] = [match[1]!, match[2]!, match[3]!].map((hex) => Number.parseInt(hex, 16));
    return parseAvcC(Uint8Array.of(1, profile!, constraints!, level!, 0xff, 0xe0));
  }
  return parseCodecString(codecString);
}

async function nominalRateOf(track: InputVideoTrack): Promise<number | null> {
  const times: number[] = [];
  const sink = new EncodedPacketSink(track);
  for await (const packet of sink.packets(undefined, undefined, { metadataOnly: true })) {
    times.push(Math.round(packet.timestamp * 1_000_000));
    if (times.length >= NOMINAL_RATE_SAMPLES) break;
  }
  return nominalFrameRate(times);
}

/**
 * Opens [blob] and describes it. The caller disposes `input` when done.
 *
 * Throws `invalid_input` when the source is empty, cut short, not a video,
 * has no video track or no duration.
 */
export async function openSource(blob: Blob): Promise<OpenedSource> {
  if (blob.size <= 0) throw invalid('empty', 'The source is empty.');
  const scan = await scanContainer(new BlobReader(blob));
  if (scan.isTruncated) {
    // The index promises media data that the file does not contain.
    // Processing it would yield a shorter video without saying so.
    throw invalid('truncated', 'The file is incomplete (it ends before its declared size).');
  }

  const input = new Input({ formats: ALL_FORMATS, source: new BlobSource(blob) });
  try {
    let readable = false;
    try {
      readable = await input.canRead();
    } catch (error) {
      throw invalid('not_a_video', `The file is not a readable video: ${String(error)}`);
    }
    if (!readable) throw invalid('not_a_video', 'The file is not a readable video: its format was not recognised.');

    const format = await input.getFormat();
    let videoTracks: InputVideoTrack[];
    let audioTracks: InputAudioTrack[];
    let allTracks: number;
    try {
      videoTracks = await input.getVideoTracks();
      audioTracks = await input.getAudioTracks();
      allTracks = (await input.getTracks()).length;
    } catch (error) {
      throw invalid('not_a_video', `The file is not a readable video: ${String(error)}`);
    }
    const videoTrack = videoTracks[0];
    if (!videoTrack) throw invalid('no_video_track', 'The file has no video track.');
    const audioTrack = audioTracks[0] ?? null;

    // ---- track counts: the box structure sees tracks the demuxer skips ----
    let videoTrackCount = videoTracks.length;
    let audioTrackCount = audioTracks.length;
    let otherTrackCount = allTracks - videoTrackCount - audioTrackCount;
    if (scan.tracks.length > 0) {
      videoTrackCount = Math.max(videoTrackCount, scan.tracks.filter((t) => t.handlerType === 'vide').length);
      audioTrackCount = Math.max(audioTrackCount, scan.tracks.filter((t) => t.handlerType === 'soun').length);
      otherTrackCount = Math.max(otherTrackCount, scan.tracks.length - videoTrackCount - audioTrackCount);
    }

    let container = scan.container;
    if (container === null) {
      if (format === MP4) container = 'mp4';
      else if (format === QTFF) container = 'mov';
      else if (format === WEBM) container = 'webm';
      else if (format === MATROSKA) container = 'matroska';
      else container = 'other';
    }
    const isIsoWithIndex = scan.moovOffset !== null;

    // ---- timing ----
    const usedTracks = audioTrack ? [videoTrack, audioTrack] : [videoTrack];
    const firstTimestamp = await input.getFirstTimestamp(usedTracks);
    // Samples with negative timestamps are not presented.
    const startTimestamp = Math.max(firstTimestamp, 0);
    const endTimestamp = await input.computeDuration(usedTracks);
    const durationUs = Math.round((endTimestamp - startTimestamp) * 1_000_000);
    if (!(durationUs > 0)) throw invalid('zero_duration', 'The video has no duration.');

    // ---- video ----
    const codec = await videoTrack.getCodec();
    const internalId = await videoTrack.getInternalCodecId().catch(() => null);
    const videoStats = scan.tracks.find((t) => t.handlerType === 'vide') ?? null;
    const isDolbyVision = videoStats?.sampleEntry != null && DOLBY_VISION_ENTRIES.has(videoStats.sampleEntry);
    const config = await videoConfigOf(videoTrack, codec);
    const colorSpace = await videoTrack.getColorSpace().catch(() => ({}) as VideoColorSpaceInit);
    const transfer = colorTransferToken(colorSpace.transfer);
    const bitDepth = config?.bitDepth ?? null;

    let frameCount: number | null = videoStats && videoStats.sampleCount > 0 ? videoStats.sampleCount : null;
    let averageFrameRate: number | null = null;
    let videoBitrate: number | null = videoStats ? trackBitrate(videoStats) : null;
    const videoDurationUs = videoStats ? trackDurationUs(videoStats) : null;
    if (frameCount !== null && videoDurationUs !== null) {
      averageFrameRate = (frameCount * 1_000_000) / videoDurationUs;
    } else {
      // No sample table (WebM, Matroska, ...): walk the packet index once.
      const stats = await videoTrack.computePacketStats().catch(() => null);
      if (stats) {
        frameCount = stats.packetCount > 0 ? stats.packetCount : null;
        averageFrameRate = finiteOrNull(stats.averagePacketRate);
        videoBitrate ??= finiteOrNull(stats.averageBitrate) === null ? null : Math.round(stats.averageBitrate);
      }
    }
    const frameRate = await nominalRateOf(videoTrack).catch(() => null);

    // ---- audio ----
    const audioStats = scan.tracks.find((t) => t.handlerType === 'soun') ?? null;
    let audioCodec: string | null = null;
    let audioCodecRaw: string | null = null;
    let audioProfile: string | null = null;
    let audioSampleRate: number | null = null;
    let audioChannels: number | null = null;
    if (audioTrack) {
      const rawCodec = await audioTrack.getCodec();
      const audioInternalId = await audioTrack.getInternalCodecId().catch(() => null);
      const audioCodecString = await audioTrack.getCodecParameterString().catch(() => null);
      audioCodec = audioCodecToken(rawCodec, audioInternalId);
      audioCodecRaw = audioCodecString ?? (typeof audioInternalId === 'string' ? audioInternalId : rawCodec);
      audioSampleRate = finiteOrNull(await audioTrack.getSampleRate().catch(() => null));
      audioChannels = finiteOrNull(await audioTrack.getNumberOfChannels().catch(() => null));
      if (rawCodec === 'aac') {
        const audioConfig = await audioTrack.getDecoderConfig().catch(() => null);
        const description = toBytes(audioConfig?.description);
        audioProfile = description ? parseAacProfile(description) : null;
        if (audioProfile === null) {
          const match = /^mp4a\.40\.(\d+)$/.exec(audioCodecString ?? '');
          if (match) audioProfile = aacProfileToken(Number.parseInt(match[1]!, 10));
        }
      }
    }

    const videoCodecString = await videoTrack.getCodecParameterString().catch(() => null);
    const info: MediaInfo = {
      container,
      majorBrand: scan.majorBrand,
      isFastStart: isFastStart(scan),
      durationUs,
      fileSize: blob.size,
      videoTrackCount,
      audioTrackCount,
      otherTrackCount,
      videoCodec: isDolbyVision ? 'dolby_vision' : videoCodecToken(codec, internalId),
      videoCodecRaw: videoCodecString ?? (typeof internalId === 'string' ? internalId : codec),
      videoProfile: config?.profile ?? null,
      videoLevel: config?.levelTimesTen ?? null,
      width: finiteOrNull(await videoTrack.getCodedWidth()),
      height: finiteOrNull(await videoTrack.getCodedHeight()),
      rotationDegrees: await videoTrack.getRotation(),
      frameRate,
      averageFrameRate,
      videoBitrate,
      bitDepth,
      colorPrimaries: colorPrimariesToken(colorSpace.primaries),
      colorTransfer: transfer,
      colorRange: colorSpace.fullRange === undefined || colorSpace.fullRange === null ? null : colorSpace.fullRange ? 'full' : 'limited',
      hdrFormat: hdrFormatToken(isDolbyVision, transfer, bitDepth),
      hasAudio: audioTrackCount > 0,
      audioCodec,
      audioCodecRaw,
      audioProfile,
      audioSampleRate,
      audioChannels,
      audioBitrate: audioStats ? trackBitrate(audioStats) : null,
      // The box scan sees every entry of an ISO file. WebM and Matroska have
      // no place for either kind. For anything else it is unknown.
      hasLocationMetadata: isIsoWithIndex ? scan.locationEntries.length > 0 : container === 'webm' || container === 'matroska' ? false : null,
      hasDeviceMetadata: isIsoWithIndex ? scan.deviceEntries.length > 0 : container === 'webm' || container === 'matroska' ? false : null,
      videoFrameCount: frameCount,
    };
    return { input, scan, info, videoTrack, audioTrack, startTimestamp, endTimestamp };
  } catch (error) {
    input.dispose();
    throw error;
  }
}
