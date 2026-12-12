"""OpenAI-compat + tool-conversion tests (phase J gate, mock transport)."""
import json
import unittest

from kaggle_adapter.errors import KaggleError
from kaggle_adapter.openai_compat import (
    anthropic_tools_to_openai, openai_tool_calls_to_anthropic, make_chat_handler,
)
from kaggle_adapter.runtime import protocol


class FakeHandler:
    def __init__(self):
        self.sent = []

    def _send(self, status, body):
        self.sent.append((status, body))


class FakeTransport:
    mode = "file_poll"
    supports_streaming = False

    def __init__(self, result):
        self.result = result
        self.requests = []

    def request(self, envelope):
        self.requests.append(envelope)
        return self.result


class FakeSession:
    ready = True

    def snapshot(self):
        return {"state": "ready"}


class FakeContext:
    def __init__(self, result):
        self.transport = FakeTransport(result)
        self.session = FakeSession()
        self.quota = None
        self.manifest = {"models": [{"repoID": "Qwen/Qwen3-8B"}]}
        self.default_model = "Qwen/Qwen3-8B"


RESULT = {"text": "The answer is 42.", "reasoning": "six times seven",
          "tool_calls": [], "usage": {"prompt_tokens": 10, "completion_tokens": 6,
                                      "total_tokens": 16}}


class TestConversion(unittest.TestCase):
    def test_anthropic_tools_to_openai(self):
        tools = [{"name": "get_weather", "description": "weather",
                  "input_schema": {"type": "object", "properties": {"city": {"type": "string"}}}}]
        out = anthropic_tools_to_openai(tools)
        self.assertEqual(out[0]["type"], "function")
        self.assertEqual(out[0]["function"]["name"], "get_weather")
        self.assertEqual(out[0]["function"]["parameters"]["properties"]["city"]["type"], "string")

    def test_openai_tools_passthrough(self):
        tools = [{"type": "function", "function": {"name": "f", "parameters": {}}}]
        self.assertEqual(anthropic_tools_to_openai(tools), tools)

    def test_openai_tool_calls_to_anthropic(self):
        calls = [{"id": "call_1", "type": "function",
                  "function": {"name": "get_weather", "arguments": '{"city": "Paris"}'}}]
        blocks = openai_tool_calls_to_anthropic(calls)
        self.assertEqual(blocks[0]["type"], "tool_use")
        self.assertEqual(blocks[0]["id"], "call_1")
        self.assertEqual(blocks[0]["input"], {"city": "Paris"})

    def test_string_args_parsed(self):
        calls = [{"function": {"name": "f", "arguments": '{"a": 1}'}}]
        self.assertEqual(openai_tool_calls_to_anthropic(calls)[0]["input"], {"a": 1})


class TestChatHandler(unittest.TestCase):
    def handle(self, body, result=None):
        ctx = FakeContext(result or RESULT)
        h = FakeHandler()
        make_chat_handler(ctx)(h, body)
        return h.sent[0], ctx

    def test_reasoning_separate_field(self):
        (status, resp), _ = self.handle({"model": "default_model",
                                       "messages": [{"role": "user", "content": "q"}],
                                       "enable_thinking": True})
        self.assertEqual(status, 200)
        msg = resp["choices"][0]["message"]
        self.assertEqual(msg["content"], "The answer is 42.")
        self.assertEqual(msg["reasoning"], "six times seven")
        self.assertEqual(msg["reasoning_content"], "six times seven")
        self.assertEqual(resp["usage"]["total_tokens"], 16)

    def test_default_model_alias(self):
        (_, resp), ctx = self.handle({"model": "default_model", "messages": []})
        self.assertEqual(resp["model"], "Qwen/Qwen3-8B")
        self.assertEqual(ctx.transport.requests[0]["payload"]["model"], "Qwen/Qwen3-8B")

    def test_unsupported_model(self):
        ctx = FakeContext(RESULT)
        h = FakeHandler()
        with self.assertRaises(KaggleError) as ec:
            make_chat_handler(ctx)(h, {"model": "Qwen/Qwen4-35B-A3B", "messages": []})
        self.assertEqual(ec.exception.code, "MODEL_UNSUPPORTED")

    def test_stream_refused_on_batch(self):
        ctx = FakeContext(RESULT)
        h = FakeHandler()
        with self.assertRaises(KaggleError) as ec:
            make_chat_handler(ctx)(h, {"model": "default_model", "messages": [], "stream": True})
        self.assertEqual(ec.exception.code, "FEATURE_UNSUPPORTED")

    def test_tool_calls_round_trip(self):
        result = dict(RESULT, tool_calls=[{"id": "call_x", "name": "get_weather",
                                           "arguments": {"city": "Paris"}}])
        (status, resp), _ = self.handle({"model": "default_model", "messages": [],
                                         "tools": [{"name": "get_weather", "input_schema": {}}]},
                                        result=result)
        self.assertEqual(resp["choices"][0]["finish_reason"], "tool_calls")
        tc = resp["choices"][0]["message"]["tool_calls"][0]
        self.assertEqual(tc["function"]["name"], "get_weather")
        self.assertEqual(json.loads(tc["function"]["arguments"]), {"city": "Paris"})

    def test_thinking_flag_forwarded(self):
        (_, _), ctx = self.handle({"model": "default_model", "messages": [],
                                   "enable_thinking": True})
        self.assertTrue(ctx.transport.requests[0]["payload"]["thinking"])

    def test_content_parts_flattened(self):
        (_, _), ctx = self.handle({"model": "default_model", "messages": [
            {"role": "user", "content": [{"type": "text", "text": "a"}, {"type": "text", "text": "b"}]}]})
        self.assertEqual(ctx.transport.requests[0]["payload"]["messages"][0]["content"], "ab")


if __name__ == "__main__":
    unittest.main()
