"""Table-driven MCP client tests against recorded/mock responses (phase D gate).

Run: PYTHONPATH=<repo> python3 -m unittest discover -s tests/kaggle -v
No live credentials, no network.
"""
import json
import unittest

from kaggle_adapter.errors import KaggleError
from kaggle_adapter.mcp import McpClient, poll_until_running


def rpc_result(result):
    return 200, {"content-type": "application/json"}, json.dumps(
        {"jsonrpc": "2.0", "id": "1", "result": result})


def sse_result(result):
    body = "event: message\ndata: " + json.dumps(
        {"jsonrpc": "2.0", "id": "1", "result": result}) + "\n\n"
    return 200, {"content-type": "text/event-stream"}, body


class FakePost:
    def __init__(self, responses):
        self.responses = list(responses)
        self.requests = []

    def __call__(self, url, headers, payload):
        self.requests.append((url, headers, payload))
        return self.responses.pop(0)


class TestMcpParsing(unittest.TestCase):
    def test_json_and_sse_bodies(self):
        for maker in (rpc_result, sse_result):
            post = FakePost([maker({"content": [{"type": "text", "text": '{"state": "RUNNING"}'}]})])
            c = McpClient("KGATtesttoken123456", post=post, sleep=lambda s: None)
            out = c.call_tool("get_notebook_session_status", {})
            self.assertEqual(out, {"state": "RUNNING"})

    def test_structured_content_wins(self):
        post = FakePost([rpc_result({"structuredContent": {"a": 1},
                                     "content": [{"type": "text", "text": "ignored"}]})])
        c = McpClient("KGATtesttoken123456", post=post, sleep=lambda s: None)
        self.assertEqual(c.call_tool("x", {}), {"a": 1})

    def test_bearer_header_and_session_id(self):
        post = FakePost([
            (200, {"mcp-session-id": "sid-9", "content-type": "application/json"},
             json.dumps({"jsonrpc": "2.0", "id": "1", "result": {}})),
            rpc_result({}),
        ])
        c = McpClient("KGATtesttoken123456", post=post, sleep=lambda s: None)
        c.initialize()
        c.call_tool("t", {})
        self.assertEqual(post.requests[0][1]["Authorization"], "Bearer KGATtesttoken123456")
        self.assertEqual(post.requests[1][1]["Mcp-Session-Id"], "sid-9")


class TestMcpErrors(unittest.TestCase):
    def _client(self, responses):
        return McpClient("KGATtesttoken123456", post=FakePost(responses), sleep=lambda s: None)

    def test_401_maps_auth_expired(self):
        c = self._client([(401, {}, "unauthorized")])
        with self.assertRaises(KaggleError) as ctx:
            c.call_tool("t", {})
        self.assertEqual(ctx.exception.code, "AUTH_EXPIRED")

    def test_403_maps_usage_not_authorized(self):
        c = self._client([(403, {}, "forbidden")])
        with self.assertRaises(KaggleError) as ctx:
            c.call_tool("t", {})
        self.assertEqual(ctx.exception.code, "USAGE_NOT_AUTHORIZED")

    def test_429_backoff_then_success(self):
        sleeps = []
        post = FakePost([(429, {"retry-after": "1"}, "slow down"), rpc_result({"ok": True})])
        c = McpClient("KGATtesttoken123456", post=post, sleep=sleeps.append)
        self.assertEqual(c.call_tool("t", {}), {"ok": True})
        self.assertEqual(sleeps, [1.0])

    def test_429_persistent_connection_failed(self):
        c = self._client([(429, {}, "slow down")] * 4)
        with self.assertRaises(KaggleError) as ctx:
            c.call_tool("t", {})
        self.assertEqual(ctx.exception.code, "CONNECTION_FAILED")

    def test_5xx_retries_then_connection_failed(self):
        sleeps = []
        post = FakePost([(503, {}, "down"), (503, {}, "down"), rpc_result({"ok": 1})])
        c = McpClient("KGATtesttoken123456", post=post, sleep=sleeps.append)
        self.assertEqual(c.call_tool("t", {}), {"ok": 1})
        self.assertEqual(sleeps, [2.0, 4.0])

    def test_mcp_error_object(self):
        body = json.dumps({"jsonrpc": "2.0", "id": "1",
                           "error": {"code": -32000, "message": "boom"}})
        c = self._client([(200, {"content-type": "application/json"}, body)])
        with self.assertRaises(KaggleError) as ctx:
            c.call_tool("t", {})
        self.assertIn("boom", ctx.exception.message)

    def test_transport_exception_bounded(self):
        def broken(url, headers, payload):
            raise OSError("network down")
        c = McpClient("KGATtesttoken123456", post=broken, sleep=lambda s: None)
        with self.assertRaises(KaggleError) as ctx:
            c.call_tool("t", {})
        self.assertEqual(ctx.exception.code, "CONNECTION_FAILED")


class TestPolling(unittest.TestCase):
    class StubClient:
        def __init__(self, states):
            self.states = list(states)
            self.i = 0

        def get_notebook_session_status(self, u, k):
            s = self.states[min(self.i, len(self.states) - 1)]
            self.i += 1
            return {"state": s}

    def test_queued_to_running(self):
        sleeps = []
        out = poll_until_running(self.StubClient(["QUEUED", "QUEUED", "RUNNING"]),
                                 "u", "k", sleep=sleeps.append)
        self.assertEqual(out["state"], "RUNNING")
        self.assertEqual(sleeps, [2.0, 4.0])

    def test_error_state_fails(self):
        with self.assertRaises(KaggleError) as ctx:
            poll_until_running(self.StubClient(["QUEUED", "ERROR"]), "u", "k",
                               sleep=lambda s: None)
        self.assertEqual(ctx.exception.code, "CONNECTION_FAILED")

    def test_timeout(self):
        with self.assertRaises(KaggleError) as ctx:
            poll_until_running(self.StubClient(["QUEUED"]), "u", "k",
                               timeout_s=5, sleep=lambda s: None)
        self.assertEqual(ctx.exception.code, "GENERATION_TIMEOUT")


if __name__ == "__main__":
    unittest.main()
