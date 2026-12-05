#!/usr/bin/env python3
"""Search and authorized download adapter for an independently installed musicdl package."""
import argparse
import base64
import re
import shutil
from authorized_download import SOURCES, MAX_AUDIO, EXTENSIONS, download_authorized, PermissionDenied
import contextlib
import hmac
import json
import os
import secrets
import subprocess
import sys
import tempfile
import threading
import time
from concurrent.futures import ThreadPoolExecutor, as_completed
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

MAX_REQUEST = 16384
MAX_RESPONSE = 2 * 1024 * 1024
MAX_SOURCES = 64
TIMEOUT = 240
SOURCE_TIMEOUT = 40
PARALLEL_SOURCES = 5
SEARCH_BUDGET = 200
LOCK = threading.BoundedSemaphore(1)


def worker(output_path):
    request = json.load(sys.stdin)
    # Upstream emits Rich progress and logs; never mix those into JSON.
    with tempfile.TemporaryDirectory(prefix="coda-musicdl-") as directory:
        os.chdir(directory)
        with contextlib.redirect_stdout(sys.stderr):
            from musicdl import __version__
            from musicdl.modules import MusicClientBuilder
            from musicdl.musicdl import MusicClient
            names = list(MusicClientBuilder.REGISTERED_MODULES)
            if request["action"] == "download":
                result = download_authorized(request, output_path, directory)
            elif request["action"] == "sources":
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
                            "providerID": (str(song.identifier) if source in SOURCES and re.fullmatch(r"[0-9]{1,20}", str(getattr(song, "identifier", ""))) else None),
                            "source": source, "title": title,
                            "artist": clean(getattr(song, "singers", "")),
                            "album": clean(getattr(song, "album", "")),
                            "format": clean(getattr(song, "ext", "")),
                            "duration": clean(getattr(song, "duration", "")),
                            "size": size if isinstance(size, int) and 0 < size < 2**63 else None,
                        })
                        counts[source] += 1
                result = {"results": rows, "counts": counts}
    # Use a separate result file: native extensions and Rich may write directly to stdout.
    with open(output_path, "w", encoding="utf-8") as output:
        json.dump(result, output, ensure_ascii=False)


class WorkerError(RuntimeError):
    def __init__(self, message, code="worker_failed"):
        super().__init__(message)
        self.code = code


def run_worker(payload, timeout=TIMEOUT, download_dir=None):
    # The same interpreter/environment is used for startup and every search.
    # Logs are separate from the JSON response; never send a traceback to clients.
    started = time.monotonic()
    label = ",".join(payload.get("sources", [])) or payload["action"]
    print(f"[musicdl] worker start: {label}", flush=True)
    with tempfile.TemporaryDirectory(prefix="coda-musicdl-result-") as directory:
        output = Path(directory) / "result.json"
        log = Path(directory) / "worker.log"
        with log.open("wb") as stream:
            with subprocess.Popen(
                [sys.executable, "-u", str(Path(__file__).resolve()), "--worker", str(output)],
                stdin=subprocess.PIPE, stdout=stream, stderr=subprocess.STDOUT,
                cwd=directory, env={**os.environ, "PYTHONUTF8": "1"},
            ) as process:
                try:
                    process.communicate(input=json.dumps(payload).encode("utf-8"), timeout=min(5, timeout))
                except subprocess.TimeoutExpired:
                    while process.poll() is None:
                        elapsed = time.monotonic() - started
                        if elapsed >= timeout:
                            process.kill()
                            process.wait()
                            print(f"[musicdl] worker timeout: {label} ({elapsed:.1f}s)", flush=True)
                            raise subprocess.TimeoutExpired(process.args, timeout)
                        print(f"[musicdl] worker running: {label} ({elapsed:.1f}s)", flush=True)
                        try:
                            process.wait(timeout=min(5, max(0.01, timeout - elapsed)))
                        except subprocess.TimeoutExpired:
                            pass
                returncode = process.returncode
        if returncode:
            # Keep full exception details local to the operator, not the HTTP client.
            with log.open("rb") as stream:
                stream.seek(max(0, log.stat().st_size - 16000))
                detail = stream.read().decode("utf-8", errors="replace")
            print(f"[musicdl] {label} failed (exit {returncode})", file=sys.stderr)
            print(detail, file=sys.stderr, flush=True)
            if "PermissionDenied:" in detail:
                raise WorkerError("曲目没有明确下载许可或格式不受支持。", "permission_denied")
            if "ModuleNotFoundError:" in detail or "ImportError:" in detail:
                raise WorkerError("musicdl 或其依赖无法导入；请检查服务终端。", "dependency_import")
            raise WorkerError("musicdl 工作进程失败；请查看服务终端的异常。")
        if not output.is_file() or output.stat().st_size > MAX_RESPONSE:
            raise WorkerError("musicdl 未生成有效结果。", "invalid_result")
        try:
            result = json.loads(output.read_text(encoding="utf-8"))
        except (OSError, ValueError) as exc:
            raise WorkerError("musicdl 结果解析失败。", "invalid_result") from exc
        if not isinstance(result, dict):
            raise WorkerError("musicdl 结果格式错误。", "invalid_result")
        if download_dir is not None:
            ext = result.get("ext")
            if ext not in EXTENSIONS:
                raise WorkerError("下载格式无效", "invalid_result")
            audio = Path(directory) / ("audio." + ext)
            if not audio.is_file() or audio.is_symlink() or not 0 < audio.stat().st_size <= MAX_AUDIO:
                raise WorkerError("下载文件无效", "invalid_result")
            shutil.copyfile(audio, Path(download_dir) / audio.name)
        print(f"[musicdl] worker done: {label} ({time.monotonic() - started:.1f}s)", flush=True)
        return result


def preflight():
    print(f"[musicdl] Python: {sys.executable} ({sys.version.split()[0]})", flush=True)
    result = run_worker({"action": "sources"}, timeout=120)
    names = result.get("sources")
    version = result.get("version")
    if not isinstance(version, str) or not isinstance(names, list) or not names or not all(isinstance(n, str) for n in names):
        raise WorkerError("musicdl 注册表不兼容或为空。", "registry_invalid")
    print(f"[musicdl] version {version}; {len(names)} registered sources", flush=True)
    return result


def search_sources(payload, source_timeout=SOURCE_TIMEOUT, budget=SEARCH_BUDGET):
    """Run each source in a separate bounded worker. Retain successful results."""
    chosen = payload["sources"]
    deadline = time.monotonic() + budget
    counts, errors, results = {}, {}, []

    def search_one(source):
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return source, None, "搜索总时限已到，未执行"
        try:
            response = run_worker(
                {"action": "search", "keyword": payload["keyword"], "sources": [source]},
                timeout=min(source_timeout, remaining),
            )
            rows = response.get("results")
            if not isinstance(rows, list):
                raise WorkerError("音源返回格式无效", "invalid_result")
            print(f"[musicdl] source done: {source}, {len(rows)} result(s)", flush=True)
            return source, rows, None
        except subprocess.TimeoutExpired:
            return source, None, "音源搜索超时"
        except (WorkerError, OSError, ValueError) as exc:
            print(f"[musicdl] source failed: {source}: {type(exc).__name__}", flush=True)
            return source, None, str(exc) if isinstance(exc, WorkerError) else "音源工作进程异常"

    with ThreadPoolExecutor(max_workers=min(PARALLEL_SOURCES, len(chosen))) as executor:
        futures = [executor.submit(search_one, source) for source in chosen]
        for future in as_completed(futures):
            source, rows, error = future.result()
            if error is not None:
                errors[source] = error
            else:
                counts[source] = len(rows)
                results.extend(rows)
    return {"results": results, "counts": counts, "errors": errors}


class Handler(BaseHTTPRequestHandler):
    server_version = "CodaMusicCatalog/1"
    def log_message(self, *_):
        # Log only our fixed route and response status in reply(), never headers.
        pass

    def reply(self, status, payload):
        route = self.path if self.path in {"/v1/search", "/v1/sources", "/v1/download"} else "(unknown route)"
        print(f"[HTTP] {self.command} {route} -> {status}", flush=True)
        body = json.dumps(payload, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def authenticated(self):
        actual = self.headers.get("Authorization", "")
        return hmac.compare_digest(actual, "Bearer " + self.server.token)

    def do_GET(self):
        self.handle_request("GET")

    def do_POST(self):
        self.handle_request("POST")

    def handle_download(self):
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if not 0 < length <= MAX_REQUEST:
                raise ValueError()
            raw = json.loads(self.rfile.read(length))
            source, provider_id = raw["source"], raw["provider_id"]
            client_id, lossless = raw.get("client_id", ""), raw.get("lossless", False)
            if (source not in SOURCES or source not in self.server.registry["sources"]
                    or not isinstance(provider_id, str) or not re.fullmatch(r"[0-9]{1,20}", provider_id)
                    or not isinstance(client_id, str) or len(client_id) > 128 or not isinstance(lossless, bool)):
                raise ValueError()
        except (ValueError, TypeError, KeyError):
            self.reply(400, {"error": "Invalid authorized download request"})
            return
        if not LOCK.acquire(blocking=False):
            self.reply(429, {"error": "Another request is running"})
            return
        try:
            print(f"[musicdl] authorized download: {source}", flush=True)
            with tempfile.TemporaryDirectory(prefix="coda-download-") as directory:
                meta = run_worker({"action": "download", "source": source, "provider_id": provider_id,
                                   "client_id": client_id, "lossless": lossless},
                                  timeout=180, download_dir=directory)
                audio = Path(directory) / ("audio." + meta["ext"])
                header = base64.b64encode(json.dumps(meta, ensure_ascii=False).encode()).decode()
                self.send_response(200)
                self.send_header("Content-Type", "application/octet-stream")
                self.send_header("Content-Length", str(audio.stat().st_size))
                self.send_header("X-Coda-Metadata", header)
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                try:
                    with audio.open("rb") as stream:
                        shutil.copyfileobj(stream, self.wfile, length=65536)
                except (BrokenPipeError, ConnectionResetError):
                    pass
                print("[HTTP] POST /v1/download -> 200", flush=True)
        except subprocess.TimeoutExpired:
            self.reply(504, {"error": "Download timed out"})
        except WorkerError as exc:
            self.reply(403 if exc.code == "permission_denied" else 502, {"error": str(exc), "code": exc.code})
        except (OSError, ValueError):
            self.reply(502, {"error": "Download failed"})
        finally:
            LOCK.release()

    def handle_request(self, method):
        if not self.authenticated():
            self.reply(401, {"error": "Unauthorized"})
            return
        if method == "GET" and self.path == "/v1/sources":
            # The registry was checked before listening; no Python import on connection.
            self.reply(200, self.server.registry)
            return
        elif method == "POST" and self.path == "/v1/download":
            self.handle_download()
            return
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
        if any(source not in self.server.registry["sources"] for source in payload["sources"]):
            self.reply(400, {"error": "Invalid source selection"})
            return
        print(f"[musicdl] search received: {len(payload['sources'])} source(s)", flush=True)
        if not LOCK.acquire(blocking=False):
            self.reply(429, {"error": "Another request is running"})
            return
        try:
            started = time.monotonic()
            result = search_sources(payload)
            print(f"[musicdl] search finished: {len(result['results'])} result(s), {len(result['errors'])} failed source(s), {time.monotonic() - started:.1f}s", flush=True)
            self.reply(200, result)
        except subprocess.TimeoutExpired:
            self.reply(504, {"error": "Source search timed out"})
        except WorkerError as exc:
            self.reply(502, {"error": str(exc), "code": exc.code})
        except (OSError, ValueError) as exc:
            print(f"[musicdl] worker communication failed: {type(exc).__name__}", file=sys.stderr, flush=True)
            self.reply(502, {"error": "musicdl 工作进程通信失败；请检查服务终端。", "code": "worker_io"})
        finally:
            LOCK.release()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--worker", metavar="RESULT_FILE", help=argparse.SUPPRESS)
    parser.add_argument("--check", action="store_true", help="Check musicdl imports and source registry, then exit")
    parser.add_argument("--port", type=int, default=8765)
    args = parser.parse_args()
    if args.worker:
        worker(args.worker)
        return
    try:
        registry = preflight()
    except subprocess.TimeoutExpired:
        print("[musicdl] Startup check timed out after 120 seconds.", file=sys.stderr)
        return 1
    except (WorkerError, OSError) as exc:
        print(f"[musicdl] Startup check failed: {exc}", file=sys.stderr)
        print(f"[musicdl] Check dependencies with: {sys.executable} -m pip check", file=sys.stderr)
        return 1
    if args.check:
        return 0
    token = os.environ.get("CODA_MUSICDL_TOKEN") or secrets.token_urlsafe(32)
    server = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    server.token = token
    server.registry = {**registry, "downloadSources": sorted(SOURCES.intersection(registry["sources"]))}
    print(f"Endpoint: http://127.0.0.1:{args.port}")
    print(f"Access token: {token}", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    sys.exit(main())
