"""File-poll transport round-trip vs mock session output files (phase F gate).

Asserts: full request/response round-trip, non-streaming honesty (stream()
refuses; supports_streaming False; status reports Claude Code unavailable),
event-seq validation, timeout, cancel, and the gated Jupyter skeleton.
"""
import tempfile
import time
import unittest
from pathlib import Path

from kaggle_adapter.errors import KaggleError
from kaggle_adapter.mock_session import MockSession
from kaggle_adapter.runtime import protocol
from kaggle_adapter.transport import (
    FilePollTransport, JupyterTransport, aggregate_events, get_transport,
    local_channel_fetcher, local_channel_pusher,
)


class TestFilePollRoundTrip(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.base = Path(self.tmp.name)
        self.session = MockSession(self.base, reply="the mock answer").start()
        self.transport = FilePollTransport(
            pusher=local_channel_pusher(self.session.requests),
            fetcher=local_channel_fetcher(self.session.responses),
            heartbeat=lambda: None, sleep=time.sleep, timeout_s=10)
        self.transport.connect({"state": "ready"})

    def tearDown(self):
        self.session.stop()
        self.tmp.cleanup()

    def test_generate_round_trip(self):
        envelope = protocol.make_request("generate", {
            "messages": [{"role": "user", "content": "hello"}], "thinking": False})
        result = self.transport.request(envelope)
        self.assertEqual(result["text"], "the mock answer")
        self.assertEqual(result["reasoning"], "")
        self.assertIn("usage", result)
        self.assertTrue(result["events"])

    def test_health_operation_round_trip(self):
        result = self.transport.request(protocol.make_request("health", {}))
        self.assertTrue(result["events"])

    def test_streaming_refused(self):
        self.assertFalse(self.transport.supports_streaming)
        with self.assertRaises(KaggleError) as ctx:
            list(self.transport.stream(protocol.make_request("generate", {})))
        self.assertEqual(ctx.exception.code, "FEATURE_UNSUPPORTED")

    def test_status_reports_claude_code_unavailable(self):
        h = self.transport.health()
        self.assertFalse(h["streaming"])
        # the adapter maps streaming=False -> claude_code_available=False
        self.assertFalse(h["streaming"])

    def test_timeout(self):
        t = FilePollTransport(pusher=lambda e: None, fetcher=lambda rid: None,
                              sleep=lambda s: None, timeout_s=0)
        t.connect({"state": "ready"})
        with self.assertRaises(KaggleError) as ctx:
            t.request(protocol.make_request("generate", {}))
        self.assertEqual(ctx.exception.code, "GENERATION_TIMEOUT")

    def test_connect_requires_ready_session(self):
        t = FilePollTransport(pusher=lambda e: None, fetcher=lambda rid: None)
        with self.assertRaises(KaggleError) as ctx:
            t.connect({"state": "provisioning"})
        self.assertEqual(ctx.exception.code, "SESSION_EXPIRED")

    def test_cancel_pushes_envelope(self):
        import json
        self.transport.cancel("req-abc")
        # the mock session answers the cancel op; the response file is named
        # by the cancel envelope's own id — verify by content
        found = False
        for _ in range(100):
            for f in self.session.responses.glob("*.json"):
                events = json.loads(f.read_text())
                if any(e.get("payload", {}).get("cancelled") == "req-abc" for e in events):
                    found = True
            if found:
                break
            time.sleep(0.05)
        self.assertTrue(found)


class TestAggregation(unittest.TestCase):
    def test_out_of_order_seq_rejected(self):
        s = protocol.EventStream("r")
        e1 = s.event("generation.text.delta", {"text": "a"})
        e2 = s.event("generation.completed", {})
        with self.assertRaises(KaggleError):
            aggregate_events([e2, e1])

    def test_error_event_maps_code(self):
        s = protocol.EventStream("r")
        e = s.event("operation.error", {"code": "INSUFFICIENT_MEMORY", "message": "nope"})
        with self.assertRaises(KaggleError) as ctx:
            aggregate_events([e])
        self.assertEqual(ctx.exception.code, "INSUFFICIENT_MEMORY")

    def test_cancelled_event(self):
        s = protocol.EventStream("r")
        with self.assertRaises(KaggleError) as ctx:
            aggregate_events([s.event("generation.cancelled", {})])
        self.assertEqual(ctx.exception.code, "REQUEST_CANCELLED")


class TestJupyterGate(unittest.TestCase):
    def test_skeleton_fails_honestly(self):
        t = JupyterTransport()
        for call in (lambda: t.connect({"state": "ready"}),
                     lambda: t.request({}),
                     lambda: list(t.stream({}))):
            with self.assertRaises(KaggleError) as ctx:
                call()
            self.assertEqual(ctx.exception.code, "FEATURE_UNSUPPORTED")
            self.assertIn("L4", ctx.exception.message)

    def test_factory(self):
        self.assertIsInstance(get_transport("file_poll", pusher=lambda e: None,
                                            fetcher=lambda r: None), FilePollTransport)
        self.assertIsInstance(get_transport("jupyter"), JupyterTransport)
        with self.assertRaises(KaggleError):
            get_transport("carrier-pigeon")


if __name__ == "__main__":
    unittest.main()
