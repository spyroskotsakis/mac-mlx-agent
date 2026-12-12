"""Local OpenAI-compatible HTTP contract on 127.0.0.1:8001 (brief §3/§12).

Same shape mlx_lm.server exposes, so the app's health poll, the client-config
writers, and the LiteLLM bridge work unchanged against `activePort`. The server
binds loopback only; there is no new public endpoint.
"""
from __future__ import annotations

import json
import logging
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from . import __version__
from .errors import ERROR_CODES, KaggleError, error_envelope
from .manifest import load_manifest

log = logging.getLogger("kaggle_adapter")


class AdapterContext:
    """Everything the HTTP handlers need. Later phases attach the session
    manager, quota tracker, and transport here — the handlers stay thin."""

    def __init__(self, paths, manifest: dict):
        self.paths = paths
        self.manifest = manifest
        self.session = None          # session.SessionManager (phase D)
        self.quota = None            # quota.QuotaTracker (phase G)
        self.transport = None        # transport.KaggleTransport (phase F)
        self.chat_handler = None     # openai_compat.handle_chat (phase J)
        self.default_model = None
        self.mock = False
        self.mock_session = None

    def status(self) -> dict:
        sess = self.session.snapshot() if self.session else None
        quota = self.quota.summary() if self.quota else None
        streaming = bool(self.transport and self.transport.supports_streaming)
        return {
            "backend": "kaggle",
            "adapter_version": __version__,
            "mock": self.mock,
            "default_model": self.default_model,
            "session": sess,
            "quota": quota,
            "transport": {
                "mode": getattr(self.transport, "mode", "file_poll"),
                "streaming": streaming,
            },
            # Claude Code's Messages API needs genuine SSE; batch transports
            # cannot provide it (brief §8.2). State the consequence, never hide it.
            "claude_code_available": streaming,
            "models": [m["repoID"] for m in self.manifest["models"]],
        }


class _Handler(BaseHTTPRequestHandler):
    server_version = f"KaggleAdapter/{__version__}"
    protocol_version = "HTTP/1.1"
    context: AdapterContext  # set by AdapterServer

    def log_message(self, fmt, *args):  # route through the redacting logger
        log.info("%s - %s", self.address_string(), fmt % args)

    def _send(self, status: int, body: dict) -> None:
        payload = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def _read_json(self) -> dict:
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length else b"{}"
        try:
            data = json.loads(raw or b"{}")
        except json.JSONDecodeError:
            raise KaggleError("FEATURE_UNSUPPORTED", "Request body is not valid JSON.")
        if not isinstance(data, dict):
            raise KaggleError("FEATURE_UNSUPPORTED", "Request body must be a JSON object.")
        return data

    def do_GET(self):
        try:
            if self.path == "/v1/models":
                # Health contract: 200 only once the backend can actually serve
                # (session ready). While provisioning, the app/CLI health poll
                # keeps waiting instead of declaring a dead model ready.
                if self.context.session is not None and not self.context.session.ready:
                    snap = self.context.session.snapshot() or {}
                    code = snap.get("error_code") or "CONNECTION_FAILED"
                    raise KaggleError(code, snap.get("error_message")
                                      or "Kaggle session is still provisioning.")
                self._send(200, {
                    "object": "list",
                    "data": [
                        {"id": m["repoID"], "object": "model", "owned_by": "kaggle",
                         "display_name": m["displayName"]}
                        for m in self.context.manifest["models"]
                    ],
                })
            elif self.path == "/kaggle/status":
                self._send(200, self.context.status())
            else:
                self._send(404, error_envelope("FEATURE_UNSUPPORTED", f"Unknown path {self.path}"))
        except KaggleError as exc:
            self._send(exc.status, exc.envelope())
        except Exception as exc:  # noqa: BLE001 — never leak a traceback to the client
            log.exception("GET %s failed", self.path)
            self._send(500, error_envelope("INTERNAL_ERROR", str(exc)))

    def do_POST(self):
        try:
            if self.path == "/v1/chat/completions":
                body = self._read_json()
                self._handle_chat(body)
            else:
                self._send(404, error_envelope("FEATURE_UNSUPPORTED", f"Unknown path {self.path}"))
        except KaggleError as exc:
            self._send(exc.status, exc.envelope())
        except Exception as exc:  # noqa: BLE001
            log.exception("POST %s failed", self.path)
            self._send(500, error_envelope("INTERNAL_ERROR", str(exc)))

    def _handle_chat(self, body: dict) -> None:
        # No remote session/transport yet — answer honestly (phases D/F/J wire
        # the provisioned-session path). Never fake a completion.
        if self.context.session is None or self.context.transport is None or self.context.chat_handler is None:
            raise KaggleError(
                "CONNECTION_FAILED",
                "No Kaggle remote session is provisioned. Start the server with a "
                "connected Kaggle account (./kaggle.sh auth) to provision one.",
            )
        self.context.chat_handler(self, body)


class AdapterServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, port: int, context: AdapterContext):
        self.context = context
        handler = type("BoundHandler", (_Handler,), {"context": context})
        super().__init__(("127.0.0.1", port), handler)


def serve(port: int, context: AdapterContext) -> AdapterServer:
    server = AdapterServer(port, context)
    log.info("Kaggle adapter listening on http://127.0.0.1:%d (OpenAI API at /v1)", port)
    return server
