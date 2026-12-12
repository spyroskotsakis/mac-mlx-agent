"""Logging with credential redaction (brief §6/§17).

Secrets never reach logs: KGAT tokens, Bearer headers, and token-bearing
connection URLs are scrubbed by a filter attached to every handler. The same
scrubber is used for remote log tails surfaced to the user.
"""
from __future__ import annotations

import logging
import re
import sys
from pathlib import Path

# Order matters: longer/more specific patterns first.
_REDACTIONS: list[tuple[re.Pattern, str]] = [
    (re.compile(r"KGAT[A-Za-z0-9_\-]{8,}"), "KGAT[REDACTED]"),
    (re.compile(r"(?i)(bearer\s+)[A-Za-z0-9_\-\.]{8,}"), r"\1[REDACTED]"),
    (re.compile(r"(?i)([?&](?:token|api_key|apikey|key)=)[^&\s\"']+"), r"\1[REDACTED]"),
    (re.compile(r'(?i)("?(?:api[_-]?key|token|password|secret)"?\s*[:=]\s*")[^"]{6,}(")'), r"\1[REDACTED]\2"),
    (re.compile(r"/token=[A-Za-z0-9_\-]{8,}"), "/token=[REDACTED]"),
]


def redact(text: str) -> str:
    for pattern, repl in _REDACTIONS:
        text = pattern.sub(repl, text)
    return text


class RedactingFilter(logging.Filter):
    def filter(self, record: logging.LogRecord) -> bool:
        if isinstance(record.msg, str):
            record.msg = redact(record.msg)
        if record.args:
            if isinstance(record.args, dict):
                record.args = {k: redact(v) if isinstance(v, str) else v for k, v in record.args.items()}
            elif isinstance(record.args, tuple):
                record.args = tuple(redact(a) if isinstance(a, str) else a for a in record.args)
        return True


def setup_logging(logs_dir: Path, verbose: bool = False) -> logging.Logger:
    logs_dir.mkdir(parents=True, exist_ok=True)
    logger = logging.getLogger("kaggle_adapter")
    logger.setLevel(logging.DEBUG if verbose else logging.INFO)
    logger.handlers.clear()
    fmt = logging.Formatter("%(asctime)s %(levelname)s %(message)s")
    fh = logging.FileHandler(logs_dir / "adapter.log")
    fh.setFormatter(fmt)
    fh.addFilter(RedactingFilter())
    sh = logging.StreamHandler(sys.stderr)
    sh.setFormatter(fmt)
    sh.addFilter(RedactingFilter())
    logger.addHandler(fh)
    logger.addHandler(sh)
    logger.propagate = False
    return logger
