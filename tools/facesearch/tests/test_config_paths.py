import importlib.util
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

class ConfigPathTests(unittest.TestCase):
    def load_config(self):
        path = Path(__file__).resolve().parents[1] / "fsearch" / "config.py"
        spec = importlib.util.spec_from_file_location("isolated_config", path)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        return module

    def test_default_root_is_checkout(self):
        with patch.dict(os.environ, {"FO_PROJECT_ROOT": ""}):
            config = self.load_config()
        self.assertEqual(Path(config.PROJECT_ROOT), Path(__file__).resolve().parents[3])
        self.assertTrue(Path(config.PROJECT_ROOT, "Package.swift").is_file())

    def test_existing_override_keeps_outputs_together(self):
        with tempfile.TemporaryDirectory() as root:
            with patch.dict(os.environ, {"FO_PROJECT_ROOT": root}):
                config = self.load_config()
            self.assertEqual(config.project_root(), root)
            self.assertTrue(config.RESULTS_ROOT.startswith(root + os.sep))
            self.assertTrue(config.PROJECT_DB.startswith(root + os.sep))

    def test_missing_override_is_not_created(self):
        with tempfile.TemporaryDirectory() as root:
            missing = os.path.join(root, "missing")
            with patch.dict(os.environ, {"FO_PROJECT_ROOT": missing}):
                config = self.load_config()
            self.assertIsNone(config.project_root())
            self.assertFalse(os.path.exists(missing))
