#!/usr/bin/env python3
"""A tiny HTTP server for the integration tests.

Development tool only. It lets a test running on the Android emulator or in
Chrome fetch fixtures from, and hand outputs back to, the development machine,
so that the outputs can be inspected with ffprobe on the host.

    GET  /health                      -> "ok"
    GET  /fixtures/<name>             -> a file from ./fixtures
    PUT  /outputs/<platform>/<name>   -> saved to ./test_outputs/<platform>/<name>
    POST /log/<platform>              -> appended to ./test_outputs/<platform>/device.log

The server binds to 127.0.0.1 unless told otherwise. The Android emulator
reaches it as 10.0.2.2, which Android maps to the host's loopback interface;
an iOS simulator as localhost; a physical Android device through
`adb reverse tcp:8765 tcp:8765`.

A physical iPhone has no such tunnel. For that case only, `--host 0.0.0.0`
makes the server reachable from the local network. It has no authentication
and accepts uploads, so use it on a trusted network and stop it afterwards.

    python tool/fixture_server.py [--port 8765] [--host 127.0.0.1] [--fixtures DIR] [--outputs DIR]
"""

from __future__ import annotations

import argparse
import re
import shutil
import sys
import threading
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SAFE_NAME = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$")
CHUNK = 1 << 20


class Handler(BaseHTTPRequestHandler):
    fixtures: Path
    outputs: Path
    lock = threading.Lock()
    protocol_version = "HTTP/1.1"

    def log_message(self, format: str, *args) -> None:  # noqa: A002 - signature of the base class
        sys.stderr.write("[fixture_server] " + (format % args) + "\n")

    # ---- helpers ----

    def _cors(self) -> None:
        # Chrome integration tests run on another origin (the Flutter dev server).
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET, PUT, POST, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "Content-Type, Range")
        self.send_header("Access-Control-Expose-Headers", "Content-Length, Content-Range, Accept-Ranges")

    def _reply(self, status: HTTPStatus, body: str = "") -> None:
        data = body.encode("utf-8")
        self.send_response(status)
        self._cors()
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _parts(self) -> list[str]:
        return [p for p in self.path.split("?", 1)[0].split("/") if p]

    def _body_length(self) -> int | None:
        value = self.headers.get("Content-Length")
        return int(value) if value is not None and value.isdigit() else None

    # ---- methods ----

    def do_OPTIONS(self) -> None:  # noqa: N802 - name required by http.server
        self.send_response(HTTPStatus.NO_CONTENT)
        self._cors()
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_GET(self) -> None:  # noqa: N802
        parts = self._parts()
        if parts == ["health"]:
            self._reply(HTTPStatus.OK, "ok")
            return
        if len(parts) == 2 and parts[0] == "fixtures" and SAFE_NAME.match(parts[1]):
            self._send_file(self.fixtures / parts[1])
            return
        self._reply(HTTPStatus.NOT_FOUND, "not found")

    def _send_file(self, path: Path) -> None:
        if not path.is_file():
            self._reply(HTTPStatus.NOT_FOUND, f"no such fixture: {path.name}")
            return
        size = path.stat().st_size
        start, end = 0, size - 1
        status = HTTPStatus.OK
        range_header = self.headers.get("Range")
        match = re.match(r"^bytes=(\d*)-(\d*)$", range_header or "")
        if match and size > 0:
            first, last = match.groups()
            if first:
                start = int(first)
                end = min(int(last), size - 1) if last else size - 1
            elif last:
                start = max(0, size - int(last))
            if start > end or start >= size:
                self.send_response(HTTPStatus.REQUESTED_RANGE_NOT_SATISFIABLE)
                self._cors()
                self.send_header("Content-Range", f"bytes */{size}")
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            status = HTTPStatus.PARTIAL_CONTENT
        length = end - start + 1 if size > 0 else 0
        self.send_response(status)
        self._cors()
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(length))
        if status == HTTPStatus.PARTIAL_CONTENT:
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.end_headers()
        with path.open("rb") as f:
            f.seek(start)
            remaining = length
            while remaining > 0:
                chunk = f.read(min(CHUNK, remaining))
                if not chunk:
                    break
                self.wfile.write(chunk)
                remaining -= len(chunk)

    def do_PUT(self) -> None:  # noqa: N802
        parts = self._parts()
        if not (len(parts) == 3 and parts[0] == "outputs" and all(SAFE_NAME.match(p) for p in parts[1:])):
            self._reply(HTTPStatus.BAD_REQUEST, "expected /outputs/<platform>/<name>")
            return
        length = self._body_length()
        if length is None:
            self._reply(HTTPStatus.LENGTH_REQUIRED, "Content-Length is required")
            return
        directory = self.outputs / parts[1]
        directory.mkdir(parents=True, exist_ok=True)
        target = directory / parts[2]
        partial = target.with_name(target.name + ".uploading")
        with partial.open("wb") as out:
            remaining = length
            while remaining > 0:
                chunk = self.rfile.read(min(CHUNK, remaining))
                if not chunk:
                    break
                out.write(chunk)
                remaining -= len(chunk)
        if remaining != 0:
            partial.unlink(missing_ok=True)
            self._reply(HTTPStatus.BAD_REQUEST, "the body was shorter than Content-Length")
            return
        partial.replace(target)
        self._reply(HTTPStatus.CREATED, f"saved {target.name} ({length} bytes)")

    def do_POST(self) -> None:  # noqa: N802
        parts = self._parts()
        if not (len(parts) == 2 and parts[0] == "log" and SAFE_NAME.match(parts[1])):
            self._reply(HTTPStatus.BAD_REQUEST, "expected /log/<platform>")
            return
        length = self._body_length() or 0
        text = self.rfile.read(length).decode("utf-8", "replace")
        directory = self.outputs / parts[1]
        directory.mkdir(parents=True, exist_ok=True)
        with self.lock, (directory / "device.log").open("a", encoding="utf-8") as log:
            log.write(text if text.endswith("\n") else text + "\n")
        self._reply(HTTPStatus.OK, "logged")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--host", default="127.0.0.1", help="the interface to bind to (default: loopback only)")
    parser.add_argument("--fixtures", type=Path, default=ROOT / "fixtures")
    parser.add_argument("--outputs", type=Path, default=ROOT / "test_outputs")
    parser.add_argument("--clean", action="store_true", help="empty the outputs directory first")
    args = parser.parse_args()

    if not args.fixtures.is_dir():
        sys.stderr.write(f"No fixtures at {args.fixtures}. Run tool/make_fixtures first.\n")
        return 1
    if args.clean and args.outputs.exists():
        shutil.rmtree(args.outputs)
    args.outputs.mkdir(parents=True, exist_ok=True)

    Handler.fixtures = args.fixtures
    Handler.outputs = args.outputs
    server = ThreadingHTTPServer((args.host, args.port), Handler)
    print(f"fixture_server: http://{args.host}:{args.port}  fixtures={args.fixtures}  outputs={args.outputs}", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
