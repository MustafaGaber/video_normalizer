#!/usr/bin/env python3
"""Checks an APK or AAB for 16 KB page-size compatibility.

Android devices with 16 KB memory pages only load native libraries whose ELF
`LOAD` segments are aligned to 16 KB, and, when libraries are stored
uncompressed, whose position inside the APK is 16 KB aligned as well.

For every `.so` in the given archives this script reports:

  * the ABI and the component it most likely comes from;
  * the alignment of each ELF LOAD segment, read with `llvm-readelf -l` from
    the Android NDK (must be 0x4000 or more);
  * for APKs, whether the entry is stored uncompressed and whether its data
    offset in the zip is a multiple of 16384;
  * for APKs, the verdict of `zipalign -c -P 16 -v 4`.

It works on Windows, macOS and Linux and needs only Python 3.9+, an Android
NDK and (for the zipalign check) Android build-tools 35 or newer.

    python tool/check_16kb.py app-release.apk app-release.aab
    python tool/check_16kb.py app-release.apk --json report.json

`video_normalizer` itself ships no native library. This tool exists so that
you can check your own app, where every plugin's transitive dependencies end
up in one APK.

Exit status: 0 when every library passes (or there are none), 1 otherwise.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

PAGE_16KB = 0x4000

# Where well-known libraries come from. Anything else is reported as unknown
# together with a hint on how to find out.
KNOWN_ORIGINS = {
    "libflutter.so": "Flutter engine (io.flutter:<abi>_<mode>)",
    "libapp.so": "the app's own Dart code, compiled ahead of time by Flutter",
    "libVkLayer_khronos_validation.so": "Vulkan validation layers (Flutter debug builds)",
    "libc++_shared.so": "Android NDK C++ runtime, added by whichever dependency needs it",
    "libdatastore_shared_counter.so": "androidx.datastore:datastore-core",
    "libandroidx.graphics.path.so": "androidx.graphics:graphics-path",
    "libimage_processing_util_jni.so": "androidx.camera:camera-core",
    "libsurface_util_jni.so": "androidx.camera:camera-core",
}


def host_tag() -> str:
    if sys.platform.startswith("win"):
        return "windows-x86_64"
    if sys.platform == "darwin":
        return "darwin-x86_64"
    return "linux-x86_64"


def exe(name: str) -> str:
    return name + (".exe" if sys.platform.startswith("win") else "")


def version_key(path: Path) -> tuple:
    return tuple(int(part) if part.isdigit() else 0 for part in re.split(r"[.\-]", path.name))


def find_sdk(explicit: Path | None) -> Path | None:
    candidates = [explicit] if explicit else []
    for variable in ("ANDROID_HOME", "ANDROID_SDK_ROOT"):
        if os.environ.get(variable):
            candidates.append(Path(os.environ[variable]))
    home = Path.home()
    candidates += [
        home / "AppData" / "Local" / "Android" / "Sdk",
        home / "Library" / "Android" / "sdk",
        home / "Android" / "Sdk",
    ]
    for candidate in candidates:
        if candidate and candidate.is_dir():
            return candidate
    return None


def find_readelf(sdk: Path | None, explicit: Path | None) -> Path | None:
    if explicit:
        return explicit if explicit.is_file() else None
    if sdk and (sdk / "ndk").is_dir():
        for ndk in sorted((sdk / "ndk").iterdir(), key=version_key, reverse=True):
            tool = ndk / "toolchains" / "llvm" / "prebuilt" / host_tag() / "bin" / exe("llvm-readelf")
            if tool.is_file():
                return tool
    found = shutil.which("llvm-readelf")
    return Path(found) if found else None


def find_zipalign(sdk: Path | None, explicit: Path | None) -> Path | None:
    if explicit:
        return explicit if explicit.is_file() else None
    if sdk and (sdk / "build-tools").is_dir():
        for tools in sorted((sdk / "build-tools").iterdir(), key=version_key, reverse=True):
            tool = tools / exe("zipalign")
            if tool.is_file():
                return tool
    found = shutil.which("zipalign")
    return Path(found) if found else None


def load_alignments(readelf: Path, library: Path) -> list[int]:
    """Returns the Align value of every LOAD program header."""
    result = subprocess.run([str(readelf), "-l", "--wide", str(library)], capture_output=True, text=True)
    if result.returncode != 0:
        raise RuntimeError(result.stderr.strip() or "llvm-readelf failed")
    alignments = []
    for line in result.stdout.splitlines():
        fields = line.split()
        if fields and fields[0] == "LOAD":
            alignments.append(int(fields[-1], 16))
    return alignments


def data_offset(archive: Path, info: zipfile.ZipInfo) -> int:
    """The offset of an entry's data, i.e. past its local file header."""
    with archive.open("rb") as f:
        f.seek(info.header_offset)
        header = f.read(30)
        signature, _, _, _, _, _, _, _, _, name_length, extra_length = struct.unpack("<IHHHHHIIIHH", header)
        if signature != 0x04034B50:
            raise RuntimeError(f"bad local header for {info.filename}")
        return info.header_offset + 30 + name_length + extra_length


def abi_of(entry: str) -> str:
    parts = entry.split("/")
    return parts[-2] if len(parts) >= 2 else "?"


def check_archive(archive: Path, readelf: Path | None, zipalign: Path | None) -> dict:
    is_apk = archive.suffix.lower() == ".apk"
    report: dict = {"archive": str(archive), "type": "apk" if is_apk else "aab", "libraries": [], "ok": True}

    with zipfile.ZipFile(archive) as z, tempfile.TemporaryDirectory() as temp:
        entries = [i for i in z.infolist() if i.filename.endswith(".so")]
        for info in sorted(entries, key=lambda i: i.filename):
            name = Path(info.filename).name
            library = {
                "path": info.filename,
                "name": name,
                "abi": abi_of(info.filename),
                "size": info.file_size,
                "origin": KNOWN_ORIGINS.get(name, "unknown: run `./gradlew :app:dependencies` and look for the AAR that contains it"),
                "stored": info.compress_type == zipfile.ZIP_STORED,
            }
            problems = []

            if readelf is None:
                library["loadAlign"] = None
                problems.append("llvm-readelf not found; ELF alignment was not checked")
            else:
                extracted = Path(temp) / f"{len(report['libraries'])}_{name}"
                with z.open(info) as source, extracted.open("wb") as target:
                    shutil.copyfileobj(source, target)
                try:
                    alignments = load_alignments(readelf, extracted)
                    library["loadAlign"] = [hex(a) for a in alignments]
                    if not alignments:
                        problems.append("no LOAD segments found")
                    elif min(alignments) < PAGE_16KB:
                        problems.append(f"LOAD segment aligned to {hex(min(alignments))}, needs {hex(PAGE_16KB)} or more")
                except RuntimeError as error:
                    library["loadAlign"] = None
                    problems.append(f"llvm-readelf: {error}")

            if is_apk:
                if library["stored"]:
                    offset = data_offset(archive, info)
                    library["zipOffset"] = offset
                    library["zipAligned16k"] = offset % PAGE_16KB == 0
                    if not library["zipAligned16k"]:
                        problems.append(f"stored uncompressed at offset {offset}, which is not a multiple of 16384")
                else:
                    # Compressed libraries are extracted at install time, so
                    # their position in the zip does not matter.
                    library["zipAligned16k"] = None

            library["problems"] = problems
            library["ok"] = not problems
            report["ok"] = report["ok"] and library["ok"]
            report["libraries"].append(library)

    if is_apk:
        if zipalign is None:
            report["zipalign"] = {"ran": False, "detail": "zipalign not found"}
        else:
            result = subprocess.run(
                [str(zipalign), "-c", "-P", "16", "-v", "4", str(archive)], capture_output=True, text=True
            )
            output = (result.stdout + result.stderr).strip().splitlines()
            verdict = output[-1].strip() if output else ""
            report["zipalign"] = {
                "ran": True,
                "command": f"{zipalign.name} -c -P 16 -v 4 {archive.name}",
                "exitCode": result.returncode,
                "verdict": verdict,
                "soLines": [line.strip() for line in output if ".so" in line],
            }
            if result.returncode != 0:
                report["ok"] = False
    return report


def print_report(report: dict) -> None:
    print(f"\n{report['archive']}  ({report['type'].upper()})")
    libraries = report["libraries"]
    if not libraries:
        print("  contains no native libraries (.so): nothing can be misaligned.")
    for library in libraries:
        status = "OK  " if library["ok"] else "FAIL"
        align = ",".join(library["loadAlign"]) if library["loadAlign"] else "not checked"
        zip_state = ""
        if report["type"] == "apk":
            if library["stored"]:
                zip_state = f"  stored, zip offset {'aligned' if library['zipAligned16k'] else 'NOT aligned'}"
            else:
                zip_state = "  compressed"
        print(f"  {status} {library['path']:<44} {library['size']:>11,} B  LOAD align {align}{zip_state}")
        print(f"         from: {library['origin']}")
        for problem in library["problems"]:
            print(f"         problem: {problem}")
    if report["type"] == "apk":
        zipalign = report.get("zipalign", {})
        if zipalign.get("ran"):
            print(f"  {zipalign['command']} -> exit {zipalign['exitCode']}: {zipalign['verdict']}")
        else:
            print(f"  zipalign check skipped: {zipalign.get('detail')}")
    else:
        print("  (zipalign applies to APKs; bundletool aligns the APKs it generates from an AAB)")
    print(f"  => {'PASS' if report['ok'] else 'FAIL'}")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("archives", nargs="+", type=Path, help="APK and/or AAB files")
    parser.add_argument("--sdk", type=Path, help="Android SDK directory (default: ANDROID_HOME or the usual location)")
    parser.add_argument("--readelf", type=Path, help="path to llvm-readelf")
    parser.add_argument("--zipalign", type=Path, help="path to zipalign")
    parser.add_argument("--json", type=Path, help="write the full report as JSON")
    args = parser.parse_args()

    sdk = find_sdk(args.sdk)
    readelf = find_readelf(sdk, args.readelf)
    zipalign = find_zipalign(sdk, args.zipalign)
    print(f"SDK:          {sdk or 'not found'}")
    print(f"llvm-readelf: {readelf or 'not found'}")
    print(f"zipalign:     {zipalign or 'not found'}")

    reports = []
    for archive in args.archives:
        if not archive.is_file():
            sys.stderr.write(f"No such file: {archive}\n")
            return 1
        report = check_archive(archive, readelf, zipalign)
        reports.append(report)
        print_report(report)

    has_libraries = any(r["libraries"] for r in reports)
    ok = all(r["ok"] for r in reports) and (readelf is not None or not has_libraries)
    if readelf is None and has_libraries:
        print("\nllvm-readelf was not found, so ELF alignment could not be verified. Install an NDK or pass --readelf.")
    print(f"\nOverall: {'PASS' if ok else 'FAIL'}")
    if args.json:
        args.json.write_text(json.dumps({"ok": ok, "reports": reports}, indent=2), encoding="utf-8")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
