"""Build notebooks/inference-template.ipynb from the runtime sources.

Single source of truth: protocol.py / inference.py / errors.py are embedded
verbatim into notebook cells that materialize the package inside Kaggle, then
a request-loop cell serves the file-poll transport. Re-run after any runtime
change: python3 -m kaggle_adapter.runtime.build_notebook
"""
from __future__ import annotations

import json
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
RUNTIME = REPO / "kaggle_adapter" / "runtime"
ADAPTER = REPO / "kaggle_adapter"
OUT = REPO / "notebooks" / "inference-template.ipynb"


def _code(source: str) -> dict:
    return {"cell_type": "code", "execution_count": None, "metadata": {},
            "outputs": [], "source": source.splitlines(keepends=True)}


def _md(text: str) -> dict:
    return {"cell_type": "markdown", "metadata": {}, "source": text.splitlines(keepends=True)}


def build() -> Path:
    errors_src = (ADAPTER / "errors.py").read_text()
    protocol_src = (RUNTIME / "protocol.py").read_text()
    inference_src = (RUNTIME / "inference.py").read_text()

    materialize = (
        "import pathlib\n"
        "ROOT = pathlib.Path('/kaggle/working/mlserver_runtime')\n"
        "PKG = ROOT / 'kaggle_adapter'\n"
        "(PKG / 'runtime').mkdir(parents=True, exist_ok=True)\n"
        f"(PKG / '__init__.py').write_text({json.dumps('')})\n"
        f"(PKG / 'errors.py').write_text({json.dumps(errors_src)})\n"
        f"(PKG / 'runtime' / '__init__.py').write_text({json.dumps('')})\n"
        f"(PKG / 'runtime' / 'protocol.py').write_text({json.dumps(protocol_src)})\n"
        f"(PKG / 'runtime' / 'inference.py').write_text({json.dumps(inference_src)})\n"
        "import sys\n"
        "sys.path.insert(0, str(ROOT))\n"
        "print('mlserver runtime materialized at', ROOT)\n"
    )

    deps = (
        "# Kaggle GPU images ship torch; install only what is missing/incompatible.\n"
        "import importlib, subprocess, sys\n"
        "REQUIRED = {'transformers': '4.51.0', 'accelerate': None,\n"
        "            'bitsandbytes': None, 'safetensors': None, 'huggingface_hub': None}\n"
        "missing = []\n"
        "for name, minver in REQUIRED.items():\n"
        "    try:\n"
        "        m = importlib.import_module(name)\n"
        "        if minver and tuple(int(x) for x in m.__version__.split('.')[:2]) < tuple(int(x) for x in minver.split('.')[:2]):\n"
        "            missing.append(f'{name}>={minver}')\n"
        "    except ImportError:\n"
        "        missing.append(name if not minver else f'{name}>={minver}')\n"
        "if missing:\n"
        "    subprocess.check_call([sys.executable, '-m', 'pip', 'install', '-q', *missing])\n"
        "print('remote deps ready:', sorted(REQUIRED))\n"
    )

    init = (
        "from kaggle_adapter.runtime.inference import InferenceRuntime\n"
        "RUNTIME = InferenceRuntime()\n"
        "import json\n"
        "print(json.dumps(RUNTIME.handle({'protocol_version': '1.0', 'request_id': 'req-init',\n"
        "      'operation': 'initialize', 'payload': {}}), indent=2))\n"
    )

    loop = (
        "# File-poll request loop (brief §8.2): the adapter drops request envelopes\n"
        "# into mlserver/requests/; this loop answers them into mlserver/responses/.\n"
        "# Batch transport — no streaming is claimed or simulated.\n"
        "import json, pathlib, time, traceback\n"
        "BASE = pathlib.Path('/kaggle/working/mlserver')\n"
        "REQ, RESP = BASE / 'requests', BASE / 'responses'\n"
        "REQ.mkdir(parents=True, exist_ok=True); RESP.mkdir(parents=True, exist_ok=True)\n"
        "print('mlserver inference loop watching', REQ, flush=True)\n"
        "while True:\n"
        "    for f in sorted(REQ.glob('*.json')):\n"
        "        try:\n"
        "            request = json.loads(f.read_text())\n"
        "            events = RUNTIME.handle(request)\n"
        "        except Exception:\n"
        "            events = [{'protocol_version': '1.0', 'request_id': 'unknown', 'seq': 1,\n"
        "                       'event': 'operation.error',\n"
        "                       'payload': {'code': 'INTERNAL_ERROR', 'message': traceback.format_exc()[-1500:]}}]\n"
        "        rid = request.get('request_id', 'unknown') if isinstance(request, dict) else 'unknown'\n"
        "        (RESP / f'{rid}.json').write_text(json.dumps(events))\n"
        "        f.unlink()\n"
        "    (BASE / 'heartbeat.json').write_text(json.dumps({'ts': time.time(), 'model': RUNTIME.model_id}))\n"
        "    time.sleep(0.5)\n"
    )

    cells = [
        _md("# MLServer private inference runtime\n\n"
            "Pushed by the MLServer Kaggle adapter. Loads a Qwen3 model once per "
            "session and serves request envelopes from the file-poll channel. "
            "Private notebook; internet enabled only for Hugging Face downloads. "
            "Subject to Kaggle's Acceptable Use Policy — not a production API host."),
        _code(materialize),
        _code(deps),
        _code(init),
        _code(loop),
    ]
    nb = {"cells": cells,
          "metadata": {"kernelspec": {"display_name": "Python 3", "language": "python",
                                      "name": "python3"},
                       "language_info": {"name": "python", "version": "3.10"}},
          "nbformat": 4, "nbformat_minor": 5}
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(json.dumps(nb, indent=1) + "\n")
    return OUT


if __name__ == "__main__":
    print("wrote", build())
