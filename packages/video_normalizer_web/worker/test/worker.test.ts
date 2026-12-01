import assert from 'node:assert/strict';
import { test } from 'node:test';

import { BlobSink } from '../src/blob_sink.ts';
import { ArrayReader, isFastStart, scanContainer, trackBitrate } from '../src/boxes.ts';
import { avcCodecString, parseAacProfile, parseAvcC, parseCodecString, parseHvcC } from '../src/codec_config.ts';
import { moveIndexToFront, shiftChunkOffsets } from '../src/faststart.ts';
import { FrameSelector, TrackSynchronizer, nominalFrameRate } from '../src/frames.ts';
import { levelLimits, levelViolation, parseSps, readAvcRecord, setInBandLevel, setRecordLevel } from '../src/sps.ts';

const hex = (text: string): Uint8Array => Uint8Array.from(text.match(/../g)!.map((pair) => Number.parseInt(pair, 16)));
const ascii = (text: string): number[] => [...text].map((c) => c.charCodeAt(0));
const u32 = (value: number): number[] => [(value >>> 24) & 255, (value >>> 16) & 255, (value >>> 8) & 255, value & 255];
const box = (type: string, ...payload: (number[] | Uint8Array)[]): number[] => {
  const body = payload.flatMap((part) => [...part]);
  return [...u32(body.length + 8), ...ascii(type), ...body];
};

// Recorded from Chrome 158 on Windows: what the hardware and the software
// encoder return for a request of avc1.4D001F at 1280x720.
const HARDWARE_AVCC = hex('014d0029ffe10019674d002995b814016ec044000003000400000300f236870cb801000468ee3c80');
const SOFTWARE_AVCC = hex('014d4c1fffe10012674d4c1f8c6805005ba6a021a020f08846a001000468ce3c80');

const firstSps = (record: Uint8Array) => {
  const parsed = readAvcRecord(record)!;
  return parseSps(record.subarray(parsed.spsRanges[0]!.start, parsed.spsRanges[0]!.end))!;
};

test('SPS of the hardware encoder: Main, declared 4.1, 80x45 macroblocks', () => {
  assert.equal(readAvcRecord(HARDWARE_AVCC)!.nalLengthSize, 4);
  const sps = firstSps(HARDWARE_AVCC);
  assert.equal(sps.profileIdc, 77);
  assert.equal(sps.levelIdc, 41);
  assert.equal(sps.widthInMacroblocks, 80);
  assert.equal(sps.heightInMacroblocks, 45);
  assert.ok(sps.maxNumRefFrames >= 1 && sps.maxNumRefFrames <= 5);
  assert.equal(levelViolation(sps, levelLimits(31)!, 30, 2_500_000), null);
});

test('SPS of the software encoder declares the requested level', () => {
  const sps = firstSps(SOFTWARE_AVCC);
  assert.equal(sps.levelIdc, 31);
  assert.equal(sps.widthInMacroblocks, 80);
  assert.equal(sps.heightInMacroblocks, 45);
});

test('a stream that needs more than the level allows is reported', () => {
  const sps = firstSps(HARDWARE_AVCC);
  assert.match(levelViolation(sps, levelLimits(30)!, 30, 2_500_000)!, /frame size/);
  assert.match(levelViolation(sps, levelLimits(31)!, 60, 2_500_000)!, /macroblocks per second/);
  assert.match(levelViolation(sps, levelLimits(31)!, 30, 20_000_000)!, /bitrate/);
  assert.match(levelViolation({ ...sps, maxNumRefFrames: 6 }, levelLimits(31)!, 30, 2_500_000)!, /reference frames/);
  assert.match(levelViolation({ ...sps, maxDecFrameBuffering: 9 }, levelLimits(31)!, 30, 2_500_000)!, /decoded picture buffer/);
});

test('the level is rewritten in the record and in-band, and nowhere else', () => {
  const record = HARDWARE_AVCC.slice();
  const parsed = readAvcRecord(record)!;
  setRecordLevel(record, parsed, 31);
  assert.equal(record[3], 31);
  assert.equal(firstSps(record).levelIdc, 31);
  assert.equal(parseAvcC(record)!.levelTimesTen, 31);
  const changed = [...record].filter((byte, index) => byte !== HARDWARE_AVCC[index]).length;
  assert.equal(changed, 2);

  const sps = [...HARDWARE_AVCC.subarray(parsed.spsRanges[0]!.start, parsed.spsRanges[0]!.end)];
  const idr = [0x65, 0x29, 0x29, 0x29, 0x29];
  const unit = Uint8Array.from([...u32(2), 0x09, 0x10, ...u32(sps.length), ...sps, ...u32(idr.length), ...idr]);
  assert.equal(setInBandLevel(unit, 4, 31), 1);
  assert.equal(unit[4 + 2 + 4 + 3], 31);
  assert.deepEqual([...unit.subarray(unit.length - 5)], idr);
});

test('codec configuration records', () => {
  assert.deepEqual(parseAvcC(HARDWARE_AVCC), { profile: 'main', levelTimesTen: 41, bitDepth: 8 });
  assert.deepEqual(parseAvcC(Uint8Array.of(1, 66, 0xc0, 30, 0xff, 0xe0)), {
    profile: 'constrained_baseline',
    levelTimesTen: 30,
    bitDepth: 8,
  });
  assert.deepEqual(parseAvcC(Uint8Array.of(1, 110, 0, 40, 0xff, 0xe0)), { profile: 'high10', levelTimesTen: 40, bitDepth: null });
  const hvcc = new Uint8Array(23);
  hvcc[1] = 2;
  hvcc[12] = 120;
  hvcc[17] = 0xfa;
  assert.deepEqual(parseHvcC(hvcc), { profile: 'main10', levelTimesTen: 40, bitDepth: 10 });
  assert.deepEqual(parseCodecString('vp09.02.31.10.01.09.14.09.00'), { profile: 'profile2', levelTimesTen: 31, bitDepth: 10 });
  assert.deepEqual(parseCodecString('av01.0.08M.08'), { profile: 'main', levelTimesTen: null, bitDepth: 8 });
  assert.equal(parseAacProfile(hex('1190')), 'lc');
  assert.equal(parseAacProfile(hex('2b92')), 'he');
  assert.equal(avcCodecString('main', 31), 'avc1.4D001F');
  assert.equal(avcCodecString('high', 40), 'avc1.640028');
  assert.equal(avcCodecString('baseline', 30), 'avc1.42E01E');
});

test('nominal frame rate: mean for rounded constant intervals, median for variable ones', () => {
  const webm = Array.from({ length: 90 }, (_, i) => Math.round((i * 1000) / 30) * 1000);
  assert.ok(Math.abs(nominalFrameRate(webm)! - 30) < 0.02);
  const variable = [0, 33333, 66667, 166667, 200000, 233333, 266667, 400000, 433333];
  assert.ok(Math.abs(nominalFrameRate(variable)! - 30) < 0.1);
  assert.equal(nominalFrameRate([0, 33333]), null);
  assert.ok(Math.abs(nominalFrameRate([66667, 0, 33333, 100000])! - 30) < 0.01);
});

test('frame selection', () => {
  const keep = new FrameSelector('keep', 1, null);
  assert.ok([0, 0.01, 0.02].every((t) => keep.keep(t)));
  const half = new FrameSelector('decimate', 2, null);
  assert.deepEqual(
    [0, 1, 2, 3, 4].map((i) => half.keep(i / 60)),
    [true, false, true, false, true],
  );

  const count = (selector: FrameSelector, times: number[]) => times.filter((t) => selector.keep(t)).length;
  // 60 fps for ten seconds capped at 30: half the frames.
  assert.equal(count(new FrameSelector('cap', 1, 30), Array.from({ length: 600 }, (_, i) => i / 60)), 300);
  // 30 fps with millisecond timestamps loses nothing.
  const rounded = Array.from({ length: 300 }, (_, i) => Math.round((i * 1000) / 30) / 1000);
  assert.equal(count(new FrameSelector('cap', 1, 30), rounded), 300);
  // 50 fps capped at 30 never exceeds 30 per second.
  const kept = count(new FrameSelector('cap', 1, 30), Array.from({ length: 500 }, (_, i) => i / 50));
  assert.ok(kept <= 301 && kept >= 240, `${kept}`);
});

test('the synchronizer holds back the track that is ahead', async () => {
  const sync = new TrackSynchronizer(1);
  sync.declare('video');
  sync.declare('audio');
  let videoDone = false;
  const video = sync.advance('video', 5).then(() => {
    videoDone = true;
  });
  await sync.advance('audio', 0.5);
  await Promise.resolve();
  assert.equal(videoDone, false);
  await sync.advance('audio', 4.5);
  await video;
  assert.equal(videoDone, true);
  const waiting = sync.advance('video', 50);
  sync.close('audio');
  await waiting;

  const released = new TrackSynchronizer(1);
  released.declare('a');
  released.declare('b');
  released.releaseAll();
  await released.advance('a', 100);
});

const stsz = box('stsz', u32(0), u32(0), u32(3), u32(100), u32(200), u32(300));
const track = (handler: string, entry: string, offsets: number[]) =>
  box(
    'trak',
    box(
      'mdia',
      box('mdhd', u32(0), u32(0), u32(0), u32(1000), u32(2000), u32(0)),
      box('hdlr', u32(0), u32(0), ascii(handler), u32(0), u32(0), u32(0), [0]),
      box(
        'minf',
        box(
          'stbl',
          box('stsd', u32(0), u32(1), u32(16), ascii(entry), u32(0), u32(0)),
          stsz,
          box('stco', u32(0), u32(offsets.length), ...offsets.map(u32)),
        ),
      ),
    ),
  );

test('box scan: brands, tracks, metadata, layout', async () => {
  const ftyp = box('ftyp', ascii('isom'), u32(512), ascii('isom'), ascii('mp41'));
  const mdat = box('mdat', new Uint8Array(600));
  const moov = box(
    'moov',
    track('vide', 'avc1', [ftyp.length + 8]),
    track('soun', 'mp4a', [ftyp.length + 308]),
    track('text', 'tx3g', [ftyp.length + 508]),
    box('udta', box('©xyz', ascii('+52.5+013.4/')), box('©mak', ascii('Acme'))),
  );
  const scan = await scanContainer(new ArrayReader(Uint8Array.from([...ftyp, ...mdat, ...moov])));
  assert.equal(scan.container, 'mp4');
  assert.equal(scan.majorBrand, 'isom');
  assert.equal(isFastStart(scan), false);
  assert.deepEqual(
    scan.tracks.map((t) => `${t.handlerType}/${t.sampleEntry}/${t.sampleCount}/${t.totalSampleBytes}`),
    ['vide/avc1/3/600', 'soun/mp4a/3/600', 'text/tx3g/3/600'],
  );
  assert.equal(trackBitrate(scan.tracks[0]!), 2400);
  assert.deepEqual(scan.locationEntries, ['udta:©xyz']);
  assert.deepEqual(scan.deviceEntries, ['udta:©mak']);
  assert.equal(scan.isTruncated, false);

  const cut = await scanContainer(new ArrayReader(Uint8Array.from([...ftyp, ...moov, ...mdat.slice(0, 100)])));
  assert.equal(cut.isTruncated, true);
  assert.equal(isFastStart(cut), true);
  const text = await scanContainer(new ArrayReader(Uint8Array.from(ascii('this is not a video file at all'))));
  assert.equal(text.container, null);
  const webm = await scanContainer(new ArrayReader(Uint8Array.from([0x1a, 0x45, 0xdf, 0xa3, ...ascii('....webm')])));
  assert.equal(webm.container, 'webm');
  const mov = await scanContainer(new ArrayReader(Uint8Array.from([...box('ftyp', ascii('qt  '), u32(0)), ...moov])));
  assert.equal(mov.container, 'mov');
});

test('fast start: the index moves to the front and the offsets follow', async () => {
  const ftyp = box('ftyp', ascii('isom'), u32(512), ascii('isom'));
  const media = Uint8Array.from({ length: 600 }, (_, i) => i % 251);
  const mdat = box('mdat', media);
  const mediaStart = ftyp.length + 8;
  const moov = box('moov', track('vide', 'avc1', [mediaStart, mediaStart + 100]), track('soun', 'mp4a', [mediaStart + 300]));
  const original = [...ftyp, ...mdat, ...moov];
  const result = await moveIndexToFront(new Blob([Uint8Array.from(original)]));
  assert.equal(result.moved, true);
  assert.equal(result.indexBytes, moov.length);
  assert.equal(result.blob.type, 'video/mp4');
  const bytes = new Uint8Array(await result.blob.arrayBuffer());
  assert.equal(bytes.length, original.length);
  const scan = await scanContainer(new ArrayReader(bytes));
  assert.deepEqual(
    scan.topLevel.map((b) => b.type),
    ['ftyp', 'moov', 'mdat'],
  );
  // Each offset still points at the same media bytes.
  const stco = String.fromCharCode(...bytes).indexOf('stco');
  const firstOffset = (bytes[stco + 12]! << 24) | (bytes[stco + 13]! << 16) | (bytes[stco + 14]! << 8) | bytes[stco + 15]!;
  assert.equal(firstOffset, mediaStart + moov.length);
  assert.deepEqual([...bytes.subarray(firstOffset, firstOffset + 4)], [...media.subarray(0, 4)]);

  assert.equal((await moveIndexToFront(result.blob)).moved, false);
  assert.throws(() => shiftChunkOffsets(Uint8Array.from(moov), 10, { start: 0, end: 10 }), /outside the media data/);
  assert.throws(() => shiftChunkOffsets(Uint8Array.from(moov), 0xffffffff), /4 GiB/);
  await assert.rejects(moveIndexToFront(new Blob([Uint8Array.from([...ftyp, ...mdat])])), /no moov/);
});

test('blob sink: appends, overwrites, detects gaps', async () => {
  const sink = new BlobSink();
  sink.write(Uint8Array.of(1, 2, 3, 4), 0);
  sink.write(Uint8Array.of(5, 6, 7, 8), 4);
  sink.write(Uint8Array.of(9, 9), 3);
  sink.write(Uint8Array.of(7), 0);
  assert.equal(sink.size, 8);
  assert.deepEqual([...new Uint8Array(await sink.toBlob('video/mp4').arrayBuffer())], [7, 2, 3, 9, 9, 6, 7, 8]);
  sink.write(Uint8Array.of(1), 20);
  assert.throws(() => sink.toBlob('video/mp4'), /unwritten/);
});
