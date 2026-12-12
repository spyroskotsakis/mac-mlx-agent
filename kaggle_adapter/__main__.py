"""Entry point: python -m kaggle_adapter --port 8001 --state <state-dir>.

Spawned by ServerController.start() (app) or start_server.sh (CLI). No secrets
in argv — credentials are read from the macOS Keychain by the adapter itself.
"""
from __future__ import annotations

import argparse
import signal
import sys
import threading

from . import ADAPTER_PORT, __version__
from .log import setup_logging
from .manifest import load_manifest
from .paths import resolve_state_dir
from .server import AdapterContext, serve


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="kaggle_adapter", description=__doc__)
    parser.add_argument("--port", type=int, default=ADAPTER_PORT)
    parser.add_argument("--state", default=None, help="Kaggle state directory")
    parser.add_argument("--verbose", action="store_true")
    args = parser.parse_args(argv)

    paths = resolve_state_dir(args.state)
    paths.ensure()
    log = setup_logging(paths.logs, verbose=args.verbose)
    log.info("kaggle_adapter %s starting (state=%s)", __version__, paths.root)

    manifest = load_manifest(paths.root)
    from .wiring import build_context
    context = build_context(paths)
    server = serve(args.port, context)

    stopping = threading.Event()

    def _shutdown(signum, _frame):
        if stopping.is_set():
            return
        stopping.set()
        log.info("Signal %s received — shutting down", signum)
        # Phase D wires best-effort cancel_notebook_session here so a quit never
        # leaves a remote session burning GPU quota.
        if context.session is not None:
            try:
                context.session.cancel_best_effort()
            except Exception:  # noqa: BLE001 — best effort on the way out
                log.exception("Best-effort session cancel failed")
        threading.Thread(target=server.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, _shutdown)
    signal.signal(signal.SIGINT, _shutdown)

    try:
        server.serve_forever(poll_interval=0.2)
    finally:
        server.server_close()
        log.info("Adapter stopped")
    return 0


if __name__ == "__main__":
    sys.exit(main())
