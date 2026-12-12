"""`kaggle.sh status` — session state + quota ledger (brief §11.2/§13).

Prints the same numbers the GUI quota ring shows (both read QuotaTracker.
summary / session.json), so CLI and GUI can never disagree.
"""
from __future__ import annotations

import argparse
import json

from .paths import resolve_state_dir
from .quota import QuotaTracker


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="kaggle_adapter.status")
    parser.add_argument("--state", default=None)
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--live", action="store_true",
                        help="also fetch Kaggle's official accelerator quota (L3 reconciliation)")
    args = parser.parse_args(argv)
    paths = resolve_state_dir(args.state)

    session = None
    if paths.session_json.is_file():
        try:
            session = json.loads(paths.session_json.read_text())
        except json.JSONDecodeError:
            session = {"state": "unreadable"}

    quota = QuotaTracker(paths)
    from .auth import auth_status
    auth = auth_status(paths)

    official = None
    if args.live and auth["connected"]:
        official = _official_quota(paths)

    if args.json:
        out = {"session": session, "quota": quota.summary(), "auth": auth}
        if official is not None:
            out["kaggle_official_quota"] = official
        print(json.dumps(out, indent=2))
        return 0

    print("Kaggle backend status")
    print(f"  account: {'connected' if auth['connected'] else 'not connected'} "
          f"({auth.get('source') or 'no credentials'})")
    if session:
        print(f"  session: {session.get('state')} · model {session.get('model')} "
              f"· GPUs {session.get('gpu_count')} · id {session.get('kernel_session_id')}")
    else:
        print("  session: none (start the server to provision one)")
    for line in quota.format_status().splitlines():
        print("  " + line)
    if official is not None:
        g = official.get("gpu_quota", {})
        print("  Kaggle official GPU quota (authoritative): "
              f"{_hours(g.get('time_used')):.1f} h used / {_hours(g.get('total_time_allowed')):.0f} h allowed "
              f"· refreshes {official.get('quota_refresh_time')}")
    elif args.live:
        print("  Kaggle official quota: unavailable (connect first)")
    return 0


def _hours(duration: str | None) -> float:
    """Kaggle durations are like '108000s' / '0s'."""
    if not duration:
        return 0.0
    try:
        return float(duration.rstrip("s")) / 3600.0
    except ValueError:
        return 0.0


def _official_quota(paths):
    try:
        from .auth import require_token
        from .mcp import McpClient
        client = McpClient(require_token(paths))
        client.initialize()
        return client.get_accelerator_quota()
    except Exception:  # noqa: BLE001 — reconciliation is best-effort
        return None


if __name__ == "__main__":
    raise SystemExit(main())
