// Reads the box structure of an ISO base media file (MP4, MOV, 3GP).
//
// A port of Mp4BoxScanner.kt, so that all platforms report the same values for
// the same file. Only box headers and a few small boxes are read; media data
// is never touched, so the cost does not depend on the file size.

/** Random-access bytes. Backed by a Blob in the worker and by an array in tests. */
export interface ByteReader {
  readonly size: number;
  /** Reads up to [length] bytes at [position]; the result is shorter at the end of the data. */
  read(position: number, length: number): Promise<Uint8Array>;
}

export class BlobReader implements ByteReader {
  readonly size: number;
  private readonly blob: Blob;

  constructor(blob: Blob) {
    this.blob = blob;
    this.size = blob.size;
  }

  async read(position: number, length: number): Promise<Uint8Array> {
    if (position >= this.size || length <= 0) return new Uint8Array(0);
    const end = Math.min(this.size, position + length);
    return new Uint8Array(await this.blob.slice(position, end).arrayBuffer());
  }
}

export class ArrayReader implements ByteReader {
  readonly size: number;
  private readonly bytes: Uint8Array;

  constructor(bytes: Uint8Array) {
    this.bytes = bytes;
    this.size = bytes.length;
  }

  async read(position: number, length: number): Promise<Uint8Array> {
    if (position >= this.size || length <= 0) return new Uint8Array(0);
    return this.bytes.subarray(position, Math.min(this.size, position + length));
  }
}

/** Sample-table totals of one track. */
export interface TrackStats {
  /** `vide`, `soun`, or another handler type. */
  handlerType: string;
  /** The four-character code of the first sample description, such as `avc1`. */
  sampleEntry: string | null;
  sampleCount: number;
  totalSampleBytes: number;
  timescale: number;
  durationInTimescale: number;
}

export function trackDurationUs(track: TrackStats): number | null {
  if (track.timescale <= 0 || track.durationInTimescale <= 0) return null;
  return Math.floor((track.durationInTimescale * 1_000_000) / track.timescale);
}

/** The exact average bitrate of the track's samples, in bits per second. */
export function trackBitrate(track: TrackStats): number | null {
  const duration = trackDurationUs(track);
  if (duration === null || track.totalSampleBytes <= 0) return null;
  return Math.floor((track.totalSampleBytes * 8 * 1_000_000) / duration);
}

export interface TopLevelBox {
  type: string;
  start: number;
  /** The end of the box, clamped to the file. */
  end: number;
  headerSize: number;
}

export interface ContainerScan {
  /** `mp4`, `mov`, `3gp`, `webm`, `matroska`, or null when unrecognised. */
  container: string | null;
  majorBrand: string | null;
  compatibleBrands: string[];
  moovOffset: number | null;
  mdatOffset: number | null;
  isFragmented: boolean;
  /** Metadata entries that reveal where the video was recorded. */
  locationEntries: string[];
  /** Metadata entries that identify the recording device or its software. */
  deviceEntries: string[];
  tracks: TrackStats[];
  topLevel: TopLevelBox[];
  /** Whether a top-level box claims more bytes than the file holds. */
  isTruncated: boolean;
}

/** Whether `moov` precedes the media data; null outside ISO BMFF. */
export function isFastStart(scan: ContainerScan): boolean | null {
  if (scan.moovOffset === null) return null;
  if (scan.mdatOffset === null) return scan.isFragmented ? true : null;
  return scan.moovOffset < scan.mdatOffset;
}

const MAX_BOXES_PER_LEVEL = 4096;
const MAX_SMALL_BOX_BYTES = 1 << 20;
const TABLE_CHUNK_BYTES = 64 * 1024;

const XMP_UUID = [0xbe, 0x7a, 0xcf, 0xcb, 0x97, 0xa9, 0x42, 0xe8, 0x9c, 0x71, 0x99, 0x94, 0x91, 0xe3, 0xaf, 0xac];
const TOP_LEVEL_TYPES = new Set([
  'ftyp', 'styp', 'moov', 'mdat', 'free', 'skip', 'wide', 'pnot', 'sidx', 'moof', 'mfra', 'uuid', 'meta',
]);
const META_CHILD_TYPES = new Set(['hdlr', 'keys', 'ilst', 'mhdr', 'free', 'skip', 'xml ', 'dinf', 'iloc']);
const LOCATION_BOXES = new Set(['©xyz', 'loci']);
const DEVICE_BOXES = new Set(['©mak', '©mod', '©swr', 'XMP_']);
const DEVICE_KEYS = new Set([
  'com.apple.quicktime.make',
  'com.apple.quicktime.model',
  'com.apple.quicktime.software',
  'com.android.manufacturer',
  'com.android.model',
  'com.android.version',
]);

/** Whether a QuickTime metadata key reveals a location. */
export const isLocationKey = (key: string): boolean => key.startsWith('com.apple.quicktime.location');

/** Whether a QuickTime metadata key identifies the device or its software. */
export const isDeviceKey = (key: string): boolean => DEVICE_KEYS.has(key);

interface Box {
  type: string;
  start: number;
  headerSize: number;
  /** The end of the box, clamped to its parent. */
  end: number;
  /** Where the box ends according to its own header. */
  declaredEnd: number;
}

const bodyStart = (box: Box): number => box.start + box.headerSize;
const bodySize = (box: Box): number => box.end - bodyStart(box);

export function fourCc(bytes: Uint8Array, offset: number): string {
  return String.fromCharCode(bytes[offset]!, bytes[offset + 1]!, bytes[offset + 2]!, bytes[offset + 3]!);
}

export function uint32(bytes: Uint8Array, offset: number): number {
  return (
    bytes[offset]! * 0x1000000 + ((bytes[offset + 1]! << 16) | (bytes[offset + 2]! << 8) | bytes[offset + 3]!)
  );
}

/** Reads a 64-bit value; exact up to 2^53, which is far beyond any file size. */
export function uint64(bytes: Uint8Array, offset: number): number {
  return uint32(bytes, offset) * 0x100000000 + uint32(bytes, offset + 4);
}

/**
 * Calls [visit] for each box between [start] and [end] until it returns
 * false, the data ends, or a header is malformed.
 */
async function forEachBox(
  source: ByteReader,
  start: number,
  end: number,
  visit: (box: Box) => Promise<boolean> | boolean,
): Promise<void> {
  const limit = Math.min(end, source.size);
  let position = start;
  let visited = 0;
  while (position + 8 <= limit && visited < MAX_BOXES_PER_LEVEL) {
    const header = await source.read(position, 16);
    if (header.length < 8) return;
    let size = uint32(header, 0);
    const type = fourCc(header, 4);
    let headerSize = 8;
    if (size === 1) {
      if (header.length < 16) return;
      size = uint64(header, 8);
      headerSize = 16;
    } else if (size === 0) {
      size = limit - position; // The box extends to the end of its parent.
    }
    if (size < headerSize) return;
    // A box that claims to be longer than its parent is truncated; clamp it
    // so that its position is still recorded.
    const boxEnd = Math.min(position + size, limit);
    const proceed = await visit({ type, start: position, headerSize, end: boxEnd, declaredEnd: position + size });
    if (!proceed) return;
    if (boxEnd <= position) return;
    position += size;
    visited++;
  }
}

/** Scans [source]. Never throws for malformed input; it returns what it could read. */
export async function scanContainer(source: ByteReader): Promise<ContainerScan> {
  const scan: ContainerScan = {
    container: null,
    majorBrand: null,
    compatibleBrands: [],
    moovOffset: null,
    mdatOffset: null,
    isFragmented: false,
    locationEntries: [],
    deviceEntries: [],
    tracks: [],
    topLevel: [],
    isTruncated: false,
  };
  try {
    const magic = await source.read(0, 64);
    if (magic.length >= 4 && magic[0] === 0x1a && magic[1] === 0x45 && magic[2] === 0xdf && magic[3] === 0xa3) {
      const head = String.fromCharCode(...magic);
      scan.container = head.includes('webm') ? 'webm' : 'matroska';
    } else {
      scan.container = await scanTopLevel(source, scan);
    }
  } catch {
    // Malformed sizes or an unreadable source yield a partial scan.
  }
  return scan;
}

async function scanTopLevel(source: ByteReader, scan: ContainerScan): Promise<string | null> {
  let recognised = false;
  await forEachBox(source, 0, source.size, async (box) => {
    if (scan.topLevel.length === 0 && !TOP_LEVEL_TYPES.has(box.type)) {
      return false; // Not an ISO base media file.
    }
    recognised = true;
    scan.topLevel.push({ type: box.type, start: box.start, end: box.end, headerSize: box.headerSize });
    if (box.declaredEnd > source.size) scan.isTruncated = true;
    switch (box.type) {
      case 'ftyp':
        await readBrands(source, box, scan);
        break;
      case 'moov':
        if (scan.moovOffset === null) {
          scan.moovOffset = box.start;
          await scanMoov(source, box, scan);
        }
        break;
      case 'mdat':
        if (scan.mdatOffset === null) scan.mdatOffset = box.start;
        break;
      case 'moof':
        scan.isFragmented = true;
        break;
      case 'uuid':
        if (await isXmpUuid(source, box)) scan.deviceEntries.push('uuid:xmp');
        break;
    }
    return true;
  });
  if (!recognised) return null;
  const brand = scan.majorBrand;
  if (brand === null) return scan.moovOffset !== null ? 'mov' : null;
  if (brand === 'qt  ') return 'mov';
  if (brand.startsWith('3gp') || brand.startsWith('3g2')) return '3gp';
  return 'mp4';
}

async function readBrands(source: ByteReader, box: Box, scan: ContainerScan): Promise<void> {
  const length = Math.min(bodySize(box), 4096);
  if (length < 8) return;
  const bytes = await source.read(bodyStart(box), length);
  if (bytes.length < 8) return;
  scan.majorBrand = fourCc(bytes, 0);
  for (let offset = 8; offset + 4 <= bytes.length; offset += 4) {
    scan.compatibleBrands.push(fourCc(bytes, offset));
  }
}

async function scanMoov(source: ByteReader, moov: Box, scan: ContainerScan): Promise<void> {
  await forEachBox(source, bodyStart(moov), moov.end, async (box) => {
    switch (box.type) {
      case 'udta':
        await scanUserData(source, box, scan);
        break;
      case 'meta':
        await scanMeta(source, box, scan);
        break;
      case 'trak':
        await scanTrack(source, box, scan);
        break;
      case 'mvex':
        scan.isFragmented = true;
        break;
      case 'uuid':
        if (await isXmpUuid(source, box)) scan.deviceEntries.push('uuid:xmp');
        break;
    }
    return true;
  });
}

async function scanUserData(source: ByteReader, udta: Box, scan: ContainerScan): Promise<void> {
  await forEachBox(source, bodyStart(udta), udta.end, async (box) => {
    if (LOCATION_BOXES.has(box.type)) scan.locationEntries.push(`udta:${box.type}`);
    else if (DEVICE_BOXES.has(box.type)) scan.deviceEntries.push(`udta:${box.type}`);
    else if (box.type === 'meta') await scanMeta(source, box, scan);
    return true;
  });
}

/**
 * `meta` is a full box (four bytes of version and flags) in ISO files but a
 * plain container in QuickTime files. The first child tells which.
 */
async function scanMeta(source: ByteReader, meta: Box, scan: ContainerScan): Promise<void> {
  const probe = await source.read(bodyStart(meta), 8);
  if (probe.length < 8) return;
  const childrenStart = META_CHILD_TYPES.has(fourCc(probe, 4)) ? bodyStart(meta) : bodyStart(meta) + 4;
  await forEachBox(source, childrenStart, meta.end, async (box) => {
    if (box.type === 'keys') {
      await readKeys(source, box, scan);
    } else if (box.type === 'ilst') {
      await forEachBox(source, bodyStart(box), box.end, (item) => {
        if (LOCATION_BOXES.has(item.type)) scan.locationEntries.push(`ilst:${item.type}`);
        else if (DEVICE_BOXES.has(item.type)) scan.deviceEntries.push(`ilst:${item.type}`);
        return true;
      });
    }
    return true;
  });
}

async function readKeys(source: ByteReader, keys: Box, scan: ContainerScan): Promise<void> {
  const length = bodySize(keys);
  if (length < 8 || length > MAX_SMALL_BOX_BYTES) return;
  const bytes = await source.read(bodyStart(keys), length);
  if (bytes.length < length) return;
  const count = uint32(bytes, 4);
  let offset = 8;
  const decoder = new TextDecoder('utf-8');
  for (let index = 0; index < count && offset + 8 <= length; index++) {
    const entrySize = uint32(bytes, offset);
    if (entrySize < 8 || offset + entrySize > length) break;
    const key = decoder.decode(bytes.subarray(offset + 8, offset + entrySize));
    if (isLocationKey(key)) scan.locationEntries.push(`keys:${key}`);
    else if (isDeviceKey(key)) scan.deviceEntries.push(`keys:${key}`);
    offset += entrySize;
  }
}

async function scanTrack(source: ByteReader, trak: Box, scan: ContainerScan): Promise<void> {
  let handler: string | null = null;
  let sampleEntry: string | null = null;
  let timescale = 0;
  let duration = 0;
  let sampleCount = 0;
  let sampleBytes = 0;
  await forEachBox(source, bodyStart(trak), trak.end, async (level1) => {
    if (level1.type !== 'mdia') return true;
    await forEachBox(source, bodyStart(level1), level1.end, async (mdia) => {
      if (mdia.type === 'mdhd') {
        const bytes = await source.read(bodyStart(mdia), Math.min(36, bodySize(mdia)));
        if (bytes.length >= 20 && bytes[0] === 0) {
          timescale = uint32(bytes, 12);
          duration = uint32(bytes, 16);
        } else if (bytes.length >= 32 && bytes[0] === 1) {
          timescale = uint32(bytes, 20);
          duration = uint64(bytes, 24);
        }
      } else if (mdia.type === 'hdlr') {
        const bytes = await source.read(bodyStart(mdia), 12);
        if (bytes.length === 12) handler = fourCc(bytes, 8);
      } else if (mdia.type === 'minf') {
        await forEachBox(source, bodyStart(mdia), mdia.end, async (minf) => {
          if (minf.type !== 'stbl') return true;
          await forEachBox(source, bodyStart(minf), minf.end, async (stbl) => {
            if (stbl.type === 'stsd') {
              const bytes = await source.read(bodyStart(stbl), 16);
              if (bytes.length === 16 && uint32(bytes, 4) > 0) sampleEntry = fourCc(bytes, 12);
            } else if (stbl.type === 'stsz') {
              const sizes = await readSampleSizes(source, stbl);
              if (sizes) [sampleCount, sampleBytes] = sizes;
            } else if (stbl.type === 'stz2') {
              const sizes = await readCompactSampleSizes(source, stbl);
              if (sizes) [sampleCount, sampleBytes] = sizes;
            }
            return true;
          });
          return true;
        });
      }
      return true;
    });
    return true;
  });
  if (handler === null) return;
  scan.tracks.push({
    handlerType: handler,
    sampleEntry,
    sampleCount,
    totalSampleBytes: sampleBytes,
    timescale,
    durationInTimescale: duration,
  });
}

/** Returns the sample count and the sum of all sample sizes of an `stsz` box. */
async function readSampleSizes(source: ByteReader, stsz: Box): Promise<[number, number] | null> {
  if (bodySize(stsz) < 12) return null;
  const header = await source.read(bodyStart(stsz), 12);
  if (header.length < 12) return null;
  const uniformSize = uint32(header, 4);
  const count = uint32(header, 8);
  if (uniformSize !== 0) return [count, uniformSize * count];
  const tableBytes = count * 4;
  if (tableBytes > bodySize(stsz) - 12) return null;
  let total = 0;
  let position = bodyStart(stsz) + 12;
  let remaining = tableBytes;
  while (remaining > 0) {
    const length = Math.min(remaining, TABLE_CHUNK_BYTES);
    const chunk = await source.read(position, length);
    if (chunk.length < length) return null;
    for (let offset = 0; offset < length; offset += 4) total += uint32(chunk, offset);
    position += length;
    remaining -= length;
  }
  return [count, total];
}

/** As [readSampleSizes], for the compact `stz2` variant. */
async function readCompactSampleSizes(source: ByteReader, stz2: Box): Promise<[number, number] | null> {
  if (bodySize(stz2) < 12) return null;
  const header = await source.read(bodyStart(stz2), 12);
  if (header.length < 12) return null;
  const fieldSize = header[7]!;
  const count = uint32(header, 8);
  let tableBytes: number;
  if (fieldSize === 4) tableBytes = Math.floor((count + 1) / 2);
  else if (fieldSize === 8) tableBytes = count;
  else if (fieldSize === 16) tableBytes = count * 2;
  else return null;
  if (tableBytes > bodySize(stz2) - 12 || tableBytes > MAX_SMALL_BOX_BYTES * 16) return null;
  const table = await source.read(bodyStart(stz2) + 12, tableBytes);
  if (table.length < tableBytes) return null;
  let total = 0;
  for (let i = 0; i < count; i++) {
    if (fieldSize === 4) {
      const byte = table[i >> 1]!;
      total += i % 2 === 0 ? byte >> 4 : byte & 0x0f;
    } else if (fieldSize === 8) {
      total += table[i]!;
    } else {
      total += (table[i * 2]! << 8) | table[i * 2 + 1]!;
    }
  }
  return [count, total];
}

async function isXmpUuid(source: ByteReader, box: Box): Promise<boolean> {
  if (bodySize(box) < 16) return false;
  const bytes = await source.read(bodyStart(box), 16);
  return bytes.length === 16 && XMP_UUID.every((value, index) => bytes[index] === value);
}
