"""Remote-runtime tests with a stub model/tokenizer (phase E gate).

No torch on the Mac: the loader and hardware are injected. Verifies the
reasoning contract (brief 9.4), tool-call parsing, envelopes/seq, sampling
parity, VRAM preflight, and every operation's event shape.
"""
import unittest

from kaggle_adapter.runtime import protocol
from kaggle_adapter.runtime.inference import (
    InferenceRuntime, choose_sampling, parse_tool_calls, split_reasoning,
    strip_tool_calls, vram_preflight,
)
from kaggle_adapter.errors import KaggleError

THINK_OPEN = '<think>'
THINK_CLOSE = '</think>'
TC_OPEN = '<tool_call>'
TC_CLOSE = '</tool_call>'
FN_CLOSE = '</function>'
PARAM_OPEN = '<parameter='
PARAM_CLOSE = '</parameter>'
FO = "<" + "function="

ENTRY = {"repoID": "Qwen/Qwen3-8B", "minGPUs": 1, "minVRAMGB": 6,
         "defaultQuantization": "4bit", "weightGB": {"4bit": 4.0},
         "revision": "b968826d9c46dd6066d109eabc6255188de91218"}

HARDWARE_OK = {"gpu_available": True, "gpu_count": 2, "torch_version": "2.6.0",
               "devices": [{"index": i, "name": "Tesla T4", "free_memory_bytes": 15e9,
                            "total_memory_bytes": 16e9, "compute_capability": [7, 5]}
                           for i in range(2)]}


class StubTokenizer:
    def apply_chat_template(self, messages, tokenize=False, add_generation_prompt=True,
                            enable_thinking=None, tools=None):
        rendered = "\n".join(f"{m['role']}: {m['content']}" for m in messages)
        if enable_thinking is not None:
            rendered += f"\n[enable_thinking={enable_thinking}]"
        if tools:
            rendered += f"\n[tools={len(tools)}]"
        return rendered

    def __call__(self, text, add_special_tokens=False):
        return {"input_ids": text.split()}


class StubModel:
    def __init__(self, reply):
        self.reply = reply
        self.calls = []

    def generate(self, prompt, max_new_tokens=None, **sampling):
        self.calls.append({"prompt": prompt, "max_new_tokens": max_new_tokens,
                           "sampling": sampling})
        return self.reply


def req(op, payload=None, rid="req-test"):
    return protocol.make_request(op, payload or {}, request_id=rid)


def tool_text(name, param, value):
    return (TC_OPEN + "\n" + FO + name + ">\n" + PARAM_OPEN + param + ">\n"
            + value + "\n" + PARAM_CLOSE + "\n" + FN_CLOSE + "\n" + TC_CLOSE)


class TestParsing(unittest.TestCase):
    def test_split_reasoning(self):
        text = THINK_OPEN + "step one\nstep two" + THINK_CLOSE + "\nThe answer is 42."
        reasoning, answer = split_reasoning(text)
        self.assertEqual(reasoning, "step one\nstep two")
        self.assertEqual(answer, "The answer is 42.")

    def test_split_no_thinking(self):
        reasoning, answer = split_reasoning("plain answer")
        self.assertEqual(reasoning, "")
        self.assertEqual(answer, "plain answer")

    def test_parse_tool_calls(self):
        text = "Sure. " + tool_text("get_weather", "city", "Paris")
        calls = parse_tool_calls(text)
        self.assertEqual(calls, [{"name": "get_weather", "arguments": {"city": "Paris"}}])
        self.assertEqual(strip_tool_calls(text), "Sure.")

    def test_sampling_parity(self):
        self.assertEqual(choose_sampling(False, None),
                         {"temperature": 0.2, "top_p": 0.8, "top_k": 20})
        self.assertEqual(choose_sampling(True, None),
                         {"temperature": 0.6, "top_p": 0.95, "top_k": 20})
        self.assertEqual(choose_sampling(False, {"temperature": 0.9})["temperature"], 0.9)
        # never greedy with thinking on
        self.assertGreater(choose_sampling(True, {"temperature": 0.0})["temperature"], 0)


class TestPreflight(unittest.TestCase):
    def test_ok(self):
        vram_preflight(HARDWARE_OK, ENTRY, "4bit")

    def test_insufficient_vram(self):
        hw = {"gpu_count": 2, "devices": [{"free_memory_bytes": 2e9}, {"free_memory_bytes": 2e9}]}
        with self.assertRaises(KaggleError) as ctx:
            vram_preflight(hw, ENTRY, "4bit")
        self.assertEqual(ctx.exception.code, "INSUFFICIENT_MEMORY")

    def test_insufficient_gpus(self):
        hw = {"gpu_count": 1, "devices": [{"free_memory_bytes": 30e9}]}
        entry = dict(ENTRY, minGPUs=2)
        with self.assertRaises(KaggleError) as ctx:
            vram_preflight(hw, entry, "4bit")
        self.assertEqual(ctx.exception.code, "INSUFFICIENT_MEMORY")


class TestRuntimeOps(unittest.TestCase):
    def make(self, reply="hello"):
        model = StubModel(reply)
        rt = InferenceRuntime(loader=lambda *a: (model, StubTokenizer()),
                              hardware_fn=lambda: HARDWARE_OK)
        return rt, model

    def test_envelope_seq_monotonic(self):
        rt, _ = self.make()
        events = rt.handle(req("generate", {"messages": [{"role": "user", "content": "hi"}]}))
        seqs = [e["seq"] for e in events]
        self.assertEqual(seqs, sorted(seqs))
        self.assertEqual(len(seqs), len(set(seqs)))
        for e in events:
            protocol.validate_envelope(e)
            self.assertEqual(e["request_id"], "req-test")

    def test_generate_thinking_split(self):
        reply = THINK_OPEN + "reasoning here" + THINK_CLOSE + "\nFinal answer."
        rt, model = self.make(reply)
        rt.handle(req("load_model", {"model": "Qwen/Qwen3-8B", "manifest_entry": ENTRY}))
        events = rt.handle(req("generate", {"messages": [{"role": "user", "content": "q"}],
                                            "thinking": True}))
        completed = [e for e in events if e["event"] == "generation.completed"][0]
        self.assertEqual(completed["payload"]["reasoning"], "reasoning here")
        self.assertEqual(completed["payload"]["text"], "Final answer.")
        self.assertIn("[enable_thinking=True]", model.calls[-1]["prompt"])
        self.assertEqual(model.calls[-1]["sampling"]["temperature"], 0.6)

    def test_generate_tool_calls(self):
        reply = "Checking. " + tool_text("get_weather", "city", "Paris")
        rt, _ = self.make(reply)
        rt.handle(req("load_model", {"model": "Qwen/Qwen3-8B", "manifest_entry": ENTRY}))
        events = rt.handle(req("generate", {"messages": [{"role": "user", "content": "weather?"}],
                                            "tools": [{"type": "function"}]}))
        kinds = [e["event"] for e in events]
        self.assertIn("generation.tool_call.started", kinds)
        self.assertIn("generation.tool_call.completed", kinds)
        completed = [e for e in events if e["event"] == "generation.completed"][0]
        self.assertEqual(completed["payload"]["tool_calls"],
                         [{"name": "get_weather", "arguments": {"city": "Paris"}}])
        self.assertEqual(completed["payload"]["text"], "Checking.")

    def test_generate_without_model_errors(self):
        rt, _ = self.make()
        events = rt.handle(req("generate", {"messages": []}))
        self.assertEqual(events[-1]["event"], "operation.error")
        self.assertEqual(events[-1]["payload"]["code"], "MODEL_LOAD_FAILED")

    def test_load_preflight_rejection(self):
        rt, _ = self.make()
        rt._hardware_fn = lambda: {"gpu_count": 1, "devices": [{"free_memory_bytes": 1e9}]}
        events = rt.handle(req("load_model", {"model": "Qwen/Qwen3-8B", "manifest_entry": ENTRY}))
        self.assertEqual(events[-1]["event"], "operation.error")
        self.assertEqual(events[-1]["payload"]["code"], "INSUFFICIENT_MEMORY")

    def test_count_status_cancel_shutdown_health_hardware(self):
        rt, _ = self.make()
        rt.handle(req("load_model", {"model": "Qwen/Qwen3-8B", "manifest_entry": ENTRY}))
        n = rt.handle(req("count_tokens", {"messages": [{"role": "user", "content": "a b c"}]}))
        self.assertGreater(n[-1]["payload"]["prompt_tokens"], 0)
        st = rt.handle(req("status"))[-1]["payload"]
        self.assertTrue(st["model_loaded"])
        self.assertEqual(st["model_id"], "Qwen/Qwen3-8B")
        rt.handle(req("cancel", {"request_id": "req-x"}))
        self.assertIn("req-x", rt._cancelled)
        hw = rt.handle(req("hardware"))[-1]["payload"]
        self.assertEqual(hw["gpu_count"], 2)
        h = rt.handle(req("health"))[-1]["payload"]
        self.assertEqual(h["status"], "ok")
        sd = rt.handle(req("shutdown"))[-1]["payload"]
        self.assertTrue(sd["shutdown"])
        self.assertFalse(rt.model_id)

    def test_unknown_operation(self):
        rt, _ = self.make()
        with self.assertRaises(ValueError):
            rt.handle(req("bogus_op"))


if __name__ == "__main__":
    unittest.main()
