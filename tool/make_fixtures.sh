#!/usr/bin/env bash
# Generates the test fixtures with ffmpeg (macOS / Linux / Git Bash entry point).
#
# A thin wrapper around tool/make_fixtures.py, which holds the single
# definition of every fixture so that this script and make_fixtures.ps1 cannot
# drift apart. Fixtures are written to ./fixtures and are not committed.
#
# ffmpeg is a development tool here: it creates test inputs. It is never a
# dependency of the package.
#
#   tool/make_fixtures.sh
#   tool/make_fixtures.sh --priority P0
#   tool/make_fixtures.sh --only h264_vfr.mp4
#   tool/make_fixtures.sh --large
#   tool/make_fixtures.sh --list
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Pick the first interpreter that really is Python 3.9 or newer. Merely being
# on PATH is not enough: on Windows `python3` is often the Microsoft Store
# placeholder, which prints an advertisement and does nothing.
python=""
for candidate in python3 python py; do
  if command -v "$candidate" >/dev/null 2>&1 &&
    "$candidate" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 9) else 1)' >/dev/null 2>&1; then
    python="$candidate"
    break
  fi
done
if [ -z "$python" ]; then
  echo "Python 3.9 or newer was not found on PATH." >&2
  exit 1
fi
if ! command -v ffmpeg >/dev/null 2>&1; then
  echo "ffmpeg was not found on PATH (macOS: brew install ffmpeg)." >&2
  exit 1
fi

exec "$python" "$here/make_fixtures.py" "$@"
