"""`kaggle.sh models` — print the remote manifest (brief §13)."""
from __future__ import annotations

import argparse
import json

from .manifest import load_manifest
from .paths import resolve_state_dir


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="kaggle_adapter.models")
    parser.add_argument("--state", default=None)
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args(argv)
    paths = resolve_state_dir(args.state)
    manifest = load_manifest(paths.root)
    if args.json:
        print(json.dumps(manifest, indent=2))
        return 0
    print("Kaggle remote models (Transformers repos — never loaded locally):")
    for m in manifest["models"]:
        w = m.get("weightGB", {}).get(m["defaultQuantization"], "?")
        print(f"  {m['repoID']:20s} {m['params']:>5s}  ~{w} GB ({m['defaultQuantization']})  "
              f"[{m['tag']}]  min {m['minVRAMGB']} GB VRAM / {m['minGPUs']} GPU(s)")
        print(f"      {m['summary']}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
