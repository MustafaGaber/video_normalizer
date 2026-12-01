// Reads profile, level and bit depth straight from codec configuration
// records. A port of CodecConfigParser.kt: same tokens, same rules.

export interface VideoConfig {
  /** A lower-case profile token, for example `main` or `high10`. */
  profile: string | null;
  /** The level multiplied by ten: 31 for H.264 Level 3.1. */
  levelTimesTen: number | null;
  bitDepth: number | null;
}

/** H.264 profiles whose SPS carries chroma format and bit depth fields. */
const AVC_HIGH_PROFILE_IDCS = new Set([100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135]);

class BitReader {
  private readonly data: Uint8Array;
  private bitPosition: number;

  constructor(data: Uint8Array, startByte: number) {
    this.data = data;
    this.bitPosition = startByte * 8;
  }

  readBits(count: number): number | null {
    let value = 0;
    for (let i = 0; i < count; i++) {
      const byteIndex = this.bitPosition >> 3;
      if (byteIndex >= this.data.length) return null;
      const bit = (this.data[byteIndex]! >> (7 - (this.bitPosition & 7))) & 1;
      value = value * 2 + bit;
      this.bitPosition++;
    }
    return value;
  }

  readUnsignedExpGolomb(): number | null {
    let leadingZeros = 0;
    for (;;) {
      const bit = this.readBits(1);
      if (bit === null) return null;
      if (bit !== 0) break;
      if (++leadingZeros > 31) return null;
    }
    if (leadingZeros === 0) return 0;
    const rest = this.readBits(leadingZeros);
    return rest === null ? null : 2 ** leadingZeros - 1 + rest;
  }
}

/** Removes emulation prevention bytes (`00 00 03` becomes `00 00`). */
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

function avcConfig(profileIdc: number, constraints: number, levelIdc: number, bitDepth: number | null): VideoConfig {
  const constraintSet1 = (constraints & 0x40) !== 0;
  const constraintSet3 = (constraints & 0x10) !== 0;
  let profile: string;
  switch (profileIdc) {
    case 66: profile = constraintSet1 ? 'constrained_baseline' : 'baseline'; break;
    case 77: profile = 'main'; break;
    case 88: profile = 'extended'; break;
    case 100: profile = 'high'; break;
    case 110: profile = 'high10'; break;
    case 122: profile = 'high422'; break;
    case 244: profile = 'high444'; break;
    default: profile = `profile_${profileIdc}`;
  }
  // Level 1b is signalled as level_idc 11 with constraint_set3 in the
  // Baseline, Main and Extended profiles, and as level_idc 9 otherwise.
  let level = levelIdc;
  if (levelIdc === 9 || (levelIdc === 11 && constraintSet3 && [66, 77, 88].includes(profileIdc))) level = 10;
  return { profile, levelTimesTen: level, bitDepth };
}

/** Parses an H.264 SPS NAL unit, including its one-byte NAL header. */
export function parseAvcSps(nal: Uint8Array): VideoConfig | null {
  const rbsp = unescape(nal, 1);
  if (rbsp.length < 3) return null;
  const profileIdc = rbsp[0]!;
  let bitDepth: number | null = 8;
  if (AVC_HIGH_PROFILE_IDCS.has(profileIdc)) {
    bitDepth = null;
    const bits = new BitReader(rbsp, 3);
    if (bits.readUnsignedExpGolomb() !== null) {
      const chromaFormatIdc = bits.readUnsignedExpGolomb();
      if (chromaFormatIdc !== null) {
        const ok = chromaFormatIdc === 3 ? bits.readBits(1) !== null : true;
        const depthMinus8 = ok ? bits.readUnsignedExpGolomb() : null;
        if (depthMinus8 !== null) bitDepth = depthMinus8 + 8;
      }
    }
  }
  return avcConfig(profileIdc, rbsp[1]!, rbsp[2]!, bitDepth);
}

/** Parses an `avcC` record (AVCDecoderConfigurationRecord). */
export function parseAvcC(record: Uint8Array): VideoConfig | null {
  if (record.length < 6) return null;
  const spsCount = record[5]! & 0x1f;
  if (spsCount >= 1 && record.length >= 8) {
    const length = (record[6]! << 8) | record[7]!;
    if (length > 1 && record.length >= 8 + length) {
      const config = parseAvcSps(record.subarray(8, 8 + length));
      if (config) return config;
    }
  }
  // No usable SPS: the record's own header still names profile and level.
  return avcConfig(record[1]!, record[2]!, record[3]!, AVC_HIGH_PROFILE_IDCS.has(record[1]!) ? null : 8);
}

/** Parses an `hvcC` record (HEVCDecoderConfigurationRecord). */
export function parseHvcC(record: Uint8Array): VideoConfig | null {
  if (record.length < 13) return null;
  const profileIdc = record[1]! & 0x1f;
  const levelIdc = record[12]!;
  let profile: string;
  switch (profileIdc) {
    case 1: profile = 'main'; break;
    case 2: profile = 'main10'; break;
    case 3: profile = 'main_still_picture'; break;
    case 4: profile = 'rext'; break;
    default: profile = `profile_${profileIdc}`;
  }
  let bitDepth: number | null = null;
  if (record.length >= 18) bitDepth = (record[17]! & 0x07) + 8;
  else if (profileIdc === 1 || profileIdc === 3) bitDepth = 8;
  else if (profileIdc === 2) bitDepth = 10;
  return { profile, levelTimesTen: Math.floor(levelIdc / 3), bitDepth };
}

/**
 * Reads what a codec parameter string says, for codecs without a parsed
 * configuration record: `vp09.PP.LL.DD` and `av01.P.LLT.DD`.
 */
export function parseCodecString(codec: string): VideoConfig | null {
  const parts = codec.split('.');
  if (parts[0] === 'vp09' && parts.length >= 4) {
    const profile = Number.parseInt(parts[1]!, 10);
    const level = Number.parseInt(parts[2]!, 10);
    const depth = Number.parseInt(parts[3]!, 10);
    if ([profile, level, depth].some(Number.isNaN)) return null;
    return { profile: `profile${profile}`, levelTimesTen: level, bitDepth: depth };
  }
  if (parts[0] === 'av01' && parts.length >= 4) {
    const profile = Number.parseInt(parts[1]!, 10);
    const depth = Number.parseInt(parts[3]!, 10);
    if (Number.isNaN(profile) || Number.isNaN(depth)) return null;
    const name = ['main', 'high', 'professional'][profile] ?? `profile_${profile}`;
    return { profile: name, levelTimesTen: null, bitDepth: depth };
  }
  return null;
}

/** Maps an MPEG-4 audio object type to the token used on the channel. */
export function aacProfileToken(objectType: number): string {
  switch (objectType) {
    case 1: return 'main';
    case 2: return 'lc';
    case 5: return 'he';
    case 29: return 'he_v2';
    case 23: return 'ld';
    case 39: return 'eld';
    case 42: return 'xhe';
    default: return `aot_${objectType}`;
  }
}

/** Reads the audio object type from an AudioSpecificConfig. */
export function parseAacProfile(audioSpecificConfig: Uint8Array): string | null {
  if (audioSpecificConfig.length < 2) return null;
  const bits = new BitReader(audioSpecificConfig, 0);
  let objectType = bits.readBits(5);
  if (objectType === null) return null;
  if (objectType === 31) {
    const extension = bits.readBits(6);
    if (extension === null) return null;
    objectType = 32 + extension;
  }
  return aacProfileToken(objectType);
}

/** Builds the WebCodecs codec string for an H.264 profile and level. */
export function avcCodecString(profile: string, levelTimesTen: number): string {
  // Baseline is requested as Constrained Baseline (constraint_set0 and 1),
  // which is what browser encoders produce and every decoder accepts.
  const prefix = { baseline: '42E0', main: '4D00', high: '6400' }[profile];
  if (!prefix) throw new RangeError(`Unknown H.264 profile "${profile}"`);
  return `avc1.${prefix}${levelTimesTen.toString(16).toUpperCase().padStart(2, '0')}`;
}
