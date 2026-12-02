#!/usr/bin/env python3
"""Generates the test fixtures with ffmpeg.

Development tool only: ffmpeg is used to *create test inputs* and is never a
dependency of the package. Fixtures are reproducible from this script and are
not committed.

Every clip shows ffmpeg's `testsrc2` pattern, which renders a running
timestamp and frame number, and carries a 1 kHz tone burst in the first 100 ms
of every second, so audio/video sync can be checked by eye and ear.

Usage (normally through make_fixtures.ps1 or make_fixtures.sh):

    python tool/make_fixtures.py                 # P0 + P1 + small P2
    python tool/make_fixtures.py --priority P0   # only P0
    python tool/make_fixtures.py --only h264_vfr.mp4 vp9_1080p.webm
    python tool/make_fixtures.py --large         # also the 30 min and 2 GB clips
    python tool/make_fixtures.py --list
"""

from __future__ import annotations

import argparse
import shutil
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import mp4_atoms  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_OUT = ROOT / "fixtures"

DURATION = 10  # seconds, unless a fixture says otherwise

# Colour properties are attached to the frames with `setparams`: current
# ffmpeg versions take them from the filter graph, and encoder-level
# -color_primaries/-color_trc options alone leave the stream untagged.
SDR_PARAMS = "setparams=range=tv:color_primaries=bt709:color_trc=bt709:colorspace=bt709"
HLG_PARAMS = "setparams=range=tv:color_primaries=bt2020:color_trc=arib-std-b67:colorspace=bt2020nc"
BT709 = ["-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709", "-color_range", "tv"]


def video_source(size: str, rate: int | str, duration: float = DURATION, params: str = SDR_PARAMS) -> list[str]:
    return ["-f", "lavfi", "-i", f"testsrc2=size={size}:rate={rate}:duration={duration},{params}"]


def audio_source(channels: int = 2, sample_rate: int = 48000, duration: float = DURATION) -> list[str]:
    # A 100 ms, 1 kHz burst at the start of every second.
    tone = "0.5*sin(2*PI*1000*t)*lt(mod(t\\,1)\\,0.1)"
    layout = {1: "mono", 2: "stereo", 6: "5.1"}[channels]
    expression = "|".join([tone] * channels)
    return ["-f", "lavfi", "-i", f"aevalsrc={expression}:s={sample_rate}:c={layout}:d={duration}"]


def x264(profile: str = "high", level: str | None = None, extra: list[str] | None = None) -> list[str]:
    args = ["-c:v", "libx264", "-preset", "veryfast", "-pix_fmt", "yuv420p", "-profile:v", profile]
    if level:
        args += ["-level:v", level]
    return args + BT709 + (extra or [])


def aac(bitrate: str = "128k", sample_rate: int = 48000, channels: int = 2) -> list[str]:
    return ["-c:a", "aac", "-b:a", bitrate, "-ar", str(sample_rate), "-ac", str(channels)]


FASTSTART = ["-movflags", "+faststart"]


class Fixture:
    def __init__(self, name: str, priority: str, purpose: str, build, large: bool = False):
        self.name = name
        self.priority = priority
        self.purpose = purpose
        self.build = build
        self.large = large


def run_ffmpeg(args: list[str]) -> None:
    command = ["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", *args]
    result = subprocess.run(command, capture_output=True, text=True)
    if result.returncode != 0:
        sys.stderr.write("ffmpeg failed:\n  " + " ".join(command) + "\n" + result.stderr + "\n")
        raise SystemExit(1)


def encode(out: Path, inputs: list[str], codec: list[str]) -> None:
    run_ffmpeg([*inputs, *codec, "-map_metadata", "-1", "-fflags", "+bitexact", str(out)])


def with_rotation(out: Path, degrees: int, inputs: list[str], codec: list[str]) -> None:
    """Encodes upright landscape pixels, then tags them with a display rotation.

    ffmpeg would bake a rotation into the pixels while encoding, so the
    display matrix is added in a second, stream-copy pass. `degrees` is the
    clockwise rotation a player must apply, as phones record it.
    """
    temp = out.with_name(out.stem + ".tmp" + out.suffix)
    encode(temp, inputs, codec)
    try:
        # ffmpeg's -display_rotation is counter-clockwise, hence the sign.
        run_ffmpeg(
            ["-display_rotation", str(-degrees), "-i", str(temp), "-c", "copy", "-map", "0",
             *(FASTSTART if out.suffix == ".mp4" else []), "-fflags", "+bitexact", str(out)]
        )
    finally:
        temp.unlink(missing_ok=True)


# --------------------------------------------------------------------------
# P0
# --------------------------------------------------------------------------

def iphone_hevc_hdr_portrait(out: Path) -> None:
    # What an iPhone 12+ records by default: HEVC Main10, HLG, BT.2020,
    # 1920x1080 pixels with a 90 degree rotation (displayed as 1080x1920), in a
    # QuickTime container with 48 kHz AAC.
    with_rotation(
        out,
        90,
        video_source("1920x1080", 30, params=HLG_PARAMS) + audio_source(),
        ["-c:v", "libx265", "-preset", "ultrafast", "-pix_fmt", "yuv420p10le", "-profile:v", "main10",
         "-tag:v", "hvc1", "-crf", "26",
         "-x265-params", "colorprim=bt2020:transfer=arib-std-b67:colormatrix=bt2020nc:log-level=error",
         "-color_primaries", "bt2020", "-color_trc", "arib-std-b67", "-colorspace", "bt2020nc",
         "-color_range", "tv", *aac()],
    )


def android_hevc_4k60(out: Path) -> None:
    encode(
        out,
        video_source("3840x2160", 60) + audio_source(),
        ["-c:v", "libx265", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-profile:v", "main",
         "-tag:v", "hvc1", "-crf", "28", "-x265-params", "log-level=error", *BT709, *aac(), *FASTSTART],
    )


def dolby_vision_p8_hevc(out: Path) -> None:
    # The container shape of a Dolby Vision profile 8 recording: an HEVC
    # stream whose sample entry carries a Dolby Vision configuration, so that
    # readers report video/dolby-vision (dvh1.08.02). The stream itself is
    # 8-bit, so that decoders without Main10 (the emulator) can decode it: the
    # fixture is about how the base layer is handed to an HEVC decoder.
    temp = out.with_name(out.stem + ".tmp.mp4")
    encode(
        temp,
        video_source("1280x720", 30) + audio_source(),
        ["-c:v", "libx265", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-profile:v", "main",
         "-tag:v", "hvc1", "-crf", "28", "-x265-params", "log-level=error", *BT709, *aac(), *FASTSTART],
    )
    try:
        mp4_atoms.inject_dolby_vision(temp, out)
    finally:
        temp.unlink(missing_ok=True)


def h264_1080p30_aac(out: Path) -> None:
    encode(out, video_source("1920x1080", 30) + audio_source(), [*x264("high", "4.0"), *aac(), *FASTSTART])


def h264_720p30_aac_compliant(out: Path) -> None:
    # Exactly the Compatibility preset: Main, Level 3.1, 1280x720, 30 fps,
    # 8-bit 4:2:0 BT.709, AAC-LC stereo 48 kHz, fast-start, no extra metadata.
    encode(
        out,
        video_source("1280x720", 30) + audio_source(),
        [*x264("main", "3.1", ["-g", "60", "-bf", "0"]), *aac(), *FASTSTART],
    )


def h264_720p30_aac_gps(out: Path) -> None:
    # The compliant clip plus the location box an Android camera writes.
    temp = out.with_name(out.stem + ".tmp.mp4")
    h264_720p30_aac_compliant(temp)
    try:
        mp4_atoms.inject_location(temp, out)
    finally:
        temp.unlink(missing_ok=True)


def h264_720p30_aac_device_metadata(out: Path) -> None:
    # The compliant clip plus what a phone's camera writes next to the
    # streams: who made the device, which model, which software version, and
    # where the recording was made, as metadata keys.
    temp = out.with_name(out.stem + ".tmp.mp4")
    h264_720p30_aac_compliant(temp)
    try:
        run_ffmpeg([
            "-i", str(temp), "-c", "copy", "-f", "mp4", "-movflags", "+faststart+use_metadata_tags",
            "-metadata", "com.android.manufacturer=Example",
            "-metadata", "com.android.model=Example Phone 15",
            "-metadata", "com.android.version=15",
            "-metadata", "com.apple.quicktime.location.ISO6709=+52.5200+013.4050+034.000/",
            "-fflags", "+bitexact", str(out),
        ])
    finally:
        temp.unlink(missing_ok=True)


# --------------------------------------------------------------------------
# P1
# --------------------------------------------------------------------------

def vp9_1080p(out: Path) -> None:
    encode(
        out,
        video_source("1920x1080", 30) + audio_source(),
        ["-c:v", "libvpx-vp9", "-deadline", "realtime", "-cpu-used", "8", "-b:v", "2M",
         "-pix_fmt", "yuv420p", *BT709, "-c:a", "libopus", "-b:a", "96k"],
    )


def vp9_hlg_10bit(out: Path) -> None:
    # A second HDR source, for devices that have no HEVC Main10 decoder (the
    # Android emulator is one): VP9 Profile 2, 10-bit, HLG, BT.2020. Android's
    # software VP9 decoder handles it.
    encode(
        out,
        video_source("1280x720", 30, params=HLG_PARAMS) + audio_source(),
        ["-c:v", "libvpx-vp9", "-deadline", "realtime", "-cpu-used", "8", "-b:v", "2M",
         "-pix_fmt", "yuv420p10le", "-profile:v", "2",
         "-color_primaries", "bt2020", "-color_trc", "arib-std-b67", "-colorspace", "bt2020nc",
         "-color_range", "tv", "-c:a", "libopus", "-b:a", "96k"],
    )


def vp8_720p(out: Path) -> None:
    encode(
        out,
        video_source("1280x720", 30) + audio_source(),
        ["-c:v", "libvpx", "-deadline", "realtime", "-cpu-used", "8", "-b:v", "1500k",
         "-pix_fmt", "yuv420p", "-c:a", "libvorbis", "-q:a", "4"],
    )


def h264_720p_no_audio(out: Path) -> None:
    encode(out, video_source("1280x720", 30), [*x264("high", "3.1"), "-an", *FASTSTART])


def h264_720p_pcm_audio(out: Path) -> None:
    encode(out, video_source("1280x720", 30) + audio_source(), [*x264("high", "3.1"), "-c:a", "pcm_s16le"])


def h264_720p_mono_44k1(out: Path) -> None:
    encode(
        out,
        video_source("1280x720", 30) + audio_source(channels=1, sample_rate=44100),
        [*x264("high", "3.1"), *aac("96k", 44100, 1), *FASTSTART],
    )


def h264_720p_aac51(out: Path) -> None:
    encode(
        out,
        video_source("1280x720", 30) + audio_source(channels=6),
        [*x264("high", "3.1"), *aac("384k", 48000, 6), *FASTSTART],
    )


def h264_vfr(out: Path) -> None:
    # 30 fps for five seconds, then every other frame for five seconds
    # (15 fps), written with the original timestamps.
    run_ffmpeg(
        [*video_source("1280x720", 30), *audio_source(),
         "-vf", "select='if(lt(t,5),1,not(mod(n,2)))'," + SDR_PARAMS, "-fps_mode", "vfr",
         *x264("high", "3.1"), *aac(), *FASTSTART, "-map_metadata", "-1", "-fflags", "+bitexact", str(out)]
    )


def h264_4x3(out: Path) -> None:
    encode(out, video_source("1440x1080", 30) + audio_source(), [*x264("high", "4.0"), *aac(), *FASTSTART])


def h264_21x9(out: Path) -> None:
    encode(out, video_source("2560x1080", 30) + audio_source(), [*x264("high", "4.1"), *aac(), *FASTSTART])


def h264_1080p_rotate90(out: Path) -> None:
    with_rotation(out, 90, video_source("1920x1080", 30) + audio_source(), [*x264("high", "4.0"), *aac()])


def h264_1080p_rotate180(out: Path) -> None:
    with_rotation(out, 180, video_source("1920x1080", 30) + audio_source(), [*x264("high", "4.0"), *aac()])


def h264_720p30_aac_nofaststart(out: Path) -> None:
    # Compliant streams with the index at the end of the file.
    encode(
        out,
        video_source("1280x720", 30) + audio_source(),
        [*x264("main", "3.1", ["-g", "60", "-bf", "0"]), *aac()],
    )


def h264_720p_extra_tracks(out: Path) -> None:
    # Compliant video and audio, plus what real recordings bring along: a
    # second audio track (a steady 440 Hz tone, so it can be told from the
    # first), a subtitle track and a timecode track. Only the first video and
    # the first audio track may survive.
    subtitles = out.with_suffix(".srt")
    subtitles.write_text(
        "1\n00:00:01,000 --> 00:00:04,000\nFirst caption\n\n2\n00:00:05,000 --> 00:00:09,000\nSecond caption\n",
        encoding="utf-8",
    )
    try:
        run_ffmpeg(
            [*video_source("1280x720", 30), *audio_source(),
             "-f", "lavfi", "-i", f"sine=frequency=440:sample_rate=48000:duration={DURATION}",
             "-i", str(subtitles),
             "-map", "0:v", "-map", "1:a", "-map", "2:a", "-map", "3:s",
             *x264("main", "3.1", ["-g", "60", "-bf", "0"]), *aac(), "-c:s", "mov_text",
             "-timecode", "00:00:00:00", *FASTSTART,
             "-map_metadata", "-1", "-fflags", "+bitexact", str(out)]
        )
    finally:
        subtitles.unlink(missing_ok=True)


def h264_240p_8min(out: Path) -> None:
    # Eight minutes: the index (moov) of the normalized file is larger than
    # the 400 000 bytes Media3's muxer can reserve for it, which is where
    # fast-start breaks if nobody moves the index. Small and simple pictures,
    # so that the emulator processes it in about a minute. Compliant streams
    # with the index at the end, so the default request takes the remux path.
    encode(
        out,
        video_source("426x240", 30, 480) + audio_source(duration=480),
        [*x264("main", "3.1", ["-g", "60", "-bf", "0", "-b:v", "150k"]), *aac("96k")],
    )


def h264_1080p_2min(out: Path) -> None:
    # Long enough for the cancellation and memory-ceiling tests.
    encode(
        out,
        video_source("1920x1080", 30, 120) + audio_source(duration=120),
        [*x264("high", "4.0"), *aac(), *FASTSTART],
    )


# --------------------------------------------------------------------------
# P2
# --------------------------------------------------------------------------

def truncated(out: Path) -> None:
    # The first 60 % of a file whose index is at the end: the index is lost.
    temp = out.with_name(out.stem + ".tmp.mp4")
    h264_720p30_aac_nofaststart(temp)
    try:
        data = temp.read_bytes()
        out.write_bytes(data[: len(data) * 60 // 100])
    finally:
        temp.unlink(missing_ok=True)


def truncated_faststart(out: Path) -> None:
    # The first 60 % of a fast-start file: the index survives and promises
    # media data that is not there.
    temp = out.with_name(out.stem + ".tmp.mp4")
    h264_720p30_aac_compliant(temp)
    try:
        data = temp.read_bytes()
        out.write_bytes(data[: len(data) * 60 // 100])
    finally:
        temp.unlink(missing_ok=True)


def empty(out: Path) -> None:
    out.write_bytes(b"")


def notavideo(out: Path) -> None:
    out.write_text("This is a text file that was renamed to .mp4.\n" * 64, encoding="utf-8")


def long_30min_720p(out: Path) -> None:
    encode(
        out,
        video_source("1280x720", 30, 1800) + audio_source(duration=1800),
        [*x264("high", "3.1"), *aac(), *FASTSTART],
    )


def large_2gb_1080p(out: Path) -> None:
    # About 2 GB: 1080p at 16 Mbit/s for 17 minutes.
    encode(
        out,
        video_source("1920x1080", 30, 1020) + audio_source(duration=1020),
        ["-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-b:v", "16M",
         "-minrate", "16M", "-maxrate", "16M", "-bufsize", "32M", "-x264-params", "nal-hrd=cbr",
         *BT709, *aac(), *FASTSTART],
    )


FIXTURES = [
    Fixture("iphone_hevc_hdr_portrait.mov", "P0", "HEVC Main10 HLG BT.2020, 1080x1920 via rotation, AAC 48 kHz", iphone_hevc_hdr_portrait),
    Fixture("android_hevc_4k60.mp4", "P0", "HEVC 3840x2160 60 fps, AAC: 4K and frame-rate reduction", android_hevc_4k60),
    Fixture("h264_1080p30_aac.mp4", "P0", "Resolution reduction only", h264_1080p30_aac),
    Fixture("h264_720p30_aac_compliant.mp4", "P0", "Main 3.1, fast-start: Smart Skip must skip", h264_720p30_aac_compliant),
    Fixture("h264_720p30_aac_gps.mp4", "P0", "Compliant plus a location box: remux path", h264_720p30_aac_gps),
    Fixture("h264_720p30_aac_device_metadata.mp4", "P1", "Compliant plus device and location keys: metadata privacy, remux path", h264_720p30_aac_device_metadata),
    Fixture("vp9_1080p.webm", "P1", "Non-MP4 container, VP9 + Opus", vp9_1080p),
    Fixture("vp8_720p.webm", "P1", "Non-MP4 container, VP8 + Vorbis", vp8_720p),
    Fixture("vp9_hlg_10bit.webm", "P1", "VP9 Profile 2, 10-bit HLG BT.2020: an HDR source that software decoders handle", vp9_hlg_10bit),
    Fixture("dolby_vision_p8_hevc.mp4", "P1", "HEVC tagged as Dolby Vision profile 8: decoded through its base layer", dolby_vision_p8_hevc),
    Fixture("h264_720p_no_audio.mp4", "P1", "No audio track", h264_720p_no_audio),
    Fixture("h264_720p_pcm_audio.mov", "P1", "PCM audio in QuickTime", h264_720p_pcm_audio),
    Fixture("h264_720p_mono_44k1.mp4", "P1", "Mono 44.1 kHz AAC", h264_720p_mono_44k1),
    Fixture("h264_720p_aac51.mp4", "P1", "5.1 AAC: down-mix to stereo", h264_720p_aac51),
    Fixture("h264_vfr.mp4", "P1", "Variable frame rate", h264_vfr),
    Fixture("h264_4x3.mp4", "P1", "4:3 aspect ratio (1440x1080)", h264_4x3),
    Fixture("h264_21x9.mp4", "P1", "21:9 aspect ratio (2560x1080)", h264_21x9),
    Fixture("h264_1080p_rotate90.mp4", "P1", "Rotation matrix, 90 degrees", h264_1080p_rotate90),
    Fixture("h264_1080p_rotate180.mp4", "P1", "Rotation matrix, 180 degrees", h264_1080p_rotate180),
    Fixture("h264_720p30_aac_nofaststart.mp4", "P1", "Compliant streams, index at the end: remux path", h264_720p30_aac_nofaststart),
    Fixture("h264_720p_extra_tracks.mp4", "P1", "Compliant streams plus a second audio, a subtitle and a timecode track", h264_720p_extra_tracks),
    Fixture("h264_1080p_2min.mp4", "P1", "Two minutes: cancellation and memory tests", h264_1080p_2min),
    Fixture("h264_240p_8min.mp4", "P1", "Eight minutes at 426x240: an index larger than 400 kB, fast-start for long recordings", h264_240p_8min),
    Fixture("truncated.mp4", "P2", "First 60 % of a file with its index at the end", truncated),
    Fixture("truncated_faststart.mp4", "P2", "First 60 % of a fast-start file", truncated_faststart),
    Fixture("empty.mp4", "P2", "Zero bytes", empty),
    Fixture("notavideo.mp4", "P2", "A text file renamed to .mp4", notavideo),
    Fixture("long_30min_720p.mp4", "P2", "Thirty minutes: memory and duration", long_30min_720p, large=True),
    Fixture("large_2gb_1080p.mp4", "P2", "About 2 GB: memory and large-file handling", large_2gb_1080p, large=True),
]


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT, help="output directory (default: ./fixtures)")
    parser.add_argument("--priority", choices=["P0", "P1", "P2"], action="append", help="only these priorities")
    parser.add_argument("--only", nargs="+", metavar="NAME", help="only these fixture file names")
    parser.add_argument("--large", action="store_true", help="also generate the 30 minute and 2 GB fixtures")
    parser.add_argument("--force", action="store_true", help="regenerate fixtures that already exist")
    parser.add_argument("--list", action="store_true", help="list the fixtures and exit")
    args = parser.parse_args()

    if args.list:
        for fixture in FIXTURES:
            flag = " (on demand: --large)" if fixture.large else ""
            print(f"{fixture.priority}  {fixture.name:<36} {fixture.purpose}{flag}")
        return 0

    if shutil.which("ffmpeg") is None:
        sys.stderr.write("ffmpeg was not found on PATH. Install it (winget install Gyan.FFmpeg).\n")
        return 1

    selected = FIXTURES
    if args.only:
        unknown = set(args.only) - {f.name for f in FIXTURES}
        if unknown:
            sys.stderr.write(f"Unknown fixtures: {', '.join(sorted(unknown))}\n")
            return 1
        selected = [f for f in FIXTURES if f.name in args.only]
    else:
        if args.priority:
            selected = [f for f in selected if f.priority in args.priority]
        if not args.large:
            selected = [f for f in selected if not f.large]

    args.out.mkdir(parents=True, exist_ok=True)
    for fixture in selected:
        target = args.out / fixture.name
        if target.exists() and not args.force:
            print(f"exists   {fixture.name}")
            continue
        started = time.time()
        fixture.build(target)
        print(f"created  {fixture.name:<36} {target.stat().st_size:>12,} bytes  {time.time() - started:5.1f} s")
    return 0


if __name__ == "__main__":
    sys.exit(main())
