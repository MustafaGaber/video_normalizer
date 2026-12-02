#!/usr/bin/env python3
"""Minimal ISO base media (MP4/MOV) box utilities used by the test tooling.

Development tool only. It is never bundled with the package and never used at
run time.

It can:
  * list the top-level boxes of a file (to check that `moov` precedes `mdat`);
  * report location and device metadata entries;
  * inject an Android-style `udta/\xa9xyz` location box into a file, patching
    the chunk offsets when `moov` precedes the media data.

Only box headers and `moov` are read; media data is copied, never parsed.
"""

from __future__ import annotations

import struct
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import BinaryIO, Iterator

CONTAINER_BOXES = {b"moov", b"trak", b"mdia", b"minf", b"stbl", b"udta", b"edts", b"dinf"}
LOCATION_BOXES = {b"\xa9xyz", b"loci"}
DEVICE_BOXES = {b"\xa9mak", b"\xa9mod", b"\xa9swr", b"XMP_"}
DEVICE_KEYS = {
    "com.apple.quicktime.make",
    "com.apple.quicktime.model",
    "com.apple.quicktime.software",
    "com.android.manufacturer",
    "com.android.model",
    "com.android.version",
}
META_CHILDREN = {b"hdlr", b"keys", b"ilst", b"mhdr", b"free", b"skip", b"xml ", b"dinf", b"iloc"}


@dataclass
class Box:
    type: bytes
    start: int
    header_size: int
    size: int

    @property
    def body_start(self) -> int:
        return self.start + self.header_size

    @property
    def end(self) -> int:
        return self.start + self.size

    @property
    def name(self) -> str:
        return self.type.decode("latin-1")


def iter_boxes(f: BinaryIO, start: int, end: int) -> Iterator[Box]:
    """Yields the boxes between `start` and `end`."""
    position = start
    while position + 8 <= end:
        f.seek(position)
        header = f.read(8)
        if len(header) < 8:
            return
        size, box_type = struct.unpack(">I4s", header)
        header_size = 8
        if size == 1:
            large = f.read(8)
            if len(large) < 8:
                return
            size = struct.unpack(">Q", large)[0]
            header_size = 16
        elif size == 0:
            size = end - position
        if size < header_size:
            return
        yield Box(box_type, position, header_size, size)
        position += size


def top_level_boxes(path: Path) -> list[Box]:
    with path.open("rb") as f:
        return list(iter_boxes(f, 0, path.stat().st_size))


def is_fast_start(path: Path) -> bool | None:
    """True when `moov` precedes `mdat`; None when either is missing."""
    moov = mdat = None
    for box in top_level_boxes(path):
        if box.type == b"moov" and moov is None:
            moov = box.start
        elif box.type == b"mdat" and mdat is None:
            mdat = box.start
    if moov is None or mdat is None:
        return None
    return moov < mdat


def major_brand(path: Path) -> str | None:
    with path.open("rb") as f:
        for box in iter_boxes(f, 0, path.stat().st_size):
            if box.type == b"ftyp":
                f.seek(box.body_start)
                return f.read(4).decode("latin-1")
            break
    return None


def _scan_meta(f: BinaryIO, meta: Box, found: dict[str, list[str]]) -> None:
    f.seek(meta.body_start)
    probe = f.read(8)
    if len(probe) < 8:
        return
    # `meta` is a full box in ISO files and a plain container in QuickTime.
    start = meta.body_start if probe[4:8] in META_CHILDREN else meta.body_start + 4
    for box in iter_boxes(f, start, meta.end):
        if box.type == b"keys":
            f.seek(box.body_start)
            data = f.read(box.size - box.header_size)
            if len(data) < 8:
                continue
            count = struct.unpack(">I", data[4:8])[0]
            offset = 8
            for _ in range(count):
                if offset + 8 > len(data):
                    break
                entry_size = struct.unpack(">I", data[offset : offset + 4])[0]
                if entry_size < 8:
                    break
                key = data[offset + 8 : offset + entry_size].decode("utf-8", "replace")
                if key.startswith("com.apple.quicktime.location"):
                    found["location"].append(f"keys:{key}")
                elif key in DEVICE_KEYS:
                    found["device"].append(f"keys:{key}")
                offset += entry_size
        elif box.type == b"ilst":
            for item in iter_boxes(f, box.body_start, box.end):
                if item.type in LOCATION_BOXES:
                    found["location"].append(f"ilst:{item.name}")
                elif item.type in DEVICE_BOXES:
                    found["device"].append(f"ilst:{item.name}")


def identifying_metadata(path: Path) -> dict[str, list[str]]:
    """Returns the location and device metadata entries found in `moov`."""
    found: dict[str, list[str]] = {"location": [], "device": []}
    size = path.stat().st_size
    with path.open("rb") as f:
        for top in iter_boxes(f, 0, size):
            if top.type != b"moov":
                continue
            for box in iter_boxes(f, top.body_start, top.end):
                if box.type == b"udta":
                    for item in iter_boxes(f, box.body_start, box.end):
                        if item.type in LOCATION_BOXES:
                            found["location"].append(f"udta:{item.name}")
                        elif item.type in DEVICE_BOXES:
                            found["device"].append(f"udta:{item.name}")
                        elif item.type == b"meta":
                            _scan_meta(f, item, found)
                elif box.type == b"meta":
                    _scan_meta(f, box, found)
    return found


def _patch_chunk_offsets(moov: bytearray, delta: int) -> int:
    """Adds `delta` to every chunk offset inside a `moov` payload. Returns the count."""
    patched = 0

    def walk(start: int, end: int) -> None:
        nonlocal patched
        position = start
        while position + 8 <= end:
            size, box_type = struct.unpack(">I4s", moov[position : position + 8])
            header = 8
            if size == 1:
                size = struct.unpack(">Q", moov[position + 8 : position + 16])[0]
                header = 16
            if size < header:
                return
            body = position + header
            if box_type in CONTAINER_BOXES:
                walk(body, position + size)
            elif box_type == b"stco":
                count = struct.unpack(">I", moov[body + 4 : body + 8])[0]
                for i in range(count):
                    at = body + 8 + i * 4
                    value = struct.unpack(">I", moov[at : at + 4])[0] + delta
                    moov[at : at + 4] = struct.pack(">I", value)
                    patched += 1
            elif box_type == b"co64":
                count = struct.unpack(">I", moov[body + 4 : body + 8])[0]
                for i in range(count):
                    at = body + 8 + i * 8
                    value = struct.unpack(">Q", moov[at : at + 8])[0] + delta
                    moov[at : at + 8] = struct.pack(">Q", value)
                    patched += 1
            position += size

    walk(8, len(moov))
    return patched


def inject_location(source: Path, destination: Path, iso6709: str = "+37.7749-122.4194/") -> None:
    """Writes a copy of `source` with an Android-style `udta/\xa9xyz` box.

    This is what the Android camera and `MediaMuxer.setLocation` produce: a
    `\xa9xyz` box in `moov/udta` holding a two-byte length, a two-byte
    language code and the ISO 6709 string.
    """
    text = iso6709.encode("ascii")
    xyz_payload = struct.pack(">HH", len(text), 0x15C7) + text
    xyz = struct.pack(">I4s", 8 + len(xyz_payload), b"\xa9xyz") + xyz_payload

    boxes = top_level_boxes(source)
    moov_box = next((b for b in boxes if b.type == b"moov"), None)
    mdat_box = next((b for b in boxes if b.type == b"mdat"), None)
    if moov_box is None or mdat_box is None:
        raise ValueError(f"{source}: not an MP4 with moov and mdat")
    if moov_box.header_size != 8:
        raise ValueError(f"{source}: 64-bit moov boxes are not supported")

    with source.open("rb") as f:
        f.seek(moov_box.start)
        moov = bytearray(f.read(moov_box.size))

        # Append to an existing udta, or add a new one at the end of moov.
        udta_at = None
        position = 8
        while position + 8 <= len(moov):
            size, box_type = struct.unpack(">I4s", moov[position : position + 8])
            if size < 8:
                break
            if box_type == b"udta":
                udta_at = position
                break
            position += size
        if udta_at is not None:
            udta_size = struct.unpack(">I", moov[udta_at : udta_at + 4])[0]
            insert_at = udta_at + udta_size
            moov[insert_at:insert_at] = xyz
            moov[udta_at : udta_at + 4] = struct.pack(">I", udta_size + len(xyz))
            delta = len(xyz)
        else:
            udta = struct.pack(">I4s", 8 + len(xyz), b"udta") + xyz
            moov.extend(udta)
            delta = len(udta)
        moov[0:4] = struct.pack(">I", len(moov))

        # Media data moves only when moov sits in front of it.
        if moov_box.start < mdat_box.start:
            if _patch_chunk_offsets(moov, delta) == 0:
                raise ValueError(f"{source}: no chunk offset tables found")

        with destination.open("wb") as out:
            f.seek(0)
            out.write(f.read(moov_box.start))
            out.write(moov)
            f.seek(moov_box.end)
            while True:
                chunk = f.read(1 << 20)
                if not chunk:
                    break
                out.write(chunk)


def inject_dolby_vision(source: Path, destination: Path, profile: int = 8, level: int = 2, compatibility: int = 2) -> None:
    """Writes a copy of `source` whose HEVC or H.264 video track is tagged as Dolby Vision.

    A Dolby Vision configuration box (`dvvC` for profiles above 7, `dvcC`
    otherwise) is appended to the video sample entry. Readers then report the
    track as `video/dolby-vision` with the codec string `dvhe.08.02` (for the
    defaults), while the samples stay the plain stream they were: the shape
    of a profile 8 file, minus the per-frame metadata, which decoders for the
    base layer ignore anyway.
    """
    payload = struct.pack(">BBHB", 1, 0, (profile << 9) | (level << 3) | 0b101, compatibility << 4) + bytes(19)
    config = struct.pack(">I4s", 8 + len(payload), b"dvvC" if profile > 7 else b"dvcC") + payload

    boxes = top_level_boxes(source)
    moov_box = next((b for b in boxes if b.type == b"moov"), None)
    mdat_box = next((b for b in boxes if b.type == b"mdat"), None)
    if moov_box is None or mdat_box is None:
        raise ValueError(f"{source}: not an MP4 with moov and mdat")
    if moov_box.header_size != 8:
        raise ValueError(f"{source}: 64-bit moov boxes are not supported")

    def children(data: bytearray, start: int, end: int) -> Iterator[tuple[int, int, bytes]]:
        position = start
        while position + 8 <= end:
            size, box_type = struct.unpack(">I4s", data[position : position + 8])
            if size < 8:
                return
            yield position, size, box_type
            position += size

    def child(data: bytearray, start: int, end: int, wanted: bytes) -> tuple[int, int] | None:
        return next(((at, size) for at, size, box_type in children(data, start, end) if box_type == wanted), None)

    with source.open("rb") as f:
        f.seek(moov_box.start)
        moov = bytearray(f.read(moov_box.size))

        # moov / trak (the video one) / mdia / minf / stbl / stsd / first entry
        chain: list[int] | None = None
        for trak_at, trak_size, box_type in children(moov, 8, len(moov)):
            if box_type != b"trak":
                continue
            mdia = child(moov, trak_at + 8, trak_at + trak_size, b"mdia")
            if mdia is None:
                continue
            hdlr = child(moov, mdia[0] + 8, mdia[0] + mdia[1], b"hdlr")
            if hdlr is None or bytes(moov[hdlr[0] + 16 : hdlr[0] + 20]) != b"vide":
                continue
            minf = child(moov, mdia[0] + 8, mdia[0] + mdia[1], b"minf")
            stbl = minf and child(moov, minf[0] + 8, minf[0] + minf[1], b"stbl")
            stsd = stbl and child(moov, stbl[0] + 8, stbl[0] + stbl[1], b"stsd")
            if not stsd:
                continue
            entry_at = stsd[0] + 16  # box header, version and flags, entry count
            chain = [0, trak_at, mdia[0], minf[0], stbl[0], stsd[0], entry_at]
            break
        if chain is None:
            raise ValueError(f"{source}: no video track with a sample description")

        entry_at = chain[-1]
        entry_size, entry_type = struct.unpack(">I4s", moov[entry_at : entry_at + 8])
        if entry_type not in (b"hvc1", b"hev1", b"avc1", b"avc3"):
            raise ValueError(f"{source}: the video sample entry is {entry_type!r}, not HEVC or H.264")
        insert_at = entry_at + entry_size
        moov[insert_at:insert_at] = config
        for at in chain:
            size = struct.unpack(">I", moov[at : at + 4])[0]
            moov[at : at + 4] = struct.pack(">I", size + len(config))

        # Media data moves only when moov sits in front of it.
        if moov_box.start < mdat_box.start:
            if _patch_chunk_offsets(moov, len(config)) == 0:
                raise ValueError(f"{source}: no chunk offset tables found")

        with destination.open("wb") as out:
            f.seek(0)
            out.write(f.read(moov_box.start))
            out.write(moov)
            f.seek(moov_box.end)
            while True:
                chunk = f.read(1 << 20)
                if not chunk:
                    break
                out.write(chunk)


def _main(argv: list[str]) -> int:
    if len(argv) < 2:
        print("usage: mp4_atoms.py <file> [more files]", file=sys.stderr)
        return 2
    for name in argv[1:]:
        path = Path(name)
        boxes = " ".join(f"{b.name}({b.size})" for b in top_level_boxes(path))
        meta = identifying_metadata(path)
        print(f"{path.name}: brand={major_brand(path)!r} fast_start={is_fast_start(path)} boxes=[{boxes}]")
        print(f"  location={meta['location']} device={meta['device']}")
    return 0


if __name__ == "__main__":
    sys.exit(_main(sys.argv))
