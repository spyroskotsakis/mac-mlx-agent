#!/usr/bin/env bash
# Kaggle backend companion CLI (tech brief §13). Sibling of setup.sh /
# start_server.sh — same helpers and style, no new command framework.
#
# Usage:
#   ./kaggle.sh setup       # isolated venv + pinned deps + adapter runtime
#   ./kaggle.sh auth        # guided Kaggle login or KGAT token -> Keychain
#   ./kaggle.sh doctor      # venv, imports, auth, quota, last-session checks
#   ./kaggle.sh models      # the remote manifest (repo, size class, tag, summary)
#   ./kaggle.sh status      # session state + GPU quota ledger
#   ./kaggle.sh repair      # re-install deps + re-validate
#   ./kaggle.sh uninstall   # remove venv + state (Keychain untouched)
#
# The app and this script share one state dir:
#   ~/Library/Application Support/MLXServer/kaggle
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATE_DIR="${KAGGLE_STATE_DIR:-$HOME/Library/Application Support/MLXServer/kaggle}"

say()  { printf '%s\n' "$*"; }
ok()   { printf '  \342\234\223 %s\n' "$*"; }
bad()  { printf '  \342\234\227 %s\n' "$*"; }
warn() { printf '  \342\232\203 %s\n' "$*"; }

# Resolve the managed Python (same precedence as setup.sh / the app).
resolve_python() {
  if [[ -n "${PYTHON:-}" ]]; then echo "$PYTHON"; return 0; fi
  local c
  for c in \
    /opt/anaconda3/bin/python3 \
    /opt/miniconda3/bin/python3 \
    /opt/homebrew/bin/python3 \
    /usr/local/bin/python3 \
    "$HOME/anaconda3/bin/python3" \
    "$HOME/miniconda3/bin/python3" \
    "$HOME/miniforge3/bin/python3" \
    /usr/bin/python3; do
    if [[ -x "$c" ]]; then echo "$c"; return 0; fi
  done
  command -v python3 || return 1
}

PY="$(resolve_python)" || { bad "Python 3 not found — install it first (see setup.sh)."; exit 1; }

# Run an adapter module with the repo package importable.
adapter() {
  PYTHONPATH="$SCRIPT_DIR${PYTHONPATH:+:$PYTHONPATH}" "$PY" -m "kaggle_adapter.$1" "${@:2}"
}

cmd="${1:-help}"
[[ $# -gt 0 ]] && shift

case "$cmd" in
  setup)
    say "Installing the Kaggle adapter runtime into: $STATE_DIR"
    if adapter install setup --repo "$SCRIPT_DIR" --state "$STATE_DIR"; then
      ok "Kaggle runtime installed. Next: ./kaggle.sh auth"
    else
      bad "Install failed — see the output above. ./kaggle.sh repair re-runs it."
      exit 1
    fi
    ;;
  auth)
    sub="${1:-status}"
    [[ $# -gt 0 ]] && shift
    case "$sub" in
      login|token|import|logout|status) adapter auth "$sub" --state "$STATE_DIR" "$@" ;;
      *) bad "Unknown auth subcommand: $sub (login|token|import|logout|status)"; exit 2 ;;
    esac
    ;;
  doctor)
    say "Kaggle backend doctor"
    if adapter install doctor --state "$STATE_DIR" > "$STATE_DIR/.doctor.json" 2>/dev/null; then
      :
    fi
    if [[ -f "$STATE_DIR/.doctor.json" ]]; then
      "$PY" - "$STATE_DIR/.doctor.json" <<'PYEOF'
import json, sys
checks = json.load(open(sys.argv[1]))["checks"]
for c in checks:
    mark = "✓" if c["ok"] else "✗"
    print(f"  {mark} {c['name']}" + (f" — {c['detail']}" if c.get("detail") and not c["ok"] else ""))
sys.exit(0 if all(c["ok"] for c in checks) else 1)
PYEOF
      rc=$?
      rm -f "$STATE_DIR/.doctor.json"
      [[ $rc -eq 0 ]] && ok "all checks passed" || bad "some checks failed — ./kaggle.sh setup or repair"
      exit $rc
    else
      bad "doctor could not run (is Python available?)"
      exit 1
    fi
    ;;
  models)
    adapter models --state "$STATE_DIR"
    ;;
  status)
    adapter status --state "$STATE_DIR" "$@"
    ;;
  status)
    adapter status --state "$STATE_DIR"
    ;;
  repair)
    say "Repairing the Kaggle runtime…"
    if adapter install repair --repo "$SCRIPT_DIR" --state "$STATE_DIR"; then
      ok "Repair complete."
    else
      bad "Repair failed — see the output above."
      exit 1
    fi
    ;;
  uninstall)
    say "Removing the Kaggle venv + state (Keychain credentials are kept)…"
    adapter install uninstall --state "$STATE_DIR" >/dev/null && ok "Uninstalled. Credentials remain in Keychain (com.mlserver.kaggle)."
    ;;
  help|-h|--help)
    sed -n '2,16p' "$0"
    ;;
  *)
    bad "Unknown command: $cmd"
    sed -n '2,16p' "$0"
    exit 2
    ;;
esac
