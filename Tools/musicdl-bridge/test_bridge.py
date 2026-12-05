import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

BRIDGE = Path(__file__).with_name("bridge.py").resolve()
spec = importlib.util.spec_from_file_location("coda_bridge", BRIDGE)
bridge = importlib.util.module_from_spec(spec)
sys.path.insert(0, str(BRIDGE.parent))
spec.loader.exec_module(bridge)


class BridgeTests(unittest.TestCase):
    def test_preflight_rejects_empty_registry(self):
        with patch.object(bridge, "run_worker", return_value={"version": "test", "sources": []}):
            with self.assertRaises(bridge.WorkerError):
                bridge.preflight()

    def test_worker_json_isolated_from_stdout(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            package = root / "musicdl"
            package.mkdir()
            (package / "__init__.py").write_text(
                'import os\nos.write(1, b"native startup noise\\n")\n__version__ = "test"\n',
                encoding="utf-8")
            (package / "modules.py").write_text(
                'class MusicClientBuilder:\n    REGISTERED_MODULES = {"TestMusicClient": object()}\n',
                encoding="utf-8")
            (package / "musicdl.py").write_text(
                'class MusicClient: pass\n', encoding="utf-8")
            with patch.dict(os.environ, {"PYTHONPATH": str(root)}):
                self.assertEqual(bridge.run_worker({"action": "sources"}, timeout=10),
                                 {"version": "test", "sources": ["TestMusicClient"]})

    def test_missing_dependency_is_reported(self):
        with tempfile.TemporaryDirectory() as directory:
            package = Path(directory) / "musicdl"
            package.mkdir()
            (package / "__init__.py").write_text(
                'raise ModuleNotFoundError("test_missing_dependency")\n', encoding="utf-8")
            with patch.dict(os.environ, {"PYTHONPATH": directory}):
                with self.assertRaises(bridge.WorkerError) as context:
                    bridge.run_worker({"action": "sources"}, timeout=10)
                self.assertEqual(context.exception.code, "dependency_import")

    def test_search_keeps_successful_sources(self):
        def run(payload, timeout):
            name = payload["sources"][0]
            if name == "SlowMusicClient":
                raise subprocess.TimeoutExpired("worker", timeout)
            if name == "FailedMusicClient":
                raise bridge.WorkerError("mock failure")
            return {"results": [{"source": name, "title": "test"}], "counts": {name: 1}}
        with patch.object(bridge, "run_worker", side_effect=run):
            value = bridge.search_sources({"keyword": "test", "sources":
                ["SlowMusicClient", "GoodMusicClient", "FailedMusicClient"]})
        self.assertEqual(value["counts"], {"GoodMusicClient": 1})
        self.assertEqual(len(value["results"]), 1)
        self.assertEqual(set(value["errors"]), {"SlowMusicClient", "FailedMusicClient"})

    def test_search_budget_expired(self):
        with patch.object(bridge, "run_worker") as worker:
            value = bridge.search_sources({"keyword": "test", "sources": ["TestMusicClient"]}, budget=0)
        worker.assert_not_called()
        self.assertEqual(value["results"], [])
        self.assertIn("TestMusicClient", value["errors"])

    def test_authorized_download_rejects_unverified_source(self):
        import authorized_download as policy
        with patch.object(policy, "fetch") as fetch:
            with self.assertRaises(policy.PermissionDenied):
                policy.official_metadata("QQMusicClient", "123")
        fetch.assert_not_called()

    def test_commons_rejects_nonopen_license(self):
        import authorized_download as policy
        payload = {"query": {"pages": [{"pageid": 1, "imageinfo": [{
            "mime": "audio/mpeg", "size": 42,
            "extmetadata": {"LicenseShortName": {"value": "All rights reserved"}}
        }]}]}}
        with patch.object(policy, "fetch", return_value=json.dumps(payload).encode()):
            with self.assertRaises(policy.PermissionDenied):
                policy.official_metadata("WikimediaCommonsMusicClient", "1")

    def test_jamendo_denied_download(self):
        import authorized_download as policy
        payload = {"headers": {"status": "success"}, "results": [{"id": "1", "audiodownload_allowed": False}]}
        with patch.object(policy, "fetch", return_value=json.dumps(payload).encode()):
            with self.assertRaises(policy.PermissionDenied):
                policy.official_metadata("JamendoMusicClient", "1", "test")

    def test_download_host_policy(self):
        import authorized_download as policy
        self.assertTrue(policy.allowed_url("https://upload.wikimedia.org/audio.mp3", "WikimediaCommonsMusicClient", True))
        self.assertFalse(policy.allowed_url("http://upload.wikimedia.org/audio.mp3", "WikimediaCommonsMusicClient", True))
        self.assertFalse(policy.allowed_url("https://storage.jamendo.com.example.org/audio.mp3", "JamendoMusicClient", True))

    def test_authorized_download_calls_musicdl(self):
        import types
        import authorized_download as policy
        calls = []
        class SongInfo:
            def __init__(self, **kwargs):
                self.__dict__.update(kwargs)
        class Client:
            def __init__(self, **kwargs):
                pass
            def download(self, songs):
                calls.extend(songs)
                song = songs[0]
                Path(song._save_path).write_bytes(song.downloaded_contents)
                return songs
        modules = types.ModuleType("musicdl.modules")
        modules.SongInfo = SongInfo
        implementation = types.ModuleType("musicdl.musicdl")
        implementation.MusicClient = Client
        with tempfile.TemporaryDirectory() as root:
            worker = Path(root) / "worker"
            result = Path(root) / "result"
            worker.mkdir()
            result.mkdir()
            meta = {"audio": "https://upload.wikimedia.org/test.mp3", "ext": "mp3",
                    "license": "CC BY 4.0", "page": "https://commons.wikimedia.org/?curid=1",
                    "title": "test title", "size": 3}
            with patch.dict(sys.modules, {"musicdl.modules": modules, "musicdl.musicdl": implementation}), \
                 patch.object(policy, "official_metadata", return_value=meta), \
                 patch.object(policy, "fetch", return_value=b"abc"):
                value = policy.download_authorized({"source": "WikimediaCommonsMusicClient",
                    "provider_id": "1"}, str(result / "result.json"), str(worker))
            self.assertEqual(len(calls), 1)
            self.assertEqual(calls[0].song_name, "test title")
            self.assertEqual((result / "audio.mp3").read_bytes(), b"abc")
            self.assertEqual(value["license"], "CC BY 4.0")


if __name__ == "__main__":
    unittest.main()
