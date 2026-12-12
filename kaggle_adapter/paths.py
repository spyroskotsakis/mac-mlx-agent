"""State-directory layout for the Kaggle backend (brief §5.1).

The app and the CLI share one absolute state dir; the repo's kaggle_adapter/
package is the source of truth and is copied into <state>/runtime/ at install.
"""
from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path


def default_state_dir() -> Path:
    return Path.home() / "Library/Application Support/MLXServer/kaggle"


@dataclass(frozen=True)
class StatePaths:
    root: Path

    @property
    def venv(self) -> Path:
        return self.root / "venv"

    @property
    def venv_python(self) -> Path:
        return self.venv / "bin" / "python"

    @property
    def runtime(self) -> Path:
        return self.root / "runtime"

    @property
    def manifests(self) -> Path:
        return self.root / "manifests"

    @property
    def notebooks(self) -> Path:
        return self.root / "notebooks"

    @property
    def state(self) -> Path:
        return self.root / "state"

    @property
    def logs(self) -> Path:
        return self.root / "logs"

    @property
    def requirements_lock(self) -> Path:
        return self.root / "requirements.lock"

    @property
    def installation_json(self) -> Path:
        return self.state / "installation.json"

    @property
    def session_json(self) -> Path:
        return self.state / "session.json"

    @property
    def usage_json(self) -> Path:
        return self.state / "usage.json"

    @property
    def config_json(self) -> Path:
        return self.root / "config.json"

    @property
    def install_lock(self) -> Path:
        return self.root / ".install.lock"

    def ensure(self) -> None:
        for d in (self.root, self.runtime, self.manifests, self.notebooks,
                  self.state, self.logs):
            d.mkdir(parents=True, exist_ok=True)


def resolve_state_dir(cli_value: str | None) -> StatePaths:
    raw = cli_value or os.environ.get("KAGGLE_STATE_DIR") or str(default_state_dir())
    return StatePaths(Path(raw).expanduser())
