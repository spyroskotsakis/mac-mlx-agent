"""Remote session lifecycle (brief §7).

The adapter is the single session owner (one process, one session); the GUI
and CLI observe it through state/session.json. Provisioning: save the private
inference notebook -> create_notebook_session (T4x2, internet on for HF
downloads) -> poll to RUNNING -> ready. Termination (SIGTERM / app quit)
triggers a best-effort cancel so a session never keeps burning GPU quota.
"""
from __future__ import annotations

import json
import logging
import time
from pathlib import Path

from .errors import KaggleError
from .manifest import model_by_id
from .mcp import McpClient, poll_until_running

log = logging.getLogger("kaggle_adapter")

NOTEBOOK_SLUG_NAME = "mlserver-inference"
DEFAULT_SHAPE = "T4x2"


class SessionManager:
    def __init__(self, paths, manifest: dict, config: dict,
                 client: McpClient | None = None, quota=None,
                 template_path: Path | None = None,
                 repo_template: Path | None = None):
        self.paths = paths
        self.manifest = manifest
        self.config = config
        self.client = client
        self.quota = quota                      # QuotaTracker (phase G)
        self.template_path = template_path
        self.repo_template = repo_template if repo_template is not None else (
            Path(__file__).parent.parent / "notebooks" / "inference-template.ipynb")
        self._snapshot: dict | None = None
        self._load_snapshot()

    # --- persistence ---

    def _load_snapshot(self) -> None:
        try:
            self._snapshot = json.loads(self.paths.session_json.read_text())
        except (OSError, json.JSONDecodeError):
            self._snapshot = None

    def _write(self, **fields) -> dict:
        snap = self._snapshot or {}
        snap.update(fields)
        snap["provider"] = "kaggle"
        snap["updated_utc"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        self.paths.state.mkdir(parents=True, exist_ok=True)
        self.paths.session_json.write_text(json.dumps(snap, indent=2) + "\n")
        self._snapshot = snap
        return snap

    def snapshot(self) -> dict | None:
        return self._snapshot

    @property
    def ready(self) -> bool:
        return bool(self._snapshot and self._snapshot.get("state") == "ready")

    # --- provisioning ---

    def provision(self, model_repo: str, username: str,
                  on_progress=lambda msg: None) -> dict:
        from .auth import require_token  # local import: auth <-> session cycle-free

        model = model_by_id(self.manifest, model_repo)
        require_token(self.paths)
        if self.quota is not None:
            self.quota.assert_can_provision()   # QUOTA_EXHAUSTED hard stop
        if self.client is None:
            raise KaggleError("AUTH_REQUIRED", "No MCP client configured.")

        slug = f"{username}/{NOTEBOOK_SLUG_NAME}"
        self._write(state="provisioning", model=model_repo, owner=username,
                    slug=slug, kernel_session_id=None, gpu_count=None,
                    active_request_id=None,
                    created_utc=time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()))
        if self.quota is not None:
            self.quota.record_session_start(None)

        on_progress(f"Pushing private inference notebook {slug}…")
        template = self._template_source()
        self.client.save_notebook(slug, template, machine_shape=DEFAULT_SHAPE)

        on_progress(f"Creating Kaggle session ({DEFAULT_SHAPE}, internet enabled)…")
        created = self.client.create_notebook_session(slug, machine_shape=DEFAULT_SHAPE)
        # Live shape: {name: "operations/create-kernel-session/<id>",
        #              metadata: {kernelSessionId: <id>}}.
        session_id = (created.get("metadata") or {}).get("kernelSessionId")
        if session_id is None:
            session_id = created.get("kernel_session_id") or created.get("id")
        self._write(kernel_session_id=session_id)
        if self.quota is not None:
            self.quota.attach_session_id(session_id)

        on_progress("Waiting for the session to reach RUNNING (backoff polling)…")
        status = poll_until_running(self.client, username, NOTEBOOK_SLUG_NAME,
                                    on_status=lambda s: on_progress(f"Session state: {s}"))
        gpu_count = status.get("gpu_count") or (2 if DEFAULT_SHAPE == "T4x2" else 1)
        snap = self._write(state="ready", gpu_count=gpu_count,
                           machine_shape=DEFAULT_SHAPE)
        on_progress("Kaggle session RUNNING.")
        return snap

    def _template_source(self) -> str:
        candidates = []
        if self.template_path:
            candidates.append(self.template_path)
        candidates.append(self.paths.notebooks / "inference-template.ipynb")
        candidates.append(self.repo_template)
        for c in candidates:
            if c.is_file():
                return c.read_text()
        raise KaggleError("KAGGLE_NOT_INSTALLED",
                          "inference-template.ipynb not found — run ./kaggle.sh setup/repair.")

    # --- teardown ---

    def cancel_best_effort(self) -> None:
        snap = self._snapshot
        if not snap or snap.get("state") in ("cancelled", "expired", None):
            return
        sid = snap.get("kernel_session_id")
        if self.client is not None and sid is not None:
            try:
                self.client.cancel_notebook_session(int(sid))
                log.info("Cancelled Kaggle session %s", sid)
            except Exception as exc:  # noqa: BLE001 — best effort on the way out
                log.warning("Best-effort cancel of session %s failed: %s", sid, exc)
        if self.quota is not None:
            self.quota.record_session_end(sid, reason="cancelled")
        self._write(state="cancelled")

    def mark_expired(self) -> None:
        snap = self._snapshot or {}
        if self.quota is not None:
            self.quota.record_session_end(snap.get("kernel_session_id"), reason="expired")
        self._write(state="expired")

    def mark_error(self, code: str, message: str) -> None:
        self._write(state="error", error_code=code, error_message=message)
