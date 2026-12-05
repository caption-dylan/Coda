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


if __name__ == "__main__":
    unittest.main()
