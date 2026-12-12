"""OpenAI-compatible chat surface + Anthropic tool-shape conversion (brief §9.4/§12).

The adapter serves POST /v1/chat/completions in the exact shape mlx-lm emits:
choices[0].message carries content + a separate `reasoning` (and
`reasoning_content`) field, tool_calls in OpenAI function shape, usage counts.
Anthropic-style tool definitions (input_schema) are normalized to OpenAI
function shape on the way in; converters both directions are provided for the
bridge path. /v1/messages itself stays with the LiteLLM bridge.

Streaming honesty: a batch transport cannot produce genuine SSE, so
stream=true is refused with FEATURE_UNSUPPORTED — never fake chunks.
"""
from __future__ import annotations

import time
import uuid

from .errors import KaggleError
from .runtime import protocol


# --- tool shape conversion (Anthropic <-> OpenAI) ---

def anthropic_tools_to_openai(tools: list) -> list:
    out = []
    for t in tools or []:
        if t.get("type") == "function" and "function" in t:
            out.append(t)  # already OpenAI
        elif "input_schema" in t:
            out.append({"type": "function", "function": {
                "name": t.get("name", ""),
                "description": t.get("description", ""),
                "parameters": t.get("input_schema", {}),
            }})
        elif "name" in t and "parameters" in t:
            out.append({"type": "function", "function": t})
    return out


def openai_tool_calls_to_anthropic(tool_calls: list) -> list:
    blocks = []
    for tc in tool_calls or []:
        fn = tc.get("function", {})
        args = fn.get("arguments", {})
        if isinstance(args, str):
            import json
            try:
                args = json.loads(args)
            except json.JSONDecodeError:
                args = {"_raw": args}
        blocks.append({"type": "tool_use", "id": tc.get("id") or f"toolu_{uuid.uuid4().hex[:12]}",
                       "name": fn.get("name", ""), "input": args})
    return blocks


def _normalize_messages(messages: list) -> list:
    """OpenAI messages passthrough; content-part lists flattened to text
    (the runtime is text-only, matching the repo's local contract)."""
    out = []
    for m in messages or []:
        content = m.get("content")
        if isinstance(content, list):
            content = "".join(p.get("text", "") for p in content if isinstance(p, dict))
        out.append({"role": m.get("role", "user"), "content": content or ""})
    return out


def make_chat_handler(context):
    """Returns the POST /v1/chat/completions handler bound to the context."""

    def handle(handler, body: dict) -> None:
        transport = context.transport
        session = context.session
        if transport is None or session is None:
            raise KaggleError("CONNECTION_FAILED", "No Kaggle session is provisioned.")
        if not getattr(session, "ready", True):
            raise KaggleError("SESSION_EXPIRED", "The Kaggle session is not ready.")

        model = body.get("model") or context.default_model
        if model in (None, "default_model"):
            model = context.default_model
        if model not in [m["repoID"] for m in context.manifest["models"]]:
            raise KaggleError("MODEL_UNSUPPORTED", f"{model} is not in the Kaggle manifest.")

        if body.get("stream"):
            if not transport.supports_streaming:
                raise KaggleError("FEATURE_UNSUPPORTED",
                                  "Streaming is unavailable on the file-poll transport (batch only). "
                                  "Use stream=false — OpenCode/curl/OpenAI SDK work; Claude Code's SSE path does not.")
            # Genuine SSE only when a verified streaming transport exists (L4).
            raise KaggleError("FEATURE_UNSUPPORTED", "Streaming transport not verified yet (L4).")

        thinking = bool(body.get("enable_thinking", body.get("thinking", False)))
        params = {
            "temperature": body.get("temperature"),
            "top_p": body.get("top_p"),
            "top_k": body.get("top_k"),
            "max_new_tokens": body.get("max_tokens") or body.get("max_completion_tokens") or 2048,
        }
        tools = anthropic_tools_to_openai(body.get("tools") or [])
        envelope = protocol.make_request("generate", {
            "model": model,
            "messages": _normalize_messages(body.get("messages")),
            "tools": tools,
            "parameters": params,
            "thinking": thinking,
            "stream": False,
        })
        result = transport.request(envelope)

        usage = result.get("usage", {})
        if context.quota is not None:
            context.quota.record_request(envelope["request_id"],
                                         usage.get("prompt_tokens", 0),
                                         usage.get("completion_tokens", 0))

        message: dict = {"role": "assistant", "content": result.get("text", "")}
        reasoning = result.get("reasoning", "")
        if reasoning:
            message["reasoning"] = reasoning
            message["reasoning_content"] = reasoning
        tool_calls = result.get("tool_calls") or []
        finish = "stop"
        if tool_calls:
            message["tool_calls"] = [
                {"id": tc.get("id") or f"call_{uuid.uuid4().hex[:12]}", "type": "function",
                 "function": {"name": tc["name"], "arguments": _json_args(tc.get("arguments", {}))}}
                for tc in tool_calls
            ]
            finish = "tool_calls"
        response = {
            "id": f"chatcmpl-{uuid.uuid4().hex[:24]}",
            "object": "chat.completion",
            "created": int(time.time()),
            "model": model,
            "choices": [{"index": 0, "message": message, "finish_reason": finish}],
            "usage": {"prompt_tokens": usage.get("prompt_tokens", 0),
                      "completion_tokens": usage.get("completion_tokens", 0),
                      "total_tokens": usage.get("total_tokens", 0)},
        }
        handler._send(200, response)

    return handle


def _json_args(args) -> str:
    import json
    return args if isinstance(args, str) else json.dumps(args)
