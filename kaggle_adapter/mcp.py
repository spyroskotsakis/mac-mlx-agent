"""Kaggle MCP client (brief §7) — direct HTTPS JSON-RPC, Bearer auth.

The adapter is an MCP *client* of https://www.kaggle.com/mcp; the existing
OpenCode/Claude Code MCP integrations are untouched. Operations used:
create_notebook_session, get_notebook_session_status, cancel_notebook_session,
get_notebook_info, save_notebook, list_notebook_session_output,
download_notebook_output_zip.

The HTTP layer is injectable (`post`) so the whole client is testable against
recorded/mock responses with no live credentials. 401 -> AUTH_EXPIRED,
429 -> rate-limit backoff, 5xx/transport -> CONNECTION_FAILED (bounded).
"""
from __future__ import annotations

import json
import time
import uuid
from typing import Callable

from .errors import KaggleError

MCP_ENDPOINT = "https://www.kaggle.com/mcp"

# (status, headers, body_text)
PostFn = Callable[[str, dict, dict], tuple[int, dict, str]]


def _default_post(url: str, headers: dict, payload: dict) -> tuple[int, dict, str]:
    import httpx  # pinned in the adapter venv; lazy so tests need no httpx

    with httpx.Client(timeout=60.0) as client:
        resp = client.post(url, headers=headers, json=payload)
        return resp.status_code, dict(resp.headers), resp.text


def _parse_body(headers: dict, body: str) -> dict:
    """MCP streamable-HTTP answers are JSON or a single SSE event stream."""
    ctype = (headers.get("content-type") or headers.get("Content-Type") or "").lower()
    if "text/event-stream" in ctype:
        for line in body.splitlines():
            if line.startswith("data:"):
                data = line[5:].strip()
                if data and data != "[DONE]":
                    return json.loads(data)
        raise KaggleError("CONNECTION_FAILED", "Empty SSE response from Kaggle MCP.")
    return json.loads(body)


class McpClient:
    def __init__(self, token: str, endpoint: str = MCP_ENDPOINT,
                 post: PostFn | None = None, sleep=time.sleep):
        self.token = token
        self.endpoint = endpoint
        self._post = post or _default_post
        self._sleep = sleep
        self._session_id: str | None = None

    def _headers(self) -> dict:
        h = {
            "Authorization": f"Bearer {self.token}",
            "Content-Type": "application/json",
            "Accept": "application/json, text/event-stream",
        }
        if self._session_id:
            h["Mcp-Session-Id"] = self._session_id
        return h

    def _rpc(self, method: str, params: dict | None = None, retries: int = 3) -> dict:
        payload = {"jsonrpc": "2.0", "id": str(uuid.uuid4()), "method": method}
        if params is not None:
            payload["params"] = params
        delay = 2.0
        last_err = "no attempt made"
        for attempt in range(retries + 1):
            try:
                status, headers, body = self._post(self.endpoint, self._headers(), payload)
            except KaggleError:
                raise
            except Exception as exc:  # noqa: BLE001 — transport failure
                last_err = str(exc)
                if attempt >= retries:
                    raise KaggleError("CONNECTION_FAILED", f"Kaggle MCP unreachable: {last_err}")
                self._sleep(delay)
                delay = min(delay * 2, 30)
                continue
            if status == 401:
                raise KaggleError("AUTH_EXPIRED")
            if status == 403:
                raise KaggleError("USAGE_NOT_AUTHORIZED",
                                  "Kaggle rejected the request (403) — check account standing and AUP.")
            if status == 429:
                if attempt >= retries:
                    raise KaggleError("CONNECTION_FAILED", "Kaggle MCP rate limit (429) persisted after backoff.")
                retry_after = headers.get("retry-after") or headers.get("Retry-After")
                wait = float(retry_after) if retry_after and retry_after.replace(".", "").isdigit() else delay
                self._sleep(min(wait, 60))
                delay = min(delay * 2, 30)
                continue
            if status >= 500:
                last_err = f"HTTP {status}"
                if attempt >= retries:
                    raise KaggleError("CONNECTION_FAILED", f"Kaggle MCP server error: {last_err}")
                self._sleep(delay)
                delay = min(delay * 2, 30)
                continue
            if status >= 400:
                raise KaggleError("CONNECTION_FAILED", f"Kaggle MCP HTTP {status}: {body[:300]}")
            sid = headers.get("mcp-session-id") or headers.get("Mcp-Session-Id")
            if sid:
                self._session_id = sid
            msg = _parse_body(headers, body)
            if "error" in msg:
                err = msg["error"]
                raise KaggleError("CONNECTION_FAILED",
                                  f"MCP error {err.get('code')}: {err.get('message')}")
            return msg.get("result", {})
        raise KaggleError("CONNECTION_FAILED", last_err)

    def initialize(self) -> dict:
        return self._rpc("initialize", {
            "protocolVersion": "2025-03-26",
            "capabilities": {},
            "clientInfo": {"name": "mlxserver-kaggle-adapter", "version": "1.0.0"},
        })

    def call_tool(self, name: str, arguments: dict) -> dict:
        result = self._rpc("tools/call", {"name": name, "arguments": arguments})
        # MCP tool results carry content blocks; Kaggle returns structured JSON
        # in the first text block (or structuredContent).
        if isinstance(result.get("structuredContent"), dict):
            return result["structuredContent"]
        for block in result.get("content", []):
            if block.get("type") == "text":
                try:
                    return json.loads(block["text"])
                except (json.JSONDecodeError, KeyError):
                    return {"text": block.get("text", "")}
        return result

    # --- Kaggle MCP operations (verified against the live tools/list schemas) ---
    # Every tool wraps its arguments in a `request` object with camelCase fields
    # and protobuf-style `hasX` flags for optional values.

    @staticmethod
    def _req(**fields) -> dict:
        return {"request": fields}

    def create_notebook_session(self, slug: str, machine_shape: str = "T4x2",
                                docker_image: str | None = None) -> dict:
        req = {
            "slug": slug,
            "language": "python", "hasLanguage": True,
            "kernelType": "notebook", "hasKernelType": True,
            "machineShape": machine_shape, "hasMachineShape": True,
            "enableInternet": True, "hasEnableInternet": True,
        }
        if docker_image:
            req["dockerImage"] = docker_image
            req["hasDockerImage"] = True
        return self.call_tool("create_notebook_session", self._req(**req))

    def get_notebook_session_status(self, user_name: str, kernel_slug: str) -> dict:
        return self.call_tool("get_notebook_session_status", self._req(
            userName=user_name, hasUserName=True,
            kernelSlug=kernel_slug, hasKernelSlug=True))

    def cancel_notebook_session(self, kernel_session_id: int) -> dict:
        return self.call_tool("cancel_notebook_session",
                              self._req(kernelSessionId=int(kernel_session_id)))

    def get_notebook_info(self, user_name: str, kernel_slug: str) -> dict:
        return self.call_tool("get_notebook_info", self._req(
            userName=user_name, hasUserName=True,
            kernelSlug=kernel_slug, hasKernelSlug=True))

    def save_notebook(self, slug: str, text: str, machine_shape: str = "T4x2",
                      title: str = "mlserver-inference") -> dict:
        return self.call_tool("save_notebook", self._req(
            slug=slug, hasSlug=True,
            newTitle=title, hasNewTitle=True,
            text=text, hasText=True,
            language="python", hasLanguage=True,
            kernelType="notebook", hasKernelType=True,
            isPrivate=True, hasIsPrivate=True,
            enableGpu=True, hasEnableGpu=True,
            enableInternet=True, hasEnableInternet=True,
            machineShape=machine_shape, hasMachineShape=True))

    def list_notebook_session_output(self, kernel_session_id: int) -> dict:
        return self.call_tool("list_notebook_session_output",
                              self._req(kernelSessionId=int(kernel_session_id)))

    def download_notebook_output_zip(self, kernel_session_id: int) -> dict:
        return self.call_tool("download_notebook_output_zip",
                              self._req(kernelSessionId=int(kernel_session_id)))

    def get_accelerator_quota(self) -> dict:
        """Real Kaggle GPU/TPU quota (live L3 reconciliation source)."""
        return self.call_tool("get_accelerator_quota", self._req())

    def get_user_profile(self, user_name: str) -> dict:
        return self.call_tool("get_user_profile", self._req(
            userName=user_name, hasUserName=True))


# Session status values documented by Kaggle (brief §7).
RUNNING = "RUNNING"
TERMINAL_BAD = {"ERROR", "CANCEL_REQUESTED", "CANCEL_ACKNOWLEDGED"}
TERMINAL_GOOD = {"COMPLETE"}


def poll_until_running(client: McpClient, user_name: str, kernel_slug: str,
                       timeout_s: float = 600.0, sleep=time.sleep,
                       on_status: Callable[[str], None] | None = None) -> dict:
    """Exponential backoff (2s -> 30s cap) until RUNNING or a terminal state."""
    delay = 2.0
    waited = 0.0
    while True:
        status = client.get_notebook_session_status(user_name, kernel_slug)
        state = status.get("state") or status.get("status") or "UNKNOWN"
        if on_status:
            on_status(state)
        if state == RUNNING:
            return status
        if state in TERMINAL_BAD:
            raise KaggleError("CONNECTION_FAILED",
                              f"Kaggle session entered {state}: {status.get('failure_message', '')}".strip())
        if state in TERMINAL_GOOD:
            raise KaggleError("SESSION_EXPIRED", "Kaggle session completed before becoming interactive.")
        if waited >= timeout_s:
            raise KaggleError("GENERATION_TIMEOUT",
                              f"Kaggle session did not reach RUNNING within {int(timeout_s)}s (last: {state}).")
        sleep(delay)
        waited += delay
        delay = min(delay * 2, 30.0)
