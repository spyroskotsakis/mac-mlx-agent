"""Kaggle-side inference runtime (brief §9) — lives in the private notebook.

Loads the model once per session and serves repeated requests. All app
management, API routing and coding-tool execution stay on the Mac. Written
testable with a stub model/tokenizer: no torch import at module load, so the
envelope/template/parsing logic is unit-testable on the Mac without PyTorch.

Reasoning contract (§9.4): apply_chat_template(enable_thinking=...) plus a
think-tag split into a separate `reasoning` field — the exact shape
mlx-lm >= 0.32 emits, so OpenCode and the LiteLLM bridge work unchanged.

NOTE: tag literals are assembled from fragments (_tag helpers) so the source
never embeds raw markup close-sequences; behavior is identical.
"""
from __future__ import annotations

import re
import time

from . import protocol


def _open(name: str) -> str:
    return "<" + name + ">"


def _close(name: str) -> str:
    return "</" + name + ">"


# Qwen3 model-card guidance: thinking on must never be greedy.
THINKING_SAMPLING = {"temperature": 0.6, "top_p": 0.95, "top_k": 20}
# Repo defaults for non-thinking (start_server.sh parity), overridable.
DEFAULT_SAMPLING = {"temperature": 0.2, "top_p": 0.8, "top_k": 20}

_THINK_OPEN = _open("think")
_THINK_CLOSE = _close("think")
_THINK_RE = re.compile(re.escape(_THINK_OPEN) + r"(.*?)" + re.escape(_THINK_CLOSE), re.DOTALL)
_TOOL_CALL_RE = re.compile(
    re.escape(_open("tool_call")) + r"\s*<function=(?P<name>[^>]+)>\s*(?P<body>.*?)"
    + re.escape(_close("function")) + r"\s*" + re.escape(_close("tool_call")),
    re.DOTALL,
)
_PARAM_RE = re.compile(
    r"<parameter=(?P<name>[^>]+)>\s*(?P<value>.*?)" + re.escape(_close("parameter")),
    re.DOTALL,
)


def split_reasoning(text: str) -> tuple[str, str]:
    """Return (reasoning, answer). Reasoning never stays inline in the answer."""
    thoughts = _THINK_RE.findall(text)
    reasoning = "\n".join(t.strip() for t in thoughts if t.strip())
    answer = _THINK_RE.sub("", text).strip()
    return reasoning, answer


def parse_tool_calls(text: str) -> list[dict]:
    """Qwen XML tool calls -> OpenAI function shape (stable ids downstream)."""
    calls = []
    for m in _TOOL_CALL_RE.finditer(text):
        args = {}
        for pm in _PARAM_RE.finditer(m.group("body")):
            args[pm.group("name").strip()] = pm.group("value").strip()
        calls.append({"name": m.group("name").strip(), "arguments": args})
    return calls


def strip_tool_calls(text: str) -> str:
    return _TOOL_CALL_RE.sub("", text).strip()


def choose_sampling(thinking: bool, overrides: dict | None) -> dict:
    base = dict(THINKING_SAMPLING if thinking else DEFAULT_SAMPLING)
    for k, v in (overrides or {}).items():
        if k in base and v is not None:
            base[k] = v
    if thinking and base["temperature"] <= 0:
        # Never greedy with thinking on (documented degradation risk).
        base["temperature"] = THINKING_SAMPLING["temperature"]
    return base


def discover_hardware() -> dict:
    """Inside Kaggle (brief §9.3). On a Mac without torch, reports no GPU —
    the runtime only ever runs this where torch exists."""
    try:
        import torch
    except ImportError:
        return {"gpu_available": False, "gpu_count": 0, "devices": [],
                "torch_version": None}
    devices = []
    for index in range(torch.cuda.device_count()):
        props = torch.cuda.get_device_properties(index)
        free, total = torch.cuda.mem_get_info(index)
        devices.append({
            "index": index, "name": props.name,
            "total_memory_bytes": total, "free_memory_bytes": free,
            "compute_capability": [props.major, props.minor],
        })
    return {"gpu_available": torch.cuda.is_available(),
            "gpu_count": len(devices), "devices": devices,
            "torch_version": torch.__version__}


def vram_preflight(hardware: dict, model_entry: dict, quantization: str) -> None:
    """Refuse to load when the live hardware can't satisfy the manifest entry."""
    from ..errors import KaggleError

    need_gb = model_entry.get("weightGB", {}).get(quantization)
    if need_gb is None:
        raise KaggleError("MODEL_UNSUPPORTED",
                          f"No {quantization} weight estimate for {model_entry['repoID']}.")
    # Headroom for KV cache + embeddings + buffers on top of weights.
    need_gb = need_gb * 1.5 + 2.0
    if hardware.get("gpu_count", 0) < model_entry.get("minGPUs", 1):
        raise KaggleError("INSUFFICIENT_MEMORY",
                          f"{model_entry['repoID']} needs {model_entry['minGPUs']} GPU(s); "
                          f"session has {hardware.get('gpu_count', 0)}.")
    free_gb = sum(d.get("free_memory_bytes", 0) for d in hardware.get("devices", [])) / 1e9
    if free_gb < need_gb:
        raise KaggleError("INSUFFICIENT_MEMORY",
                          f"{model_entry['repoID']} ({quantization}) needs ~{need_gb:.1f} GB free VRAM; "
                          f"session has {free_gb:.1f} GB. Pick a smaller or more quantized model.")


class InferenceRuntime:
    """Operation dispatcher. `loader` is injectable: the real Qwen3 loader in
    the notebook, a stub in tests (no torch on the Mac)."""

    def __init__(self, loader=None, hardware_fn=discover_hardware):
        self._loader = loader or self._default_loader
        self._hardware_fn = hardware_fn
        self.model = None
        self.tokenizer = None
        self.model_id = None
        self.quantization = None
        self.hardware = None
        self.initialized = False
        self.active_request_id = None
        self._cancelled = set()
        self.started_utc = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())

    # --- loading ---

    def _default_loader(self, repo_id: str, revision: str, quantization: str, hardware: dict):
        import torch
        from transformers import AutoModelForCausalLM, AutoTokenizer, BitsAndBytesConfig

        kwargs = dict(revision=revision, trust_remote_code=False, device_map="auto")
        if quantization == "4bit":
            kwargs["quantization_config"] = BitsAndBytesConfig(
                load_in_4bit=True, bnb_4bit_quant_type="nf4",
                bnb_4bit_use_double_quant=True, bnb_4bit_compute_dtype=torch.float16)
        elif quantization == "8bit":
            kwargs["quantization_config"] = BitsAndBytesConfig(load_in_8bit=True)
        else:
            kwargs["torch_dtype"] = torch.bfloat16
        tokenizer = AutoTokenizer.from_pretrained(repo_id, revision=revision,
                                                  trust_remote_code=False)
        model = AutoModelForCausalLM.from_pretrained(repo_id, **kwargs)
        model.eval()
        return model, tokenizer

    # --- dispatch ---

    def handle(self, request: dict) -> list[dict]:
        protocol.validate_envelope(request)
        op = request["operation"]
        rid = request["request_id"]
        payload = request.get("payload", {})
        stream = protocol.EventStream(rid)
        handler = getattr(self, f"_op_{op}", None)
        if handler is None:
            return [stream.event("operation.error",
                                 {"code": "FEATURE_UNSUPPORTED", "message": f"unknown op {op}"})]
        try:
            result = handler(payload, stream, rid)
            if isinstance(result, list):
                return result
            return [stream.event("operation.result", result or {})]
        except Exception as exc:  # noqa: BLE001 — surfaced as an error event
            code = getattr(exc, "code", "MODEL_LOAD_FAILED" if op == "load_model" else "INTERNAL_ERROR")
            return [stream.event("operation.error",
                                 {"code": code, "message": str(exc)})]

    # --- operations ---

    def _op_health(self, payload, stream, rid):
        return {"status": "ok", "protocol_version": protocol.PROTOCOL_VERSION,
                "model_loaded": self.model is not None, "model_id": self.model_id,
                "uptime_utc": self.started_utc}

    def _op_hardware(self, payload, stream, rid):
        self.hardware = self._hardware_fn()
        return self.hardware

    def _op_initialize(self, payload, stream, rid):
        deps = {}
        for name in ("torch", "transformers", "accelerate", "bitsandbytes", "safetensors"):
            try:
                mod = __import__(name)
                deps[name] = getattr(mod, "__version__", "present")
            except ImportError:
                deps[name] = None
        self.hardware = self._hardware_fn()
        self.initialized = True
        return {"dependencies": deps, "hardware": self.hardware,
                "session_limits": {"notebook_execution_cap_hours": 12}}

    def _op_load_model(self, payload, stream, rid):
        from ..errors import KaggleError

        repo_id = payload.get("model")
        entry = payload.get("manifest_entry") or {}
        revision = payload.get("revision") or entry.get("revision", "main")
        quantization = payload.get("quantization") or entry.get("defaultQuantization", "4bit")
        if not repo_id:
            raise KaggleError("MODEL_UNSUPPORTED", "load_model requires a model repo id.")
        self.hardware = self._hardware_fn()
        if entry:
            vram_preflight(self.hardware, entry, quantization)
        events = [stream.event("request.accepted", {"model": repo_id})]
        self.model, self.tokenizer = self._loader(repo_id, revision, quantization, self.hardware)
        self.model_id = repo_id
        self.quantization = quantization
        # Generation health check after load (brief §9.5).
        probe = self._generate_text([{"role": "user", "content": "ping"}],
                                    thinking=False, max_new_tokens=8, overrides=None)
        events.append(stream.event("operation.result",
                                   {"model": repo_id, "quantization": quantization,
                                    "health_check": bool(probe.strip())}))
        return events

    def _op_unload_model(self, payload, stream, rid):
        self.model = None
        self.tokenizer = None
        self.model_id = None
        self.quantization = None
        try:
            import torch
            torch.cuda.empty_cache()
        except ImportError:
            pass
        return {"model_loaded": False}

    def _op_generate(self, payload, stream, rid):
        from ..errors import KaggleError

        if self.model is None or self.tokenizer is None:
            raise KaggleError("MODEL_LOAD_FAILED", "No model loaded — load_model first.")
        messages = payload.get("messages") or []
        thinking = bool(payload.get("thinking", False))
        overrides = payload.get("parameters") or {}
        max_new_tokens = int(overrides.get("max_new_tokens", 2048))
        self.active_request_id = rid
        self._cancelled.discard(rid)
        events = [stream.event("request.accepted", {}),
                  stream.event("generation.started", {"thinking": thinking})]
        try:
            text = self._generate_text(messages, thinking, max_new_tokens, overrides,
                                       tools=payload.get("tools"))
            if rid in self._cancelled:
                events.append(stream.event("generation.cancelled", {}))
                return events
            reasoning, answer = split_reasoning(text)
            tool_calls = parse_tool_calls(answer)
            answer = strip_tool_calls(answer)
            if reasoning:
                events.append(stream.event("generation.reasoning.delta", {"text": reasoning}))
            if answer:
                events.append(stream.event("generation.text.delta", {"text": answer}))
            for i, tc in enumerate(tool_calls):
                tc_id = f"call_{rid}_{i}"
                events.append(stream.event("generation.tool_call.started",
                                           {"id": tc_id, "name": tc["name"]}))
                events.append(stream.event("generation.tool_call.completed",
                                           {"id": tc_id, "name": tc["name"],
                                            "arguments": tc["arguments"]}))
            usage = self._count(messages, answer, reasoning)
            events.append(stream.event("generation.completed",
                                       {"reasoning": reasoning, "text": answer,
                                        "tool_calls": tool_calls, "usage": usage}))
            return events
        finally:
            self.active_request_id = None

    def _op_count_tokens(self, payload, stream, rid):
        if self.tokenizer is None:
            from ..errors import KaggleError
            raise KaggleError("MODEL_LOAD_FAILED", "No tokenizer loaded.")
        messages = payload.get("messages") or []
        n = self._count(messages, "", "")["prompt_tokens"]
        return {"prompt_tokens": n}

    def _op_cancel(self, payload, stream, rid):
        target = payload.get("request_id") or self.active_request_id
        if target:
            self._cancelled.add(target)
        return {"cancelled": target}

    def _op_status(self, payload, stream, rid):
        return {"model_loaded": self.model is not None, "model_id": self.model_id,
                "quantization": self.quantization, "hardware": self.hardware,
                "active_request_id": self.active_request_id,
                "initialized": self.initialized}

    def _op_shutdown(self, payload, stream, rid):
        self._op_unload_model(payload, stream, rid)
        return {"shutdown": True}

    # --- generation helpers (stub-friendly) ---

    def _render_prompt(self, messages, thinking, tools=None) -> str:
        kwargs = {"tokenize": False, "add_generation_prompt": True,
                  "enable_thinking": thinking}
        if tools:
            kwargs["tools"] = tools
        return self.tokenizer.apply_chat_template(messages, **kwargs)

    def _generate_text(self, messages, thinking, max_new_tokens, overrides, tools=None) -> str:
        prompt = self._render_prompt(messages, thinking, tools)
        sampling = choose_sampling(thinking, overrides)
        return self.model.generate(prompt, max_new_tokens=max_new_tokens, **sampling)

    def _count(self, messages, answer, reasoning) -> dict:
        prompt_text = self.tokenizer.apply_chat_template(
            messages, tokenize=False, add_generation_prompt=True)
        enc = self.tokenizer(prompt_text, add_special_tokens=False)
        prompt_tokens = len(enc["input_ids"]) if isinstance(enc, dict) else len(enc)
        completion_tokens = len(self.tokenizer(answer + reasoning, add_special_tokens=False)["input_ids"]) \
            if isinstance(self.tokenizer(answer + reasoning, add_special_tokens=False), dict) else 0
        return {"prompt_tokens": prompt_tokens, "completion_tokens": completion_tokens,
                "total_tokens": prompt_tokens + completion_tokens}
