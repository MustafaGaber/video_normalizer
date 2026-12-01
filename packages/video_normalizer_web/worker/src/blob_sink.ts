// Collects what the muxer writes into a Blob.
//
// Every write is handed to the browser's blob storage at once, so the bytes
// do not stay in the worker's heap. Writes may arrive at any position: later
// writes replace earlier bytes (the muxer patches box sizes when it finishes).

import { NormalizerError } from './errors.ts';

interface Part {
  start: number;
  end: number;
  blob: Blob;
}

export class BlobSink {
  /** Sorted by position, never overlapping. */
  private parts: Part[] = [];
  private length = 0;
  private writes = 0;

  /** The number of bytes from the start to the end of the last byte written. */
  get size(): number {
    return this.length;
  }

  get writeCount(): number {
    return this.writes;
  }

  write(data: Uint8Array, position: number): void {
    if (data.byteLength === 0) return;
    this.writes++;
    const start = position;
    const end = position + data.byteLength;
    // The Blob constructor copies, so the caller may reuse its buffer.
    const part: Part = { start, end, blob: new Blob([data as Uint8Array<ArrayBuffer>]) };
    if (start >= this.length) {
      this.parts.push(part);
      this.length = end;
      return;
    }
    const next: Part[] = [];
    for (const existing of this.parts) {
      if (existing.end <= start || existing.start >= end) {
        next.push(existing);
        continue;
      }
      if (existing.start < start) {
        next.push({ start: existing.start, end: start, blob: existing.blob.slice(0, start - existing.start) });
      }
      if (existing.end > end) {
        next.push({ start: end, end: existing.end, blob: existing.blob.slice(end - existing.start) });
      }
    }
    next.push(part);
    next.sort((a, b) => a.start - b.start);
    this.parts = next;
    this.length = Math.max(this.length, end);
  }

  /** The collected bytes as one Blob. Fails when a range was never written. */
  toBlob(type: string): Blob {
    let expected = 0;
    for (const part of this.parts) {
      if (part.start !== expected) {
        throw new NormalizerError('muxing_failed', `The muxer left bytes ${expected}..${part.start} unwritten.`, {
          stage: 'finalizing',
          reason: 'gap_in_output',
        });
      }
      expected = part.end;
    }
    return new Blob(this.parts.map((part) => part.blob), { type });
  }

  /** Drops every reference, so the browser can free the storage. */
  clear(): void {
    this.parts = [];
    this.length = 0;
  }
}
