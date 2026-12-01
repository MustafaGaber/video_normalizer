// H.264 sequence parameter sets: what a stream needs from a decoder, and the
// level it declares.
//
// Hardware encoders reached through WebCodecs do not always declare the
// level they were asked for (a 1280x720 stream requested as Level 3.1 comes
// back declared as 4.1). The declared level is a promise about limits. When
// the stream verifiably stays inside the limits of the requested level, the
// declaration is corrected; when it does not, the job fails. Pure code.

/** Table A-1 of the H.264 specification. */
export interface LevelLimits {
  tenths: number;
  maxMacroblocksPerSecond: number;
  maxFrameSizeInMacroblocks: number;
  maxDpbMacroblocks: number;
  /** For the Baseline and Main profiles, in kbit/s. High allows 1.25 times this. */
  maxBitrateKbps: number;
}

export const LEVELS: LevelLimits[] = [
  [10, 1485, 99, 396, 64],
  [11, 3000, 396, 900, 192],
  [12, 6000, 396, 2376, 384],
  [13, 11880, 396, 2376, 768],
  [20, 11880, 396, 2376, 2000],
  [21, 19800, 792, 4752, 4000],
  [22, 20250, 1620, 8100, 4000],
  [30, 40500, 1620, 8100, 10000],
  [31, 108000, 3600, 18000, 14000],
  [32, 216000, 5120, 20480, 20000],
  [40, 245760, 8192, 32768, 20000],
  [41, 245760, 8192, 32768, 50000],
  [42, 522240, 8704, 34816, 50000],
  [50, 589824, 22080, 110400, 135000],
  [51, 983040, 36864, 184320, 240000],
  [52, 2073600, 36864, 184320, 240000],
].map(([tenths, mbps, fs, dpb, br]) => ({
  tenths: tenths!,
  maxMacroblocksPerSecond: mbps!,
  maxFrameSizeInMacroblocks: fs!,
  maxDpbMacroblocks: dpb!,
  maxBitrateKbps: br!,
}));

export function levelLimits(tenths: number): LevelLimits | null {
  return LEVELS.find((level) => level.tenths === tenths) ?? null;
}

export interface SpsInfo {
  profileIdc: number;
  constraintFlags: number;
  levelIdc: number;
  maxNumRefFrames: number;
  widthInMacroblocks: number;
  heightInMacroblocks: number;
  /** From the VUI's bitstream restriction, when present. */
  maxDecFrameBuffering: number | null;
  maxNumReorderFrames: number | null;
}

const HIGH_PROFILE_IDCS = new Set([100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135]);

class Bits {
  private readonly data: Uint8Array;
  private position = 0;

  constructor(data: Uint8Array) {
    this.data = data;
  }

  bit(): number {
    const index = this.position >> 3;
    if (index >= this.data.length) throw new RangeError('SPS ends early');
    const value = (this.data[index]! >> (7 - (this.position & 7))) & 1;
    this.position++;
    return value;
  }

  bits(count: number): number {
    let value = 0;
    for (let i = 0; i < count; i++) value = value * 2 + this.bit();
    return value;
  }

  ue(): number {
    let zeros = 0;
    while (this.bit() === 0) {
      if (++zeros > 31) throw new RangeError('Exp-Golomb code too long');
    }
    return zeros === 0 ? 0 : 2 ** zeros - 1 + this.bits(zeros);
  }

  se(): number {
    const code = this.ue();
    return code % 2 === 0 ? -(code / 2) : (code + 1) / 2;
  }
}

function unescape(nal: Uint8Array, start: number): Uint8Array {
  const out: number[] = [];
  let zeros = 0;
  for (let index = start; index < nal.length; index++) {
    const byte = nal[index]!;
    if (zeros >= 2 && byte === 3) {
      zeros = 0;
      continue;
    }
    out.push(byte);
    zeros = byte === 0 ? zeros + 1 : 0;
  }
  return Uint8Array.from(out);
}

function skipScalingList(bits: Bits, size: number): void {
  let last = 8;
  let next = 8;
  for (let i = 0; i < size; i++) {
    if (next !== 0) next = (last + bits.se() + 256) % 256;
    last = next === 0 ? last : next;
  }
}

function skipHrd(bits: Bits): void {
  const count = bits.ue() + 1;
  bits.bits(8); // bit_rate_scale, cpb_size_scale
  for (let i = 0; i < count; i++) {
    bits.ue();
    bits.ue();
    bits.bit();
  }
  bits.bits(20); // four 5-bit lengths
}

/** Parses an SPS NAL unit, including its one-byte NAL header. Returns null when it cannot be read. */
export function parseSps(nal: Uint8Array): SpsInfo | null {
  try {
    if (nal.length < 4 || (nal[0]! & 0x1f) !== 7) return null;
    const rbsp = unescape(nal, 1);
    const bits = new Bits(rbsp);
    const profileIdc = bits.bits(8);
    const constraintFlags = bits.bits(8);
    const levelIdc = bits.bits(8);
    bits.ue(); // seq_parameter_set_id
    if (HIGH_PROFILE_IDCS.has(profileIdc)) {
      const chromaFormatIdc = bits.ue();
      if (chromaFormatIdc === 3) bits.bit();
      bits.ue(); // bit_depth_luma_minus8
      bits.ue(); // bit_depth_chroma_minus8
      bits.bit(); // qpprime_y_zero_transform_bypass_flag
      if (bits.bit() === 1) {
        const lists = chromaFormatIdc === 3 ? 12 : 8;
        for (let i = 0; i < lists; i++) {
          if (bits.bit() === 1) skipScalingList(bits, i < 6 ? 16 : 64);
        }
      }
    }
    bits.ue(); // log2_max_frame_num_minus4
    const pocType = bits.ue();
    if (pocType === 0) {
      bits.ue();
    } else if (pocType === 1) {
      bits.bit();
      bits.se();
      bits.se();
      const cycle = bits.ue();
      for (let i = 0; i < cycle; i++) bits.se();
    }
    const maxNumRefFrames = bits.ue();
    bits.bit(); // gaps_in_frame_num_value_allowed_flag
    const widthInMacroblocks = bits.ue() + 1;
    const heightInMapUnits = bits.ue() + 1;
    const frameMbsOnly = bits.bit();
    if (frameMbsOnly === 0) bits.bit(); // mb_adaptive_frame_field_flag
    bits.bit(); // direct_8x8_inference_flag
    if (bits.bit() === 1) {
      bits.ue();
      bits.ue();
      bits.ue();
      bits.ue();
    }
    let maxDecFrameBuffering: number | null = null;
    let maxNumReorderFrames: number | null = null;
    if (bits.bit() === 1) {
      // ---- VUI ----
      if (bits.bit() === 1) {
        if (bits.bits(8) === 255) bits.bits(32); // Extended_SAR
      }
      if (bits.bit() === 1) bits.bit(); // overscan
      if (bits.bit() === 1) {
        bits.bits(4); // video_format, video_full_range_flag
        if (bits.bit() === 1) bits.bits(24); // colour description
      }
      if (bits.bit() === 1) {
        bits.ue();
        bits.ue();
      }
      if (bits.bit() === 1) bits.bits(65); // timing info: two 32-bit values and a flag
      const nalHrd = bits.bit();
      if (nalHrd === 1) skipHrd(bits);
      const vclHrd = bits.bit();
      if (vclHrd === 1) skipHrd(bits);
      if (nalHrd === 1 || vclHrd === 1) bits.bit(); // low_delay_hrd_flag
      bits.bit(); // pic_struct_present_flag
      if (bits.bit() === 1) {
        bits.bit(); // motion_vectors_over_pic_boundaries_flag
        bits.ue();
        bits.ue();
        bits.ue();
        bits.ue();
        maxNumReorderFrames = bits.ue();
        maxDecFrameBuffering = bits.ue();
      }
    }
    return {
      profileIdc,
      constraintFlags,
      levelIdc,
      maxNumRefFrames,
      widthInMacroblocks,
      heightInMacroblocks: heightInMapUnits * (frameMbsOnly === 1 ? 1 : 2),
      maxDecFrameBuffering,
      maxNumReorderFrames,
    };
  } catch {
    return null;
  }
}

/**
 * Why a stream described by [sps] does not fit [level], or null when it does.
 *
 * [frameRate] and [bitrate] are what the encoder was configured with.
 */
export function levelViolation(
  sps: SpsInfo,
  level: LevelLimits,
  frameRate: number,
  bitrate: number,
): string | null {
  const frameSize = sps.widthInMacroblocks * sps.heightInMacroblocks;
  if (frameSize > level.maxFrameSizeInMacroblocks) return `frame size of ${frameSize} macroblocks`;
  if (frameSize * frameRate > level.maxMacroblocksPerSecond * 1.001) return `${Math.round(frameSize * frameRate)} macroblocks per second`;
  const maxBitrate = level.maxBitrateKbps * 1000 * (sps.profileIdc === 100 ? 1.25 : 1);
  if (bitrate > maxBitrate) return `bitrate of ${bitrate} bit/s`;
  const dpbFrames = Math.min(Math.floor(level.maxDpbMacroblocks / frameSize), 16);
  if (sps.maxNumRefFrames > dpbFrames) return `${sps.maxNumRefFrames} reference frames (the level allows ${dpbFrames})`;
  if (sps.maxDecFrameBuffering !== null && sps.maxDecFrameBuffering > dpbFrames) {
    return `a decoded picture buffer of ${sps.maxDecFrameBuffering} frames (the level allows ${dpbFrames})`;
  }
  return null;
}

/** The parameter sets of an `avcC` record. */
export interface AvcRecord {
  nalLengthSize: number;
  /** Byte ranges of the SPS NAL units inside the record. */
  spsRanges: { start: number; end: number }[];
}

export function readAvcRecord(record: Uint8Array): AvcRecord | null {
  if (record.length < 7 || record[0] !== 1) return null;
  const nalLengthSize = (record[4]! & 0x03) + 1;
  const count = record[5]! & 0x1f;
  const spsRanges: { start: number; end: number }[] = [];
  let offset = 6;
  for (let i = 0; i < count; i++) {
    if (offset + 2 > record.length) return null;
    const length = (record[offset]! << 8) | record[offset + 1]!;
    offset += 2;
    if (offset + length > record.length) return null;
    spsRanges.push({ start: offset, end: offset + length });
    offset += length;
  }
  return spsRanges.length === 0 ? null : { nalLengthSize, spsRanges };
}

/**
 * Sets the declared level of an `avcC` record, in its header and in every
 * SPS it carries. Changes [record] in place. The level byte of an SPS is its
 * fourth byte and is never preceded by an emulation prevention byte.
 */
export function setRecordLevel(record: Uint8Array, parsed: AvcRecord, levelIdc: number): void {
  record[3] = levelIdc;
  for (const range of parsed.spsRanges) record[range.start + 3] = levelIdc;
}

/**
 * Sets the declared level of every SPS inside a length-prefixed access unit.
 * Changes [data] in place and returns the number of SPS units found.
 */
export function setInBandLevel(data: Uint8Array, nalLengthSize: number, levelIdc: number): number {
  let offset = 0;
  let found = 0;
  while (offset + nalLengthSize < data.length) {
    let length = 0;
    for (let i = 0; i < nalLengthSize; i++) length = length * 256 + data[offset + i]!;
    const start = offset + nalLengthSize;
    if (length <= 0 || start + length > data.length) break;
    if ((data[start]! & 0x1f) === 7 && length >= 4) {
      data[start + 3] = levelIdc;
      found++;
    }
    offset = start + length;
  }
  return found;
}
