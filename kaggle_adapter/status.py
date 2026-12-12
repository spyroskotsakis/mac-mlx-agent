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
    if args.json:
        print(json.dumps({"session": session, "quota": quota.summary(), "auth": auth}, indent=2))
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
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
