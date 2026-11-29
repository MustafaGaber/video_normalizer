#!/usr/bin/env python3
"""Validates normalized videos with ffprobe, outside the device or browser.

Development tool only: ffprobe is used to check test results and is never a
dependency of the package.

The integration tests upload every output they produce, plus a manifest that
says what each output is expected to be, to tool/fixture_server.py. This
script reads the manifest and checks each file independently of the code under
test:

  * container is MP4 and `moov` precedes `mdat` (fast-start);
  * one H.264 video stream with the expected profile, a level at or below the
    expected one, 8-bit 4:2:0, tagged BT.709, not HDR;
  * dimensions within the preset limits, even, upright (no rotation metadata);
  * frame rate at or below the maximum;
  * audio is AAC-LC with the expected rate and channels, or absent;
  * duration within 40 ms of the source;
  * no location or device metadata when stripping was requested;
  * no extra streams.

    python tool/validate_output.py test_outputs/android
    python tool/validate_output.py test_outputs/android --report report.json

Exit status is 0 when every check passed and 1 otherwise.
"""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
from fractions import Fraction
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import mp4_atoms  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
MP4_BRANDS = {"isom", "iso2", "iso4", "iso5", "iso6", "mp41", "mp42", "avc1", "M4V "}
HDR_TRANSFERS = {"smpte2084", "arib-std-b67"}
DURATION_TOLERANCE_S = 0.040


def ffprobe(path: Path) -> dict:
    result = subprocess.run(
        ["ffprobe", "-v", "error", "-show_format", "-show_streams", "-of", "json", str(path)],
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        raise RuntimeError(f"ffprobe failed for {path.name}: {result.stderr.strip()}")
    return json.loads(result.stdout)


def rate(value: str | None) -> float | None:
    if not value or value in ("0/0", "N/A"):
        return None
    try:
        return float(Fraction(value))
    except (ValueError, ZeroDivisionError):
        return None


def rotation_of(stream: dict) -> int:
    for side in stream.get("side_data_list", []):
        if "rotation" in side:
            return int(round(float(side["rotation"]))) % 360
    tag = stream.get("tags", {}).get("rotate")
    return int(tag) % 360 if tag else 0


class Checks:
    """Collects pass/fail lines for one output."""

    def __init__(self) -> None:
        self.lines: list[tuple[bool, str]] = []

    def check(self, ok: bool, text: str) -> None:
        self.lines.append((bool(ok), text))

    def equal(self, name: str, expected, actual) -> None:
        self.check(expected == actual, f"{name}: expected {expected!r}, got {actual!r}")

    @property
    def passed(self) -> bool:
        return all(ok for ok, _ in self.lines)

    @property
    def failures(self) -> list[str]:
        return [text for ok, text in self.lines if not ok]


def validate_output(output: Path, source: Path | None, expect: dict) -> tuple[Checks, dict]:
    checks = Checks()
    probe = ffprobe(output)
    fmt = probe["format"]
    streams = probe["streams"]
    videos = [s for s in streams if s["codec_type"] == "video"]
    audios = [s for s in streams if s["codec_type"] == "audio"]
    others = [s for s in streams if s["codec_type"] not in ("video", "audio")]
    summary: dict = {}

    # ---- container ----
    checks.check("mp4" in fmt["format_name"].split(","), f"container: format_name {fmt['format_name']!r} includes mp4")
    brand = fmt.get("tags", {}).get("major_brand")
    summary["brand"] = brand
    checks.check(brand in MP4_BRANDS, f"container: major brand {brand!r} is an MP4 brand")
    fast_start = mp4_atoms.is_fast_start(output)
    summary["fastStart"] = fast_start
    boxes = mp4_atoms.top_level_boxes(output)
    summary["layout"] = " ".join(b.name for b in boxes)
    index_bytes = next((b.size for b in boxes if b.name == "moov"), None)
    summary["indexBytes"] = index_bytes
    checks.check(fast_start is True, f"fast-start: moov before mdat ({summary['layout']})")
    if expect.get("minIndexBytes") is not None:
        checks.check(
            index_bytes is not None and index_bytes >= expect["minIndexBytes"],
            f"index size: moov is {index_bytes} bytes, expected at least {expect['minIndexBytes']}",
        )
    checks.check(len(videos) == 1, f"streams: exactly one video stream (found {len(videos)})")
    checks.check(not others, f"streams: no extra streams (found {[s['codec_type'] for s in others]})")
    if not videos:
        return checks, summary
    video = videos[0]

    # ---- video ----
    checks.equal("video codec", "h264", video.get("codec_name"))
    profile = video.get("profile")
    level = video.get("level")
    summary.update(profile=profile, level=level, pixFmt=video.get("pix_fmt"))
    expected_profile = expect.get("profile")
    if expected_profile:
        accepted = {expected_profile}
        if expected_profile == "Baseline":
            accepted.add("Constrained Baseline")
        checks.check(profile in accepted, f"profile: expected {expected_profile}, got {profile!r}")
    max_level = expect.get("maxLevel")
    if max_level is not None:
        checks.check(isinstance(level, int) and level <= max_level, f"level: {level} <= {max_level}")
    checks.equal("pixel format", "yuv420p", video.get("pix_fmt"))

    rotation = rotation_of(video)
    width, height = video.get("width"), video.get("height")
    summary.update(width=width, height=height, rotation=rotation)
    checks.equal("rotation metadata", 0, rotation)
    if width and height:
        long_edge, short_edge = max(width, height), min(width, height)
        if expect.get("maxLongEdge"):
            checks.check(long_edge <= expect["maxLongEdge"], f"long edge: {long_edge} <= {expect['maxLongEdge']}")
        if expect.get("maxShortEdge"):
            checks.check(short_edge <= expect["maxShortEdge"], f"short edge: {short_edge} <= {expect['maxShortEdge']}")
        checks.check(width % 2 == 0 and height % 2 == 0, f"even dimensions: {width}x{height}")
    if expect.get("width") is not None:
        checks.equal("width", expect["width"], width)
    if expect.get("height") is not None:
        checks.equal("height", expect["height"], height)

    frame_rate = rate(video.get("avg_frame_rate"))
    summary["frameRate"] = round(frame_rate, 3) if frame_rate else None
    max_rate = expect.get("maxFrameRate")
    if max_rate is not None:
        checks.check(frame_rate is not None and frame_rate <= max_rate * 1.005, f"frame rate: {frame_rate} <= {max_rate}")
    if expect.get("frameRate") is not None and frame_rate is not None:
        target = expect["frameRate"]
        checks.check(abs(frame_rate - target) <= max(0.5, target * 0.02), f"frame rate: {frame_rate:.3f} is about {target}")

    transfer = video.get("color_transfer")
    summary.update(
        colorPrimaries=video.get("color_primaries"),
        colorTransfer=transfer,
        colorSpace=video.get("color_space"),
        colorRange=video.get("color_range"),
    )
    checks.check(transfer not in HDR_TRANSFERS, f"SDR: transfer {transfer!r} is not an HDR transfer")
    if expect.get("bt709", False):
        checks.equal("colour primaries", "bt709", video.get("color_primaries"))
        checks.equal("colour transfer", "bt709", transfer)
        checks.equal("colour matrix", "bt709", video.get("color_space"))

    # ---- audio ----
    audio_expect = expect.get("audio")
    summary["audio"] = (
        f"{audios[0].get('codec_name')}/{audios[0].get('profile')}/{audios[0].get('sample_rate')}/{audios[0].get('channels')}"
        if audios
        else "none"
    )
    if audio_expect == "none":
        checks.check(not audios, f"audio: none expected (found {len(audios)})")
    elif audio_expect is not None:
        checks.check(len(audios) == 1, f"audio: exactly one audio stream (found {len(audios)})")
        if audios:
            audio = audios[0]
            checks.equal("audio codec", "aac", audio.get("codec_name"))
            checks.equal("audio profile", "LC", audio.get("profile"))
            if expect.get("audioSampleRate") is not None:
                checks.equal("audio sample rate", expect["audioSampleRate"], int(audio.get("sample_rate", 0)))
            if expect.get("audioChannels") is not None:
                checks.equal("audio channels", expect["audioChannels"], audio.get("channels"))

    # ---- duration ----
    duration = float(fmt["duration"])
    summary["duration"] = round(duration, 3)
    if source is not None and source.is_file() and source.stat().st_size > 0:
        try:
            source_duration = float(ffprobe(source)["format"]["duration"])
            summary["sourceDuration"] = round(source_duration, 3)
            delta = duration - source_duration
            summary["durationDeltaMs"] = round(delta * 1000, 1)
            tolerance = expect.get("durationToleranceMs", DURATION_TOLERANCE_S * 1000) / 1000
            checks.check(
                abs(delta) <= tolerance,
                f"duration: {duration:.3f} s vs source {source_duration:.3f} s (delta {delta * 1000:+.1f} ms, tolerance {tolerance * 1000:.0f} ms)",
            )
        except (RuntimeError, KeyError, ValueError) as error:
            checks.check(False, f"duration: the source could not be probed ({error})")

    # ---- metadata ----
    if expect.get("noIdentifyingMetadata", False):
        found = mp4_atoms.identifying_metadata(output)
        tags = {k.lower() for k in fmt.get("tags", {})}
        location_tags = sorted(t for t in tags if t.startswith("location") or "location" in t)
        checks.check(not found["location"] and not location_tags, f"no location metadata (boxes {found['location']}, tags {location_tags})")
        checks.check(not found["device"], f"no device metadata (boxes {found['device']})")

    summary["size"] = int(fmt["size"])
    return checks, summary


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("directory", type=Path, help="a directory with manifest.json and the uploaded outputs")
    parser.add_argument("--manifest", default="manifest.json", help="the manifest's file name inside the directory")
    parser.add_argument("--fixtures", type=Path, default=ROOT / "fixtures")
    parser.add_argument("--report", type=Path, help="write a JSON report here")
    args = parser.parse_args()

    manifest_path = args.directory / args.manifest
    if not manifest_path.is_file():
        sys.stderr.write(f"No manifest at {manifest_path}\n")
        return 1
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))

    report = {"platform": manifest.get("platform"), "preset": manifest.get("preset"), "entries": []}
    failed = 0
    for entry in manifest.get("entries", []):
        label = entry.get("label") or entry["fixture"]
        expect = entry.get("expect", {})
        result = {"label": label, "fixture": entry["fixture"], "action": entry.get("action"), "errorCode": entry.get("errorCode")}
        checks = Checks()

        if "action" in expect:
            checks.equal("action", expect["action"], entry.get("action"))
        if "errorCode" in expect:
            checks.equal("error code", expect["errorCode"], entry.get("errorCode"))

        summary: dict = {}
        output_name = entry.get("output")
        if output_name:
            output = args.directory / output_name
            if not output.is_file():
                checks.check(False, f"output file {output_name} was not uploaded")
            else:
                try:
                    file_checks, summary = validate_output(output, args.fixtures / entry["fixture"], expect)
                    checks.lines.extend(file_checks.lines)
                except RuntimeError as error:
                    checks.check(False, str(error))
        elif entry.get("action") in ("remuxed", "transcoded"):
            checks.check(False, "an output was produced on the device but not uploaded")

        result.update(passed=checks.passed, failures=checks.failures, checks=len(checks.lines), summary=summary)
        report["entries"].append(result)
        status = "PASS" if checks.passed else "FAIL"
        if not checks.passed:
            failed += 1
        detail = entry.get("errorCode") or entry.get("action") or ""
        if summary:
            detail += (
                f"  {summary.get('width')}x{summary.get('height')} {summary.get('profile')}@L{summary.get('level')}"
                f" {summary.get('frameRate')}fps {summary.get('colorPrimaries')}/{summary.get('colorTransfer')}"
                f" audio={summary.get('audio')} dDur={summary.get('durationDeltaMs')}ms"
                f" faststart={summary.get('fastStart')} [{summary.get('layout')}] moov={summary.get('indexBytes')}B"
                f" {summary.get('size')}B"
            )
        print(f"{status}  {label:<40} {detail}")
        for failure in checks.failures:
            print(f"        - {failure}")

    total = len(report["entries"])
    report.update(total=total, failed=failed, passed=total - failed)
    print(f"\n{total - failed} of {total} entries passed, {failed} failed.")
    if args.report:
        args.report.write_text(json.dumps(report, indent=2), encoding="utf-8")
    return 0 if failed == 0 and total > 0 else 1


if __name__ == "__main__":
    sys.exit(main())
