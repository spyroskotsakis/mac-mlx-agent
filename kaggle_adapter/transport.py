"""Transport layer (brief §8) — the make-or-break abstraction.

KaggleTransport is the internal protocol the rest of the adapter is written
against. Two implementations:

* FilePollTransport — COMPLETE. Batch request/response over the session's
  file channel: push a request envelope, poll output files with backoff
  (429-aware), validate the event stream. No streaming is claimed or
  simulated: stream() refuses, and the adapter reports non-streaming +
  "Claude Code unavailable" upstream.
* JupyterTransport — SKELETON behind the same protocol, gated on live
  verification (L4: programmatic connection URL, real incremental output,
  independent cancel). Selecting it before verification fails honestly.

Design note (recorded in PLAN.md): the brief sketches async signatures; the
adapter is a threaded HTTP server, so the protocol is synchronous here — same
method surface, no event-loop bridging. The request/response channels are
injectable, which is what makes the file-poll round-trip verifiable against
mock session output files with no live Kaggle.
"""
from __future__ import annotations

import json
import logging
import time
from pathlib import Path
from typing import Callable, Iterator, Protocol

from .errors import KaggleError
from .runtime import protocol

log = logging.getLogger("kaggle_adapter")


class KaggleTransport(Protocol):
    mode: str
    supports_streaming: bool

    def connect(self, session: dict) -> None: ...
    def initialize(self, configuration: dict) -> dict: ...
    def request(self, payload: dict) -> dict: ...
    def stream(self, payload: dict) -> Iterator[dict]: ...
    def cancel(self, request_id: str) -> None: ...
    def health(self) -> dict: ...
    def disconnect(self) -> None: ...


def aggregate_events(events: list[dict]) -> dict:
    """Fold a validated event stream into the completed-result shape."""
    text, reasoning, tool_calls, usage = [], [], [], {}
    error = None
    last_seq = 0
    for e in events:
        protocol.validate_envelope(e)
        if e["seq"] <= last_seq:
            raise KaggleError("CONNECTION_FAILED", "Out-of-order event seq from runtime.")
        last_seq = e["seq"]
        p = e.get("payload", {})
        kind = e["event"]
        if kind == "generation.text.delta":
            text.append(p.get("text", ""))
        elif kind == "generation.reasoning.delta":
            reasoning.append(p.get("text", ""))
        elif kind == "generation.tool_call.completed":
            tool_calls.append({"id": p.get("id"), "name": p.get("name"),
                               "arguments": p.get("arguments", {})})
        elif kind == "generation.completed":
            usage = p.get("usage", {})
        elif kind == "generation.cancelled":
            raise KaggleError("REQUEST_CANCELLED")
        elif kind in ("generation.error", "operation.error"):
            error = p
    if error:
        raise KaggleError(error.get("code", "INTERNAL_ERROR"), error.get("message", ""))
    return {"text": "".join(text), "reasoning": "".join(reasoning),
            "tool_calls": tool_calls, "usage": usage, "events": events}


class FilePollTransport:
    """Batch file-channel transport (brief §8.2).

    pusher(envelope) delivers a request to the session's request channel;
    fetcher(request_id) returns the response events once present (None while
    pending). Both are injectable: mock mode uses local directories; live mode
    uses the Kaggle session output surface (push channel gated on L4).
    """

    mode = "file_poll"
    supports_streaming = False

    def __init__(self, pusher: Callable[[dict], None],
                 fetcher: Callable[[str], list[dict] | None],
                 heartbeat: Callable[[], dict | None] | None = None,
                 sleep=time.sleep, timeout_s: float = 600.0):
        self._push = pusher
        self._fetch = fetcher
        self._heartbeat = heartbeat
        self._sleep = sleep
        self._timeout_s = timeout_s
        self._session = None

    def connect(self, session: dict) -> None:
        if not session or session.get("state") != "ready":
            raise KaggleError("SESSION_EXPIRED", "No ready Kaggle session to connect to.")
        self._session = session

    def initialize(self, configuration: dict) -> dict:
        envelope = protocol.make_request("initialize", configuration)
        return self.request(envelope)

    def request(self, payload: dict) -> dict:
        envelope = payload if "operation" in payload else protocol.make_request(
            payload.get("operation", "generate"), payload.get("payload", payload))
        protocol.validate_envelope(envelope)
        rid = envelope["request_id"]
        self._push(envelope)
        delay = 0.5
        waited = 0.0
        while True:
            try:
                events = self._fetch(rid)
            except KaggleError as exc:
                if exc.code == "CONNECTION_FAILED" and waited < self._timeout_s:
                    # transient MCP/429 backoff — keep polling within budget
                    self._sleep(delay)
                    waited += delay
                    delay = min(delay * 2, 5.0)
                    continue
                raise
            if events is not None:
                return aggregate_events(events)
            if waited >= self._timeout_s:
                raise KaggleError("GENERATION_TIMEOUT",
                                  f"No response for {rid} within {int(self._timeout_s)}s.")
            self._sleep(delay)
            waited += delay
            delay = min(delay * 2, 5.0)

    def stream(self, payload: dict) -> Iterator[dict]:
        # Streaming honesty (brief §8.2): a batch transport cannot produce
        # genuine incremental events. Refuse — never chunk a finished answer.
        raise KaggleError("FEATURE_UNSUPPORTED",
                          "The file-poll transport is batch-only; genuine streaming is "
                          "unavailable. Use non-streaming requests (OpenCode/curl/SDK work; "
                          "Claude Code's SSE path does not).")

    def cancel(self, request_id: str) -> None:
        try:
            self._push(protocol.make_request("cancel", {"request_id": request_id}))
        except KaggleError:
            log.warning("Cancel push failed for %s (best effort)", request_id)

    def health(self) -> dict:
        hb = self._heartbeat() if self._heartbeat else None
        return {"transport": self.mode, "streaming": False,
                "session": (self._session or {}).get("state"),
                "heartbeat": hb}

    def disconnect(self) -> None:
        self._session = None


class JupyterTransport:
    """Skeleton (brief §8.1) — gated on live verification L4.

    Will speak Jupyter messaging (shell/iopub/control/heartbeat) to the remote
    kernel for real request/response and possibly genuine incremental output.
    Until L4 passes (programmatic connection URL? real deltas? independent
    cancel?), every operation fails honestly instead of pretending.
    """

    mode = "jupyter"
    supports_streaming = True   # capability claim only once verified

    _GATE = ("Jupyter transport is not verified yet (live gate L4: programmatic "
             "connection URL, real incremental output, independent cancel). "
             "Use transport.mode=file_poll until then.")

    def connect(self, session: dict) -> None:
        raise KaggleError("FEATURE_UNSUPPORTED", self._GATE)

    def initialize(self, configuration: dict) -> dict:
        raise KaggleError("FEATURE_UNSUPPORTED", self._GATE)

    def request(self, payload: dict) -> dict:
        raise KaggleError("FEATURE_UNSUPPORTED", self._GATE)

    def stream(self, payload: dict) -> Iterator[dict]:
        raise KaggleError("FEATURE_UNSUPPORTED", self._GATE)

    def cancel(self, request_id: str) -> None:
        raise KaggleError("FEATURE_UNSUPPORTED", self._GATE)

    def health(self) -> dict:
        return {"transport": self.mode, "verified": False}

    def disconnect(self) -> None:
        pass


def local_channel_pusher(requests_dir: Path) -> Callable[[dict], None]:
    requests_dir.mkdir(parents=True, exist_ok=True)

    def push(envelope: dict) -> None:
        target = requests_dir / f"{envelope['request_id']}.json"
        tmp = target.with_suffix(".tmp")
        tmp.write_text(json.dumps(envelope))
        tmp.rename(target)

    return push


def local_channel_fetcher(responses_dir: Path) -> Callable[[str], list[dict] | None]:
    def fetch(request_id: str) -> list[dict] | None:
        f = responses_dir / f"{request_id}.json"
        if not f.is_file():
            return None
        try:
            return json.loads(f.read_text())
        except (OSError, json.JSONDecodeError):
            return None

    return fetch


def get_transport(mode: str, **kwargs) -> KaggleTransport:
    if mode == "file_poll":
        return FilePollTransport(**kwargs)
    if mode == "jupyter":
        return JupyterTransport()
    raise KaggleError("FEATURE_UNSUPPORTED", f"Unknown transport mode {mode!r}.")
