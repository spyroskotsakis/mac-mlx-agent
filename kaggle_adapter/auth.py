"""Kaggle authentication (brief §6).

v1 paths:
  * browser login — wraps the official `kaggle auth login` (OAuth handled by
    the SDK, no secret handling in our code), then imports the cached access
    token into the Keychain;
  * manual KGAT token — prompted hidden, stored in the Keychain;
  * import-existing — pulls KAGGLE_API_TOKEN / ~/.kaggle/access_token into the
    Keychain for users already set up.

The Keychain (com.mlserver.kaggle / api-token) is the single canonical store
shared by the app and the CLI. OAuth PKCE is deferred (needs a client ID from
the Kaggle team) — nothing is implemented for it here. A 401 from Kaggle maps
to AUTH_EXPIRED and guides re-auth.
"""
from __future__ import annotations

import argparse
import getpass
import json
import os
import subprocess
import sys
import time
from pathlib import Path

from . import KEYCHAIN_SERVICE, KEYCHAIN_TOKEN_ACCOUNT
from .errors import KaggleError
from .keychain import delete_token, get_token, has_token, set_token
from .paths import StatePaths, resolve_state_dir

CREDENTIALS_FILE = Path.home() / ".kaggle" / "credentials.json"
ACCESS_TOKEN_FILE = Path.home() / ".kaggle" / "access_token"


def auth_meta_path(paths: StatePaths) -> Path:
    return paths.state / "auth_meta.json"


def _write_meta(paths: StatePaths, source: str, expiration_utc: str | None) -> None:
    paths.state.mkdir(parents=True, exist_ok=True)
    auth_meta_path(paths).write_text(json.dumps({
        "source": source,
        "stored_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "expiration_utc": expiration_utc,
    }, indent=2) + "\n")


def read_meta(paths: StatePaths) -> dict:
    try:
        return json.loads(auth_meta_path(paths).read_text())
    except (OSError, json.JSONDecodeError):
        return {}


def token_expired(paths: StatePaths) -> bool:
    exp = read_meta(paths).get("expiration_utc")
    if not exp:
        return False
    try:
        return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()) >= exp
    except (TypeError, ValueError):
        return False


def require_token(paths: StatePaths) -> str:
    """The adapter's token resolution: Keychain only. Raises AUTH_REQUIRED /
    AUTH_EXPIRED with actionable messages; never returns a partial credential."""
    token = get_token()
    if not token:
        raise KaggleError("AUTH_REQUIRED")
    if token_expired(paths):
        raise KaggleError("AUTH_EXPIRED", "The stored Kaggle access token passed its expiration — re-authenticate with ./kaggle.sh auth.")
    return token


def store_manual_token(paths: StatePaths, token: str) -> dict:
    token = token.strip()
    if len(token) < 16:
        return {"ok": False, "error": "Token looks too short — paste the full KGAT… token from https://www.kaggle.com/settings/api."}
    set_token(token)
    _write_meta(paths, "manual-token", None)
    return {"ok": True, "source": "manual-token"}


def import_existing(paths: StatePaths) -> dict:
    token = os.environ.get("KAGGLE_API_TOKEN")
    source = "KAGGLE_API_TOKEN"
    if not token and ACCESS_TOKEN_FILE.is_file():
        token = ACCESS_TOKEN_FILE.read_text().strip()
        source = "~/.kaggle/access_token"
    if not token:
        return {"ok": False, "error": "No existing credentials found (KAGGLE_API_TOKEN env or ~/.kaggle/access_token)."}
    set_token(token)
    _write_meta(paths, source, None)
    return {"ok": True, "source": source}


def browser_login(paths: StatePaths, venv_bin: Path) -> dict:
    """Run the official CLI's browser OAuth flow, then import the cached token."""
    kaggle_cli = venv_bin / "kaggle"
    if not kaggle_cli.exists():
        return {"ok": False, "error": "Kaggle CLI not found in the venv — run ./kaggle.sh setup first."}
    proc = subprocess.run([str(kaggle_cli), "auth", "login"])
    if proc.returncode != 0:
        return {"ok": False, "error": "kaggle auth login did not complete."}
    if not CREDENTIALS_FILE.is_file():
        return {"ok": False, "error": "Login finished but no credentials.json was cached — try the manual token path."}
    try:
        creds = json.loads(CREDENTIALS_FILE.read_text())
    except (OSError, json.JSONDecodeError):
        return {"ok": False, "error": "credentials.json is unreadable."}
    token = creds.get("access_token")
    if not token:
        return {"ok": False, "error": "credentials.json carries no access_token."}
    set_token(token)
    _write_meta(paths, "browser-login", creds.get("access_token_expiration"))
    return {"ok": True, "source": "browser-login",
            "note": "OAuth access tokens expire (~3 h); on AUTH_EXPIRED re-run ./kaggle.sh auth."}


def logout(paths: StatePaths) -> dict:
    removed = delete_token()
    try:
        auth_meta_path(paths).unlink()
    except OSError:
        pass
    return {"ok": True, "removed": removed}


def auth_status(paths: StatePaths) -> dict:
    present = has_token()
    meta = read_meta(paths)
    return {
        "connected": present and not token_expired(paths),
        "token_present": present,
        "expired": token_expired(paths) if present else False,
        "source": meta.get("source"),
        "expiration_utc": meta.get("expiration_utc"),
        "keychain_service": KEYCHAIN_SERVICE,
    }


def doctor_checks(paths: StatePaths) -> list[dict]:
    st = auth_status(paths)
    return [{
        "name": "Kaggle credentials (Keychain)",
        "ok": st["connected"],
        "detail": ("connected" if st["connected"] else
                   "expired — re-run ./kaggle.sh auth" if st["expired"] else
                   "not connected — run ./kaggle.sh auth"),
    }]


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="kaggle_adapter.auth")
    parser.add_argument("command", choices=["login", "token", "set-token", "import", "logout", "status"],
                        help="login=browser OAuth, token=paste KGAT (tty), set-token=read one line from stdin (GUI), import=existing creds, status=show")
    parser.add_argument("--state", default=None)
    args = parser.parse_args(argv)
    paths = resolve_state_dir(args.state)
    paths.ensure()

    if args.command == "login":
        result = browser_login(paths, paths.venv / "bin")
    elif args.command == "token":
        try:
            token = getpass.getpass("Paste your Kaggle API token (KGAT…, input hidden): ")
        except (EOFError, KeyboardInterrupt):
            result = {"ok": False, "error": "Cancelled."}
        else:
            result = store_manual_token(paths, token)
    elif args.command == "set-token":
        # GUI path: the token arrives on stdin, never in argv.
        token = sys.stdin.readline().strip()
        result = store_manual_token(paths, token) if token else {"ok": False, "error": "Empty token on stdin."}
    elif args.command == "import":
        result = import_existing(paths)
    elif args.command == "logout":
        result = logout(paths)
    else:
        result = {"ok": True, **auth_status(paths)}
    print(json.dumps(result, indent=2))
    return 0 if result.get("ok") else 1


if __name__ == "__main__":
    sys.exit(main())
