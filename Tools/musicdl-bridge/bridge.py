#!/usr/bin/env python3
"""Metadata-only adapter for a separately installed, authorized musicdl package."""
import argparse
import contextlib
import hmac
import io
import json
import os
import secrets
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

MAX_REQUEST = 16384
MAX_RESPONSE = 2 * 1024 * 1024
MAX_SOURCES = 64
TIMEOUT = 240
LOCK = threading.BoundedSemaphore(1)


def worker():
    request = json.load(sys.stdin)
    output = sys.stdout
    # Upstream emits Rich progress and logs; never mix those into JSON.
    with tempfile.TemporaryDirectory(prefix="coda-musicdl-") as directory:
        os.chdir(directory)
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            from musicdl import __version__
            from musicdl.modules import MusicClientBuilder
            from musicdl.musicdl import MusicClient
            names = list(MusicClientBuilder.REGISTERED_MODULES)
            if request["action"] == "sources":
                result = {"version": __version__, "sources": names}
            else:
                chosen = request["sources"]
                if not chosen or len(chosen) > MAX_SOURCES or any(n not in names for n in chosen):
                    raise ValueError("Invalid source selection")
                keyword = request["keyword"]
                if not isinstance(keyword, str) or not 0 < len(keyword.strip()) <= 200:
                    raise ValueError("Invalid keyword")
                # Metadata only. Do not call download(), use cookies, proxies,
                # DRM helpers or pass provider-specific override parameters.
                configs = {n: {"work_dir": directory, "search_size_per_source": 10,
                               "max_retries": 1, "auto_set_proxies": False,
                               "disable_print": True} for n in chosen}
                client = MusicClient(music_sources=chosen, init_music_clients_cfg=configs,
                                     clients_threadings={n: 2 for n in chosen},
                                     requests_overrides={n: {"timeout": 15} for n in chosen})
                response = client.search(keyword=keyword)
                rows, counts = [], {}
                for source in chosen:
                    songs = response.get(source) or []
                    counts[source] = 0
                    for song in songs[:10]:
                        def clean(value):
                            return str(value or "")[:400]
                        title = clean(getattr(song, "song_name", ""))
                        if not title:
                            continue
                        size = getattr(song, "file_size_bytes", None)
                        rows.append({
                            "id": secrets.token_hex(12),
                            "source": source, "title": title,
                            "artist": clean(getattr(song, "singers", "")),
                            "album": clean(getattr(song, "album", "")),
                            "format": clean(getattr(song, "ext", "")),
                            "duration": clean(getattr(song, "duration", "")),
                            "size": size if isinstance(size, int) and 0 < size < 2**63 else None,
                        })
                        counts[source] += 1
                result = {"results": rows, "counts": counts}
    json.dump(result, output, ensure_ascii=False)


def run_worker(payload):
    completed = subprocess.run(
        [sys.executable, str(Path(__file__).resolve()), "--worker"],
        input=json.dumps(payload), capture_output=True, text=True, timeout=TIMEOUT,
        cwd=tempfile.gettempdir(), env={**os.environ, "PYTHONUTF8": "1"},
    )
    if completed.returncode or len(completed.stdout.encode()) > MAX_RESPONSE:
        raise RuntimeError("musicdl worker failed; check installed package and dependencies")
    return json.loads(completed.stdout)


class Handler(BaseHTTPRequestHandler):
    server_version = "CodaMusicCatalog/1"
    def log_message(self, *_):
        pass

    def reply(self, status, payload):
        body = json.dumps(payload, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def authenticated(self):
        actual = self.headers.get("Authorization", "")
        return hmac.compare_digest(actual, "Bearer " + self.server.token)

    def do_GET(self):
        self.handle_request("GET")

    def do_POST(self):
        self.handle_request("POST")

    def handle_request(self, method):
        if not self.authenticated():
            self.reply(401, {"error": "Unauthorized"})
            return
        if method == "GET" and self.path == "/v1/sources":
            payload = {"action": "sources"}
        elif method == "POST" and self.path == "/v1/search":
            try:
                length = int(self.headers.get("Content-Length", "0"))
                if not 0 < length <= MAX_REQUEST:
                    raise ValueError()
                raw = json.loads(self.rfile.read(length))
                sources, keyword = raw["sources"], raw["keyword"]
                if not isinstance(sources, list) or not 0 < len(sources) <= MAX_SOURCES:
                    raise ValueError()
                if not all(isinstance(n, str) and len(n) <= 80 for n in sources):
                    raise ValueError()
                if not isinstance(keyword, str) or not 0 < len(keyword.strip()) <= 200:
                    raise ValueError()
                payload = {"action": "search", "sources": list(dict.fromkeys(sources)), "keyword": keyword}
            except (ValueError, TypeError, KeyError, AttributeError):
                self.reply(400, {"error": "Invalid search request"})
                return
        else:
            self.reply(404, {"error": "Not found"})
            return
        if not LOCK.acquire(blocking=False):
            self.reply(429, {"error": "Another request is running"})
            return
        try:
            result = run_worker(payload)
            self.reply(200, result)
        except subprocess.TimeoutExpired:
            self.reply(504, {"error": "Source search timed out"})
        except (RuntimeError, ValueError):
            self.reply(502, {"error": "musicdl unavailable or incompatible; check installation"})
        finally:
            LOCK.release()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--worker", action="store_true")
    parser.add_argument("--port", type=int, default=8765)
    args = parser.parse_args()
    if args.worker:
        worker()
        return
    token = os.environ.get("CODA_MUSICDL_TOKEN") or secrets.token_urlsafe(32)
    server = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    server.token = token
    print(f"Endpoint: http://127.0.0.1:{args.port}")
    print(f"Access token: {token}", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
