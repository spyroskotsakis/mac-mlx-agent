# Vendored Qwen4 (qwen4_moe) support for released mlx-lm.
# See README.md for provenance; register() is the launch-time hand-off.
from mlx_qwen4.register import register

__all__ = ["register"]