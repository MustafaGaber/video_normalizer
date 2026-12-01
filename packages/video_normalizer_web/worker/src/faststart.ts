// Moves the index (`moov`) of a finished MP4 in front of its media data.
//
// The muxer writes the media first and the index last, which needs no
// knowledge of the final size and no buffering. A Blob can be recomposed
// from slices without copying, so the relocation costs only the index:
// its chunk offsets are shifted, and the file becomes [ftyp][moov][mdat].

import { BlobReader, fourCc, scanContainer, uint32, uint64 } from './boxes.ts';
import { NormalizerError } from './errors.ts';

const CONTAINER_BOXES = new Set(['moov', 'trak', 'mdia', 'minf', 'stbl']);
const MAX_UINT32 = 0xffffffff;
/** An index larger than this is not loaded; such a file would be days long. */
export const MAX_INDEX_BYTES = 256 * 1024 * 1024;

function fail(reason: string): never {
  throw new NormalizerError('muxing_failed', `The index could not be moved to the front of the file: ${reason}`, {
    stage: 'finalizing',
    reason,
  });
}

function writeUint32(bytes: Uint8Array, offset: number, value: number): void {
  bytes[offset] = Math.floor(value / 0x1000000) & 0xff;
  bytes[offset + 1] = (value >>> 16) & 0xff;
  bytes[offset + 2] = (value >>> 8) & 0xff;
  bytes[offset + 3] = value & 0xff;
}

/**
 * Returns a copy of [moov] (a complete `moov` box) in which every chunk
 * offset is moved by [shift] bytes.
 *
 * [media], when given, is the half-open byte range the offsets must point
 * into before the move; an offset outside it means the file is not what the
 * muxer is expected to write, and nothing is changed.
 */
export function shiftChunkOffsets(moov: Uint8Array, shift: number, media?: { start: number; end: number }): Uint8Array {
  const out = moov.slice();
  let tables = 0;
  const walk = (start: number, end: number): void => {
    let position = start;
    while (position + 8 <= end) {
      let size = uint32(out, position);
      const type = fourCc(out, position + 4);
      let header = 8;
      if (size === 1) {
        if (position + 16 > end) fail('a box header is cut short');
        size = uint64(out, position + 8);
        header = 16;
      } else if (size === 0) {
        size = end - position;
      }
      if (size < header || position + size > end) fail(`the ${type} box has an impossible size`);
      const payload = position + header;
      const boxEnd = position + size;
      if (CONTAINER_BOXES.has(type)) {
        walk(payload, boxEnd);
      } else if (type === 'stco' || type === 'co64') {
        const wide = type === 'co64';
        const entrySize = wide ? 8 : 4;
        if (boxEnd - payload < 8) fail(`a ${type} box is too short`);
        const count = uint32(out, payload + 4);
        if (count * entrySize !== boxEnd - payload - 8) fail(`a ${type} box does not match its entry count`);
        for (let i = 0; i < count; i++) {
          const at = payload + 8 + i * entrySize;
          const offset = wide ? uint64(out, at) : uint32(out, at);
          if (media && (offset < media.start || offset >= media.end)) {
            fail(`a chunk offset (${offset}) points outside the media data`);
          }
          const moved = offset + shift;
          if (moved < 0) fail('a chunk offset would become negative');
          if (wide) {
            writeUint32(out, at, Math.floor(moved / 0x100000000));
            writeUint32(out, at + 4, moved % 0x100000000);
          } else {
            if (moved > MAX_UINT32) fail('the output is larger than 4 GiB, which the web implementation does not support');
            writeUint32(out, at, moved);
          }
        }
        tables++;
      }
      position = boxEnd;
    }
  };
  walk(0, out.length);
  if (tables === 0) fail('the index has no chunk offset table');
  return out;
}

export interface FastStartResult {
  blob: Blob;
  indexBytes: number;
  /** False when the index was already in front. */
  moved: boolean;
}

/** Returns [file] with its index in front of the media data. */
export async function moveIndexToFront(file: Blob): Promise<FastStartResult> {
  const scan = await scanContainer(new BlobReader(file));
  const boxes = scan.topLevel;
  if (scan.isTruncated) fail('the written file is incomplete');
  if (scan.isFragmented) fail('the written file is fragmented');
  const moovIndex = boxes.findIndex((box) => box.type === 'moov');
  const mdatIndex = boxes.findIndex((box) => box.type === 'mdat');
  if (moovIndex < 0) fail('the written file has no moov box');
  if (mdatIndex < 0) fail('the written file has no mdat box');
  const moovBox = boxes[moovIndex]!;
  const mdatBox = boxes[mdatIndex]!;
  const indexBytes = moovBox.end - moovBox.start;
  if (moovIndex < mdatIndex) {
    return { blob: file, indexBytes, moved: false };
  }
  if (moovIndex !== boxes.length - 1) fail('data follows the moov box');
  if (boxes.filter((box) => box.type === 'moov').length !== 1) fail('the written file has several moov boxes');
  if (indexBytes > MAX_INDEX_BYTES) fail(`the index is ${indexBytes} bytes`);

  // Everything before the media data is kept in place, except padding.
  const head = boxes.slice(0, mdatIndex).filter((box) => box.type !== 'free' && box.type !== 'skip' && box.type !== 'wide');
  const headBytes = head.reduce((sum, box) => sum + (box.end - box.start), 0);
  const shift = headBytes + indexBytes - mdatBox.start;

  const moov = new Uint8Array(await file.slice(moovBox.start, moovBox.end).arrayBuffer());
  const shifted = shiftChunkOffsets(moov, shift, { start: mdatBox.start, end: moovBox.start });
  const parts: BlobPart[] = head.map((box) => file.slice(box.start, box.end));
  parts.push(shifted as Uint8Array<ArrayBuffer>);
  parts.push(file.slice(mdatBox.start, moovBox.start));
  return { blob: new Blob(parts, { type: 'video/mp4' }), indexBytes, moved: true };
}
