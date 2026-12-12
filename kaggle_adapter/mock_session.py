"""In-process mock Kaggle session for verification without live credentials.

A background thread watches the local request directory, runs the envelopes
through the real InferenceRuntime (with a stub model), and writes response
events to the response directory — exactly the file-poll contract. Used by the
test suite and by explicit mock mode (config transport.mock / KAGGLE_MOCK=1),
never silently: /kaggle/status reports mock=true.
"""
from __future__ import annotations

import json
import threading
import time
from pathlib import Path

from .runtime import protocol
from .runtime.inference import InferenceRuntime


class MockSession:
    def __init__(self, base_dir: Path, runtime: InferenceRuntime | None = None,
                 reply: str = "mock reply"):
        self.base = Path(base_dir)
        self.requests = self.base / "requests"
        self.responses = self.base / "responses"
        self.requests.mkdir(parents=True, exist_ok=True)
        self.responses.mkdir(parents=True, exist_ok=True)
        self.runtime = runtime or self._default_runtime(reply)
        self._stop = threading.Event()
        self._thread = None

    @staticmethod
    def _default_runtime(reply: str) -> InferenceRuntime:
        class _Tok:
            def apply_chat_template(self, messages, tokenize=False,
                                    add_generation_prompt=True, enable_thinking=None,
                                    tools=None):
                return "\n".join(f"{m['role']}: {m['content']}" for m in messages)

            def __call__(self, text, add_special_tokens=False):
                return {"input_ids": text.split()}

        class _Model:
            def generate(self, prompt, max_new_tokens=None, **sampling):
                return reply

        hw = {"gpu_available": True, "gpu_count": 2, "torch_version": "stub",
              "devices": [{"index": i, "name": "Mock T4", "free_memory_bytes": 15e9,
                           "total_memory_bytes": 16e9, "compute_capability": [7, 5]}
                          for i in range(2)]}
        rt = InferenceRuntime(loader=lambda *a: (_Model(), _Tok()),
                              hardware_fn=lambda: hw)
        rt.handle(protocol.make_request("load_model", {
            "model": "Qwen/Qwen3-8B",
            "manifest_entry": {"repoID": "Qwen/Qwen3-8B", "minGPUs": 1,
                               "weightGB": {"4bit": 4.0}, "defaultQuantization": "4bit"},
        }))
        return rt

    def start(self) -> "MockSession":
        self._thread = threading.Thread(target=self._loop, daemon=True)
        self._thread.start()
        return self

    def _loop(self) -> None:
        while not self._stop.is_set():
            for f in sorted(self.requests.glob("*.json")):
                try:
                    envelope = json.loads(f.read_text())
                    events = self.runtime.handle(envelope)
                except Exception as exc:  # noqa: BLE001
                    events = [protocol.EventStream("unknown").event(
                        "operation.error", {"code": "INTERNAL_ERROR", "message": str(exc)})]
                rid = envelope.get("request_id", "unknown")
                (self.responses / f"{rid}.json").write_text(json.dumps(events))
                f.unlink()
            (self.base / "heartbeat.json").write_text(
                json.dumps({"ts": time.time(), "model": self.runtime.model_id, "mock": True}))
            self._stop.wait(0.05)

    def stop(self) -> None:
        self._stop.set()
        if self._thread:
            self._thread.join(timeout=2)
