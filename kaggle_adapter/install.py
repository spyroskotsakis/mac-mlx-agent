"""Installation, repair, uninstall, and doctor for the Kaggle adapter.

Reuses the repo's isolated-venv pattern (setup.sh install_litellm): one managed
Python creates <state>/venv, pip installs the pinned requirements.lock, the
repo's kaggle_adapter/ package is copied to <state>/runtime/ (the repo copy
stays the source of truth), and imports are validated. A non-blocking
fcntl.flock on <state>/.install.lock — the same primitive main.swift uses for
single-instance — keeps the GUI and CLI from corrupting the venv concurrently.
"""
from __future__ import annotations

import contextlib
import fcntl
import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

from . import __version__
from .paths import StatePaths

LOCK_TIMEOUT_HINT = "another install is in progress (GUI or CLI) — wait for it to finish"


class InstallLocked(RuntimeError):
    pass


@contextlib.contextmanager
def install_lock(paths: StatePaths):
    paths.root.mkdir(parents=True, exist_ok=True)
    fh = open(paths.install_lock, "w")
    try:
        try:
            fcntl.flock(fh, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            raise InstallLocked(LOCK_TIMEOUT_HINT)
        yield
    finally:
        fh.close()


def _run(cmd: list[str], **kw) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, capture_output=True, text=True, **kw)


def find_managed_python() -> str | None:
    """Same precedence the app/setup.sh use for the managed Python."""
    home = Path.home()
    candidates = [
        "/opt/anaconda3/bin/python3",
        "/opt/miniconda3/bin/python3",
        "/opt/homebrew/bin/python3",
        "/usr/local/bin/python3",
        str(home / "anaconda3/bin/python3"),
        str(home / "miniconda3/bin/python3"),
        str(home / "miniforge3/bin/python3"),
        "/usr/bin/python3",
    ]
    for c in candidates:
        if os.access(c, os.X_OK):
            return c
    return shutil.which("python3")


def _pip_install(venv_python: Path, lock: Path) -> tuple[bool, str]:
    proc = _run([str(venv_python), "-m", "pip", "install", "--disable-pip-version-check",
                 "-r", str(lock)])
    return proc.returncode == 0, (proc.stdout + proc.stderr)


def _validate(venv_python: Path, runtime: Path) -> tuple[bool, str]:
    env = dict(os.environ, PYTHONPATH=str(runtime))
    proc = _run([str(venv_python), "-c",
                 "import kaggle, httpx, jupyter_client, kaggle_adapter; "
                 "print('imports OK')"], env=env)
    return proc.returncode == 0, (proc.stdout + proc.stderr).strip()


def _copy_runtime(repo_root: Path, paths: StatePaths) -> None:
    src = repo_root / "kaggle_adapter"
    dst = paths.runtime / "kaggle_adapter"
    if dst.exists():
        shutil.rmtree(dst)
    shutil.copytree(src, dst, ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
    paths.manifests.mkdir(parents=True, exist_ok=True)
    shutil.copy2(src / "manifests" / "models.json", paths.manifests / "models.json")
    shutil.copy2(src / "requirements.lock", paths.requirements_lock)
    notebooks_src = repo_root / "notebooks"
    if notebooks_src.is_dir():
        paths.notebooks.mkdir(parents=True, exist_ok=True)
        for nb in notebooks_src.glob("*.ipynb"):
            shutil.copy2(nb, paths.notebooks / nb.name)


def _write_installation(paths: StatePaths, python: str, ok: bool, detail: str) -> None:
    versions = {}
    if ok:
        proc = _run([str(paths.venv_python), "-c",
                     "import kaggle, httpx, jupyter_client, json; "
                     "print(json.dumps({'kaggle': kaggle.__version__, "
                     "'httpx': httpx.__version__, 'jupyter_client': jupyter_client.__version__}))"])
        if proc.returncode == 0:
            with contextlib.suppress(json.JSONDecodeError):
                versions = json.loads(proc.stdout.strip().splitlines()[-1])
    record = {
        "adapter_version": __version__,
        "venv_python": str(paths.venv_python),
        "managed_python": python,
        "packages": versions,
        "installed_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "last_validation_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "validation_ok": ok,
        "validation_detail": detail[-2000:],
    }
    paths.state.mkdir(parents=True, exist_ok=True)
    paths.installation_json.write_text(json.dumps(record, indent=2) + "\n")


def install(repo_root: Path, paths: StatePaths, python: str | None = None) -> dict:
    python = python or find_managed_python()
    if not python:
        return {"ok": False, "error": "No managed Python found — install Python 3 first."}
    with install_lock(paths):
        paths.ensure()
        if not paths.venv_python.exists():
            proc = _run([python, "-m", "venv", str(paths.venv)])
            if proc.returncode != 0:
                return {"ok": False, "error": f"venv creation failed: {proc.stderr[-1000:]}"}
        _copy_runtime(repo_root, paths)
        ok, out = _pip_install(paths.venv_python, paths.requirements_lock)
        if ok:
            ok, out = _validate(paths.venv_python, paths.runtime)
        _write_installation(paths, python, ok, out)
        return {"ok": ok, "detail": out[-2000:], "venv_python": str(paths.venv_python)}


def repair(repo_root: Path, paths: StatePaths) -> dict:
    if not paths.venv_python.exists():
        return install(repo_root, paths)
    with install_lock(paths):
        _copy_runtime(repo_root, paths)
        ok, out = _pip_install(paths.venv_python, paths.requirements_lock)
        if ok:
            ok, out = _validate(paths.venv_python, paths.runtime)
        python = find_managed_python() or sys.executable
        _write_installation(paths, python, ok, out)
        return {"ok": ok, "detail": out[-2000:]}


def uninstall(paths: StatePaths) -> dict:
    # Removes venv + state; never the Keychain entry (that is `kaggle auth
    # logout` territory, brief §5.3).
    with install_lock(paths):
        removed = []
        for target in (paths.venv, paths.runtime, paths.state, paths.logs,
                       paths.manifests, paths.notebooks, paths.requirements_lock,
                       paths.config_json):
            if target.is_dir():
                shutil.rmtree(target)
                removed.append(str(target))
            elif target.exists():
                target.unlink()
                removed.append(str(target))
        return {"ok": True, "removed": removed}


def doctor(paths: StatePaths) -> list[dict]:
    """Structured checks; the CLI/GUI render them. Auth checks join in phase C."""
    checks = []

    def add(name, ok, detail=""):
        checks.append({"name": name, "ok": bool(ok), "detail": detail})

    add("state directory", paths.root.is_dir(), str(paths.root))
    add("venv python", paths.venv_python.exists() and os.access(paths.venv_python, os.X_OK),
        str(paths.venv_python))
    add("adapter runtime", (paths.runtime / "kaggle_adapter" / "__main__.py").is_file(),
        str(paths.runtime))
    add("manifest", (paths.manifests / "models.json").is_file()
        or (Path(__file__).parent / "manifests" / "models.json").is_file())
    if paths.venv_python.exists():
        ok, out = _validate(paths.venv_python, paths.runtime)
        add("imports (kaggle, httpx, jupyter_client, kaggle_adapter)", ok, out)
    else:
        add("imports (kaggle, httpx, jupyter_client, kaggle_adapter)", False, "venv missing")
    if paths.installation_json.is_file():
        with contextlib.suppress(json.JSONDecodeError, OSError):
            rec = json.loads(paths.installation_json.read_text())
            add("installation record", rec.get("validation_ok") is True,
                f"adapter {rec.get('adapter_version')}, validated {rec.get('last_validation_utc')}")
    else:
        add("installation record", False, "run ./kaggle.sh setup")
    from .auth import doctor_checks as auth_checks
    checks.extend(auth_checks(paths))
    return checks


def main(argv: list[str] | None = None) -> int:
    import argparse
    from .paths import resolve_state_dir

    parser = argparse.ArgumentParser(prog="kaggle_adapter.install")
    parser.add_argument("command", choices=["setup", "repair", "uninstall", "doctor"])
    parser.add_argument("--repo", default=str(Path(__file__).parent.parent))
    parser.add_argument("--state", default=None)
    parser.add_argument("--python", default=None)
    args = parser.parse_args(argv)
    paths = resolve_state_dir(args.state)
    repo = Path(args.repo).expanduser().resolve()

    if args.command == "setup":
        try:
            result = install(repo, paths, args.python)
        except InstallLocked as exc:
            result = {"ok": False, "error": str(exc)}
    elif args.command == "repair":
        try:
            result = repair(repo, paths)
        except InstallLocked as exc:
            result = {"ok": False, "error": str(exc)}
    elif args.command == "uninstall":
        try:
            result = uninstall(paths)
        except InstallLocked as exc:
            result = {"ok": False, "error": str(exc)}
    else:
        checks = doctor(paths)
        result = {"ok": all(c["ok"] for c in checks), "checks": checks}
    print(json.dumps(result, indent=2))
    return 0 if result.get("ok") else 1


if __name__ == "__main__":
    sys.exit(main())
