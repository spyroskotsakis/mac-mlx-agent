"""Session lifecycle tests against the scripted MCP (phase D gate)."""
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from kaggle_adapter.errors import KaggleError
from kaggle_adapter.manifest import load_manifest
from kaggle_adapter.mock import ScriptedMcp, happy_session_script
from kaggle_adapter.paths import StatePaths
from kaggle_adapter.session import SessionManager

REPO = Path(__file__).resolve().parents[2]


class QuotaStub:
    def __init__(self, block=False):
        self.block = block
        self.events = []

    def assert_can_provision(self):
        if self.block:
            raise KaggleError("QUOTA_EXHAUSTED")

    def record_session_start(self, sid):
        self.events.append(("start", sid))

    def attach_session_id(self, sid):
        self.events.append(("attach", sid))

    def record_session_end(self, sid, reason):
        self.events.append(("end", sid, reason))


class SessionTestBase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.paths = StatePaths(Path(self.tmp.name))
        self.paths.ensure()
        self.template = Path(self.tmp.name) / "inference-template.ipynb"
        self.template.write_text(json.dumps({"cells": [], "metadata": {},
                                             "nbformat": 4, "nbformat_minor": 5}))
        self.manifest = load_manifest(REPO)
        self.script = happy_session_script()
        self.client = ScriptedMcp(self.script)
        self.quota = QuotaStub()
        self.mgr = SessionManager(self.paths, self.manifest, {},
                                  client=self.client, quota=self.quota,
                                  template_path=self.template,
                                  repo_template=Path(self.tmp.name) / "no-repo-template.ipynb")

    def tearDown(self):
        self.tmp.cleanup()

    def provision(self):
        with patch("kaggle_adapter.auth.require_token", return_value="KGATtesttoken123456"):
            return self.mgr.provision("Qwen/Qwen3-8B", "tester")


class TestProvisioning(SessionTestBase):
    def test_happy_path(self):
        snap = self.provision()
        self.assertEqual(snap["state"], "ready")
        self.assertEqual(snap["gpu_count"], 2)
        self.assertEqual(snap["kernel_session_id"], 123456)
        self.assertEqual(snap["model"], "Qwen/Qwen3-8B")
        tools = [name for name, _ in self.client.calls]
        self.assertEqual(tools[0], "save_notebook")
        self.assertIn("create_notebook_session", tools)
        save_args = self.client.calls[0][1]
        self.assertEqual(save_args["slug"], "tester/mlserver-inference")
        persisted = json.loads(self.paths.session_json.read_text())
        self.assertEqual(persisted["state"], "ready")
        self.assertIn(("start", None), self.quota.events)
        self.assertIn(("attach", 123456), self.quota.events)

    def test_quota_hard_stop_blocks_before_create(self):
        self.quota.block = True
        with self.assertRaises(KaggleError) as ctx:
            self.provision()
        self.assertEqual(ctx.exception.code, "QUOTA_EXHAUSTED")
        self.assertEqual(self.client.calls, [])

    def test_auth_required_blocks(self):
        with patch("kaggle_adapter.auth.require_token",
                   side_effect=KaggleError("AUTH_REQUIRED")):
            with self.assertRaises(KaggleError) as ctx:
                self.mgr.provision("Qwen/Qwen3-8B", "tester")
        self.assertEqual(ctx.exception.code, "AUTH_REQUIRED")
        self.assertEqual(self.client.calls, [])

    def test_unsupported_model_blocks(self):
        with self.assertRaises(KaggleError) as ctx:
            self.mgr.provision("Qwen/Qwen4-35B-A3B", "tester")
        self.assertEqual(ctx.exception.code, "MODEL_UNSUPPORTED")

    def test_missing_template(self):
        self.template.unlink()
        with self.assertRaises(KaggleError) as ctx:
            self.provision()
        self.assertEqual(ctx.exception.code, "KAGGLE_NOT_INSTALLED")

    def test_repo_template_fallback(self):
        # state-dir template absent -> the shipped repo notebook is used
        self.template.unlink()
        repo_nb = Path(self.tmp.name) / "repo-template.ipynb"
        repo_nb.write_text(self.template.read_text() if self.template.exists()
                           else json.dumps({"cells": [], "nbformat": 4, "nbformat_minor": 5}))
        mgr = SessionManager(self.paths, self.manifest, {}, client=self.client,
                             quota=self.quota, repo_template=repo_nb)
        with patch("kaggle_adapter.auth.require_token", return_value="KGATtesttoken123456"):
            snap = mgr.provision("Qwen/Qwen3-8B", "tester")
        self.assertEqual(snap["state"], "ready")


class TestTeardown(SessionTestBase):
    def test_cancel_best_effort(self):
        self.provision()
        self.mgr.cancel_best_effort()
        cancels = [a for n, a in self.client.calls if n == "cancel_notebook_session"]
        self.assertEqual(cancels, [{"kernel_session_id": 123456}])
        self.assertEqual(self.mgr.snapshot()["state"], "cancelled")
        self.assertIn(("end", 123456, "cancelled"), self.quota.events)
        # idempotent: a second cancel does not re-call
        self.mgr.cancel_best_effort()
        self.assertEqual(len([n for n, _ in self.client.calls
                              if n == "cancel_notebook_session"]), 1)

    def test_cancel_swallows_remote_failure(self):
        self.provision()
        self.client.fail_tools["cancel_notebook_session"] = KaggleError("CONNECTION_FAILED")
        self.mgr.cancel_best_effort()  # must not raise
        self.assertEqual(self.mgr.snapshot()["state"], "cancelled")

    def test_mark_expired(self):
        self.provision()
        self.mgr.mark_expired()
        self.assertEqual(self.mgr.snapshot()["state"], "expired")
        self.assertIn(("end", 123456, "expired"), self.quota.events)
        self.assertFalse(self.mgr.ready)


if __name__ == "__main__":
    unittest.main()
