"""GPU usage & quota tracking (brief §11) — a first-class local ledger.

Kaggle exposes no machine-readable quota endpoint, so this is an honest local
ledger of observed usage: session_start/session_end wall-clock GPU seconds +
per-request token metrics (never prompt contents). Rolling 7-day UTC window,
configurable cap (default 30 h), warnings at 80 % / 95 %, hard stop default ON
(refuses create_notebook_session at the cap). Crash-idempotent: ending a
session twice never double-counts; open sessions left by a crash are expired
on recovery so abandoned time is still counted.
"""
from __future__ import annotations

import json
import os
import time
from pathlib import Path

from .errors import KaggleError

WINDOW_DAYS = 7
DEFAULT_CAP_HOURS = 30.0
WARN_THRESHOLDS = (0.80, 0.95)
SESSION_CAP_HOURS = 12.0  # documented Kaggle notebook execution cap


def _utcnow() -> float:
    return time.time()


def _iso(ts: float) -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(ts))


class QuotaTracker:
    def __init__(self, paths, cap_hours: float = DEFAULT_CAP_HOURS,
                 hard_stop: bool = True, clock=_utcnow, window_days: int = WINDOW_DAYS):
        self.paths = paths
        self.cap_hours = float(cap_hours)
        self.hard_stop = bool(hard_stop)
        self._clock = clock
        self.window_s = window_days * 86400.0
        self._ledger = {"events": [], "sessions": {}}
        self._load()

    # --- persistence (atomic, crash-safe) ---

    def _load(self) -> None:
        try:
            data = json.loads(self.paths.usage_json.read_text())
            if isinstance(data.get("events"), list) and isinstance(data.get("sessions"), dict):
                self._ledger = data
        except (OSError, json.JSONDecodeError):
            pass

    def _save(self) -> None:
        self.paths.state.mkdir(parents=True, exist_ok=True)
        tmp = self.paths.usage_json.with_suffix(".tmp")
        tmp.write_text(json.dumps(self._ledger, indent=1) + "\n")
        os.replace(tmp, self.paths.usage_json)

    def _event(self, etype: str, **fields) -> None:
        self._ledger["events"].append(
            {"type": etype, "ts_utc": _iso(self._clock()), **fields})
        self._save()

    # --- session lifecycle ---

    def record_session_start(self, kernel_session_id) -> None:
        key = str(kernel_session_id) if kernel_session_id is not None else "pending"
        if key in self._ledger["sessions"]:
            return  # idempotent
        self._ledger["sessions"][key] = {"start_ts": self._clock(), "end_ts": None,
                                         "reason": None, "kernel_session_id": kernel_session_id}
        self._event("session_start", kernel_session_id=kernel_session_id)

    def attach_session_id(self, kernel_session_id) -> None:
        pending = self._ledger["sessions"].get("pending")
        if pending is not None:
            del self._ledger["sessions"]["pending"]
            pending["kernel_session_id"] = kernel_session_id
            self._ledger["sessions"][str(kernel_session_id)] = pending
            self._save()

    def record_session_end(self, kernel_session_id, reason: str = "cancelled") -> None:
        key = str(kernel_session_id) if kernel_session_id is not None else "pending"
        sess = self._ledger["sessions"].get(key)
        if sess is None or sess.get("end_ts") is not None:
            return  # idempotent: never double-count
        now = self._clock()
        gpu_seconds = max(0.0, now - sess["start_ts"])
        sess["end_ts"] = now
        sess["reason"] = reason
        self._event("session_end", kernel_session_id=kernel_session_id,
                    gpu_seconds=round(gpu_seconds, 3), reason=reason)

    def expire_stale_sessions(self) -> int:
        """Crash recovery + the documented 12 h execution cap: any session left
        open past the cap (or flagged expired by the adapter) is ended so its
        time is counted exactly once."""
        now = self._clock()
        expired = 0
        for key, sess in list(self._ledger["sessions"].items()):
            if sess.get("end_ts") is not None:
                continue
            if now - sess["start_ts"] >= SESSION_CAP_HOURS * 3600:
                self.record_session_end(sess.get("kernel_session_id"), reason="expired")
                expired += 1
        return expired

    # --- per-request metrics (no prompt contents, brief §11.1/§17) ---

    def record_request(self, request_id: str, prompt_tokens: int, completion_tokens: int,
                       ttft_ms: float | None = None, tokens_per_s: float | None = None) -> None:
        self._event("request", request_id=request_id,
                    prompt_tokens=int(prompt_tokens), completion_tokens=int(completion_tokens),
                    metrics={"ttft_ms": ttft_ms, "tokens_per_s": tokens_per_s})

    # --- window math ---

    def _window_start(self, now: float) -> float:
        return now - self.window_s

    def used_seconds(self, now: float | None = None) -> float:
        now = now if now is not None else self._clock()
        wstart = self._window_start(now)
        total = 0.0
        for sess in self._ledger["sessions"].values():
            start = sess["start_ts"]
            end = sess.get("end_ts")
            if end is None:
                # live session: count elapsed time inside the window
                seg_start = max(start, wstart)
                if now > seg_start:
                    total += now - seg_start
            else:
                # ended session: attribute its gpu_seconds at end time if in window
                if end >= wstart:
                    total += max(0.0, end - max(start, wstart))
        return total

    def summary(self, now: float | None = None) -> dict:
        now = now if now is not None else self._clock()
        self.expire_stale_sessions()
        wstart = self._window_start(now)
        used_s = self.used_seconds(now)
        used_h = used_s / 3600.0
        remaining_h = max(0.0, self.cap_hours - used_h)
        percent = (used_h / self.cap_hours * 100.0) if self.cap_hours > 0 else 0.0
        warnings = [int(t * 100) for t in WARN_THRESHOLDS if percent >= t * 100]
        # simple linear projection: usage rate since the first session in the
        # window, extended to the full rolling window
        starts_in_window = [s["start_ts"] for s in self._ledger["sessions"].values()
                            if s["start_ts"] >= wstart]
        if starts_in_window and used_h > 0:
            elapsed_h = max(1e-6, (now - max(wstart, min(starts_in_window))) / 3600.0)
            projected_h = (used_h / elapsed_h) * (self.window_s / 3600.0)
        else:
            projected_h = 0.0
        sessions = []
        for key, sess in self._ledger["sessions"].items():
            end = sess.get("end_ts")
            dur = ((end or now) - sess["start_ts"]) / 60.0
            sessions.append({"kernel_session_id": sess.get("kernel_session_id"),
                             "state": "ended" if end else "open",
                             "minutes": round(dur, 1), "reason": sess.get("reason")})
        last_request = next((e for e in reversed(self._ledger["events"])
                             if e["type"] == "request"), None)
        return {
            "cap_hours": self.cap_hours,
            "hard_stop": self.hard_stop,
            "window_days": self.window_s / 86400.0,
            "used_hours": round(used_h, 3),
            "remaining_hours": round(remaining_h, 3),
            "percent_used": round(percent, 1),
            "warnings": warnings,
            "exhausted": used_h >= self.cap_hours,
            "projected_window_hours": round(projected_h, 2),
            "sessions": sessions,
            "last_session_minutes": sessions[-1]["minutes"] if sessions else None,
            "last_request_tokens": (last_request or {}).get("completion_tokens"),
            "as_of_utc": _iso(now),
        }

    def assert_can_provision(self) -> None:
        if self.hard_stop and self.summary()["exhausted"]:
            raise KaggleError("QUOTA_EXHAUSTED",
                              f"Weekly GPU cap reached ({self.cap_hours:g} h). Provisioning is "
                              "blocked until the rolling window frees up — see ./kaggle.sh status.")

    def format_status(self) -> str:
        s = self.summary()
        lines = [
            f"GPU this week: {s['used_hours']:.1f} h / {s['cap_hours']:g} h "
            f"· ~{s['remaining_hours']:.1f} h left · {s['percent_used']:.0f}% used",
        ]
        if s["warnings"]:
            lines.append("⚠ quota warnings crossed: " + ", ".join(f"{w}%" for w in s["warnings"]))
        if s["exhausted"] and s["hard_stop"]:
            lines.append("⛔ hard stop active — new sessions refused until the window frees up")
        if s["last_session_minutes"] is not None:
            lines.append(f"last session: {s['last_session_minutes']:.0f} min")
        if s["last_request_tokens"] is not None:
            lines.append(f"last request: {s['last_request_tokens']} completion tokens")
        lines.append(f"projection (linear): ~{s['projected_window_hours']:.1f} h by window end")
        lines.append("Verify against Kaggle: https://www.kaggle.com/settings (authoritative quota)")
        return "\n".join(lines)
