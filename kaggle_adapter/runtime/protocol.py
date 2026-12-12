"""Internal adapter↔runtime protocol (brief §9.1).

Request envelopes carry protocol_version / request_id / operation / payload.
Response events carry request_id + a monotonically increasing seq. This module
is shared: it ships inside the notebook (single source of truth) and is used
by the adapter to validate what comes back.
"""
from __future__ import annotations

import uuid

PROTOCOL_VERSION = "1.0"

OPERATIONS = {
    "health", "hardware", "initialize", "load_model", "unload_model",
    "generate", "count_tokens", "cancel", "status", "shutdown",
}

EVENTS = {
    "request.accepted", "generation.started", "generation.text.delta",
    "generation.reasoning.delta", "generation.tool_call.started",
    "generation.tool_call.delta", "generation.tool_call.completed",
    "generation.completed", "generation.cancelled", "generation.error",
    "operation.result", "operation.error",
}


def new_request_id() -> str:
    return f"req-{uuid.uuid4()}"


def make_request(operation: str, payload: dict, request_id: str | None = None) -> dict:
    if operation not in OPERATIONS:
        raise ValueError(f"unknown operation {operation!r}")
    return {
        "protocol_version": PROTOCOL_VERSION,
        "request_id": request_id or new_request_id(),
        "operation": operation,
        "payload": payload,
    }


class EventStream:
    """Monotonic seq per request — the ordering contract consumers rely on."""

    def __init__(self, request_id: str):
        self.request_id = request_id
        self._seq = 0

    def event(self, event: str, payload: dict | None = None) -> dict:
        if event not in EVENTS:
            raise ValueError(f"unknown event {event!r}")
        self._seq += 1
        return {
            "protocol_version": PROTOCOL_VERSION,
            "request_id": self.request_id,
            "seq": self._seq,
            "event": event,
            "payload": payload or {},
        }


def validate_envelope(data: dict) -> dict:
    if not isinstance(data, dict):
        raise ValueError("envelope must be an object")
    if data.get("protocol_version") != PROTOCOL_VERSION:
        raise ValueError(f"unsupported protocol_version {data.get('protocol_version')!r}")
    if not data.get("request_id"):
        raise ValueError("envelope missing request_id")
    if "operation" in data:
        if data["operation"] not in OPERATIONS:
            raise ValueError(f"unknown operation {data['operation']!r}")
    elif "event" in data:
        if data["event"] not in EVENTS:
            raise ValueError(f"unknown event {data['event']!r}")
        if not isinstance(data.get("seq"), int) or data["seq"] < 1:
            raise ValueError("event missing monotonic seq")
    else:
        raise ValueError("envelope has neither operation nor event")
    return data
