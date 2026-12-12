"""Machine-readable error model (brief §15).

Every failure maps to a KAGGLE_* (or auth/session) code, an HTTP status, and
the OpenAI-style error envelope both the GUI and CLI consume. Codes are never
silently rerouted to a local backend.
"""
from __future__ import annotations

# code -> (HTTP status, default message)
ERROR_CODES: dict[str, tuple[int, str]] = {
    "KAGGLE_NOT_INSTALLED": (503, "The Kaggle adapter venv is missing or broken — run ./kaggle.sh setup (or Install in the Kaggle section)."),
    "AUTH_REQUIRED": (401, "No Kaggle credentials found — run ./kaggle.sh auth (or Connect in the Kaggle section)."),
    "AUTH_EXPIRED": (401, "Kaggle credentials expired or were revoked — re-authenticate with ./kaggle.sh auth."),
    "GPU_UNAVAILABLE": (503, "The requested Kaggle GPU shape is unavailable — try again later or pick a smaller shape."),
    "QUOTA_EXHAUSTED": (429, "The weekly GPU quota cap was reached — provisioning is blocked until the rolling window frees up (see ./kaggle.sh status)."),
    "SESSION_EXPIRED": (410, "The remote Kaggle session ended — restart the server to provision a new one."),
    "CONNECTION_FAILED": (503, "The transport to the Kaggle session is down."),
    "MODEL_UNSUPPORTED": (400, "The model is not in the Kaggle manifest — pick one from ./kaggle.sh models."),
    "INSUFFICIENT_MEMORY": (400, "The remote GPUs cannot fit this model — pick a smaller or more quantized model."),
    "MODEL_LOAD_FAILED": (500, "The remote runtime failed to load the model."),
    "CONTEXT_EXCEEDED": (400, "The prompt exceeds the model's context window."),
    "GENERATION_TIMEOUT": (504, "Remote generation timed out."),
    "REQUEST_CANCELLED": (499, "The request was cancelled."),
    "FEATURE_UNSUPPORTED": (400, "The requested feature is not supported on this transport."),
    "USAGE_NOT_AUTHORIZED": (403, "This usage pattern is not authorized under Kaggle's Acceptable Use Policy."),
    "AUP_NOT_ACKNOWLEDGED": (403, "Kaggle's privacy/AUP disclosure must be acknowledged before the first remote request."),
    "INTERNAL_ERROR": (500, "Unexpected adapter error."),
}


class KaggleError(Exception):
    """An error with a machine-readable code from ERROR_CODES."""

    def __init__(self, code: str, message: str | None = None, detail: dict | None = None):
        if code not in ERROR_CODES:
            code = "INTERNAL_ERROR"
        self.code = code
        self.status, default = ERROR_CODES[code]
        self.message = message or default
        self.detail = detail or {}
        super().__init__(f"{code}: {self.message}")

    def envelope(self) -> dict:
        err: dict = {"type": self.code, "code": self.code, "message": self.message}
        if self.detail:
            err["detail"] = self.detail
        return {"error": err}


def error_envelope(code: str, message: str | None = None, detail: dict | None = None) -> dict:
    return KaggleError(code, message, detail).envelope()
