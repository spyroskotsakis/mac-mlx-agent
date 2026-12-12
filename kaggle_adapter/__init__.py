"""Kaggle backend adapter — a local OpenAI-compatible front for remote inference.

The adapter is a subprocess owned by the existing ServerController (macOS app)
or start_server.sh (CLI). It exposes the same localhost contract mlx_lm.server
exposes (GET /v1/models, POST /v1/chat/completions) on 127.0.0.1:8001 and does
all remote work (Kaggle auth, notebook session, quota ledger, transport)
internally. It is NOT a second lifecycle controller.
"""

__version__ = "1.0.0"
PROTOCOL_VERSION = "1.0"
ADAPTER_PORT = 8001
KEYCHAIN_SERVICE = "com.mlserver.kaggle"
KEYCHAIN_TOKEN_ACCOUNT = "api-token"
