"""Remote model manifest (brief §10).

The manifest is a separate list from ServerController.availableModels: upstream
Transformers repos that only the Kaggle runtime loads. The state-dir copy wins
when present (installer-refreshable); the package copy is the shipped default.
"""
from __future__ import annotations

import json
from pathlib import Path

from .errors import KaggleError

_REQUIRED = ("repoID", "displayName", "params", "tag", "summary", "maxContext",
             "thinking", "revision", "defaultQuantization", "minVRAMGB", "minGPUs")
_TAGS = {"Agent", "Code", "Chat", "Reasoning", "Pentesting", "Uncensored"}


def manifest_path(state_root) -> Path:
    state_root = Path(state_root)
    state_copy = state_root / "manifests" / "models.json"
    if state_copy.is_file():
        return state_copy
    return Path(__file__).parent / "manifests" / "models.json"


def load_manifest(state_root) -> dict:
    path = manifest_path(state_root)
    try:
        data = json.loads(path.read_text())
    except (OSError, json.JSONDecodeError) as exc:
        raise KaggleError("KAGGLE_NOT_INSTALLED", f"Manifest unreadable at {path}: {exc}")
    models = data.get("models") or []
    if not models:
        raise KaggleError("KAGGLE_NOT_INSTALLED", f"Manifest at {path} lists no models.")
    for m in models:
        missing = [k for k in _REQUIRED if k not in m]
        if missing:
            raise KaggleError("KAGGLE_NOT_INSTALLED", f"Manifest entry {m.get('repoID')} missing fields: {missing}")
        if m["tag"] not in _TAGS:
            raise KaggleError("KAGGLE_NOT_INSTALLED", f"Manifest entry {m['repoID']} has unknown tag {m['tag']!r}")
    return data


def model_by_id(manifest: dict, repo_id: str) -> dict:
    for m in manifest["models"]:
        if m["repoID"] == repo_id:
            return m
    raise KaggleError("MODEL_UNSUPPORTED", f"{repo_id} is not in the Kaggle manifest.")


def default_model(manifest: dict) -> dict:
    for m in manifest["models"]:
        if "Baseline" in m.get("highlights", []):
            return m
    return manifest["models"][0]
