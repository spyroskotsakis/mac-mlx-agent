"""Adapter wiring: session + quota + transport + chat handler into the context.

Two modes:
* mock (config transport.mock=true or KAGGLE_MOCK=1): an in-process MockSession
  with a stub model behind the real FilePollTransport — the full HTTP contract
  is exercisable with no Kaggle account. Reported as mock=true in status.
* live: Keychain token -> MCP client -> SessionManager.provision -> transport
  initialize + load_model. Live session steps are gated on the operator's
  account (L1-L4); failures surface as KAGGLE_* errors, never local fallback.
"""
from __future__ import annotations

import json
import logging
import os
from pathlib import Path

from .errors import KaggleError
from .manifest import default_model, load_manifest, model_by_id
from .paths import StatePaths
from .quota import QuotaTracker
from .server import AdapterContext
from .transport import FilePollTransport, get_transport, local_channel_fetcher, local_channel_pusher

log = logging.getLogger("kaggle_adapter")


def read_config(paths: StatePaths) -> dict:
    try:
        return json.loads(paths.config_json.read_text())
    except (OSError, json.JSONDecodeError):
        return {}


def build_context(paths: StatePaths) -> AdapterContext:
    manifest = load_manifest(paths.root)
    config = read_config(paths)
    context = AdapterContext(paths, manifest)
    context.default_model = config.get("model") or default_model(manifest)["repoID"]
    context.mock = bool(config.get("transport", {}).get("mock")) or os.environ.get("KAGGLE_MOCK") == "1"

    qcfg = config.get("quota", {})
    context.quota = QuotaTracker(paths,
                                 cap_hours=qcfg.get("weekly_gpu_hours", 30.0),
                                 hard_stop=qcfg.get("hard_stop", True))

    mode = config.get("transport", {}).get("mode", "file_poll")
    if context.mock:
        from .mock_session import MockSession
        base = paths.root / "mock_session"
        context.mock_session = MockSession(
            base, reply=os.environ.get("KAGGLE_MOCK_REPLY", "mock reply")).start()
        context.transport = FilePollTransport(
            pusher=local_channel_pusher(context.mock_session.requests),
            fetcher=local_channel_fetcher(context.mock_session.responses),
            heartbeat=lambda: _read_json(base / "heartbeat.json"))
        context.session = _MockSessionHandle(context.mock_session)
        log.info("MOCK mode: in-process stub session (no Kaggle account used)")
    else:
        context.transport = get_transport(mode) if mode != "file_poll" else None
        # Live file-poll needs the verified push channel (L4); until then the
        # adapter starts but provisioning reports the gate honestly.
        context.session = _LiveSessionHandle(paths, manifest, config, context)
    from .openai_compat import make_chat_handler
    context.chat_handler = make_chat_handler(context)
    return context


def _read_json(p: Path):
    try:
        return json.loads(p.read_text())
    except (OSError, json.JSONDecodeError):
        return None


class _MockSessionHandle:
    """Session-manager-shaped facade over the in-process mock session."""

    def __init__(self, mock):
        self.mock = mock
        self._snap = {"provider": "kaggle", "state": "ready", "mock": True,
                      "model": "Qwen/Qwen3-8B", "gpu_count": 2,
                      "kernel_session_id": None, "active_request_id": None}

    @property
    def ready(self) -> bool:
        return True

    def snapshot(self) -> dict:
        return self._snap

    def cancel_best_effort(self) -> None:
        self.mock.stop()


class _LiveSessionHandle:
    """Provisions the real session lazily on first start; exposes readiness."""

    def __init__(self, paths, manifest, config, context):
        self.paths = paths
        self.manifest = manifest
        self.config = config
        self.context = context
        self.manager = None
        self._error: KaggleError | None = None
        self._provision()

    def _provision(self) -> None:
        from .auth import require_token
        from .mcp import McpClient
        from .session import SessionManager
        try:
            token = require_token(self.paths)
            username = self.config.get("username") or _kaggle_username()
            if not username:
                raise KaggleError("AUTH_REQUIRED",
                                  "Kaggle username unknown — set it via ./kaggle.sh auth (or config username).")
            client = McpClient(token)
            self.manager = SessionManager(self.paths, self.manifest, self.config,
                                          client=client, quota=self.context.quota)
            model = self.config.get("model") or default_model(self.manifest)["repoID"]
            self.manager.provision(model, username, on_progress=lambda m: log.info("%s", m))
            # initialize + load through the transport once the push channel is
            # verified (L4); until then the session is ready but inference
            # reports the transport gate honestly.
        except KaggleError as exc:
            self._error = exc
            log.error("Provisioning failed: %s", exc)
        except Exception as exc:  # noqa: BLE001
            self._error = KaggleError("CONNECTION_FAILED", str(exc))
            log.error("Provisioning failed: %s", exc)

    @property
    def ready(self) -> bool:
        return self.manager is not None and self.manager.ready

    def snapshot(self) -> dict | None:
        if self.manager is not None:
            return self.manager.snapshot()
        if self._error is not None:
            return {"provider": "kaggle", "state": "error",
                    "error_code": self._error.code, "error_message": self._error.message}
        return None

    def cancel_best_effort(self) -> None:
        if self.manager is not None:
            self.manager.cancel_best_effort()


def _kaggle_username() -> str | None:
    # Classic CLI config first, then the OAuth credentials cache (browser login).
    for name in ("kaggle.json", "credentials.json"):
        p = Path.home() / ".kaggle" / name
        try:
            username = json.loads(p.read_text()).get("username")
            if username:
                return username
        except (OSError, json.JSONDecodeError):
            continue
    return None
