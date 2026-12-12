"""Simulated-clock quota tests (phase G gate).

Covers: session start/end/expire ledgering, rolling-7-day window, remaining,
80/95 % warnings, hard stop at cap, crash idempotency (no double-count),
per-request metrics, and identical numbers for CLI/GUI (same summary()).
"""
import tempfile
import unittest
from pathlib import Path

from kaggle_adapter.errors import KaggleError
from kaggle_adapter.paths import StatePaths
from kaggle_adapter.quota import QuotaTracker

H = 3600.0
T0 = 1_800_000_000.0  # fixed epoch for deterministic windows


class Clock:
    def __init__(self, t=T0):
        self.t = t

    def __call__(self):
        return self.t

    def advance(self, seconds):
        self.t += seconds


class QuotaTestBase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.paths = StatePaths(Path(self.tmp.name))
        self.paths.ensure()
        self.clock = Clock()
        self.q = QuotaTracker(self.paths, cap_hours=30, hard_stop=True, clock=self.clock)

    def tearDown(self):
        self.tmp.cleanup()

    def session(self, hours, sid=1, reason="cancelled"):
        self.q.record_session_start(sid)
        self.clock.advance(hours * H)
        self.q.record_session_end(sid, reason=reason)


class TestLedger(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.paths = StatePaths(Path(self.tmp.name))
        self.paths.ensure()
        self.clock = Clock()
        self.q = QuotaTracker(self.paths, clock=self.clock)

    def tearDown(self):
        self.tmp.cleanup()

    def test_start_end_records_gpu_seconds(self):
        self.q.record_session_start(7)
        self.clock.advance(2 * H)
        self.q.record_session_end(7, "cancelled")
        s = self.q.summary()
        self.assertAlmostEqual(s["used_hours"], 2.0, places=2)
        types = [e["type"] for e in self.q._ledger["events"]]
        self.assertEqual(types, ["session_start", "session_end"])

    def test_double_end_no_double_count(self):
        self.q.record_session_start(7)
        self.clock.advance(1 * H)
        self.q.record_session_end(7)
        self.q.record_session_end(7)          # crash replay
        self.q.record_session_end(7, "expired")
        self.assertAlmostEqual(self.q.summary()["used_hours"], 1.0, places=2)

    def test_double_start_idempotent(self):
        self.q.record_session_start(7)
        self.q.record_session_start(7)
        self.clock.advance(1 * H)
        self.q.record_session_end(7)
        self.assertAlmostEqual(self.q.summary()["used_hours"], 1.0, places=2)

    def test_open_session_counts_live(self):
        self.q.record_session_start(7)
        self.clock.advance(0.5 * H)
        self.assertAlmostEqual(self.q.summary()["used_hours"], 0.5, places=2)

    def test_expire_stale_after_12h_cap(self):
        self.q.record_session_start(7)
        self.clock.advance(13 * H)
        n = self.q.expire_stale_sessions()
        self.assertEqual(n, 1)
        s = self.q.summary()
        self.assertAlmostEqual(s["used_hours"], 13.0, places=2)
        self.assertEqual(s["sessions"][0]["reason"], "expired")
        # idempotent expiry
        self.assertEqual(self.q.expire_stale_sessions(), 0)

    def test_attach_session_id(self):
        self.q.record_session_start(None)
        self.q.attach_session_id(42)
        self.clock.advance(1 * H)
        self.q.record_session_end(42)
        self.assertAlmostEqual(self.q.summary()["used_hours"], 1.0, places=2)

    def test_request_metrics_no_contents(self):
        self.q.record_request("req-1", 100, 250, ttft_ms=900, tokens_per_s=31.5)
        ev = self.q._ledger["events"][-1]
        self.assertEqual(ev["type"], "request")
        self.assertEqual(ev["prompt_tokens"], 100)
        self.assertEqual(ev["completion_tokens"], 250)
        self.assertNotIn("messages", ev)
        self.assertNotIn("content", ev)
        self.assertEqual(self.q.summary()["last_request_tokens"], 250)

    def test_persistence_across_instances(self):
        self.q.record_session_start(7)
        self.clock.advance(1 * H)
        self.q.record_session_end(7)
        q2 = QuotaTracker(self.paths, clock=self.clock)
        self.assertAlmostEqual(q2.summary()["used_hours"], 1.0, places=2)


class TestWindowAndCap(QuotaTestBase):
    def test_rolling_window_drops_old_usage(self):
        self.session(10, sid=1)
        self.clock.advance(8 * 24 * H)  # beyond 7 days
        s = self.q.summary()
        self.assertAlmostEqual(s["used_hours"], 0.0, places=2)
        self.assertAlmostEqual(s["remaining_hours"], 30.0, places=2)

    def test_usage_inside_window_counts(self):
        self.session(10, sid=1)
        self.clock.advance(2 * 24 * H)
        self.assertAlmostEqual(self.q.summary()["used_hours"], 10.0, places=2)

    def test_warnings_80_95(self):
        self.session(24, sid=1)  # 80% of 30
        self.assertEqual(self.q.summary()["warnings"], [80])
        self.clock.advance(1)
        self.session(4.5, sid=2)  # 95%
        self.assertEqual(self.q.summary()["warnings"], [80, 95])

    def test_hard_stop_at_cap(self):
        self.session(30, sid=1)
        s = self.q.summary()
        self.assertTrue(s["exhausted"])
        with self.assertRaises(KaggleError) as ctx:
            self.q.assert_can_provision()
        self.assertEqual(ctx.exception.code, "QUOTA_EXHAUSTED")

    def test_hard_stop_off_allows(self):
        q = QuotaTracker(self.paths, cap_hours=30, hard_stop=False, clock=self.clock)
        q.record_session_start(1)
        self.clock.advance(31 * H)
        q.record_session_end(1)
        q.assert_can_provision()  # must not raise
        self.assertTrue(q.summary()["exhausted"])

    def test_window_frees_up(self):
        self.session(30, sid=1)
        with self.assertRaises(KaggleError):
            self.q.assert_can_provision()
        self.clock.advance(8 * 24 * H)
        self.q.assert_can_provision()  # old usage rolled out

    def test_projection_linear(self):
        self.session(6, sid=1)          # 6 h used
        self.clock.advance(6 * H)       # 12 h since session start
        s = self.q.summary()
        # rate 6h/12h = 0.5 -> 168 h window projects 84 h
        self.assertAlmostEqual(s["projected_window_hours"], 84.0, delta=1.0)

    def test_status_text_has_numbers(self):
        self.session(7.2, sid=1)
        self.q.record_request("r", 10, 1204)
        text = self.q.format_status()
        self.assertIn("7.2 h / 30 h", text)
        self.assertIn("22.8 h left", text)
        self.assertIn("1204 completion tokens", text)
        self.assertIn("kaggle.com/settings", text)


if __name__ == "__main__":
    unittest.main()
