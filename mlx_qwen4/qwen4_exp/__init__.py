# Copyright © 2026 Apple Inc.
# Vendored from jundot/mlx-lm@7b35ab57159442082a64f0a8282ea61b4940cd17
# (ml-explore/mlx-lm PR #2140 "Add Qwen4 MoE", MIT), which extends mlx-lm
# main's qwen4_exp (Qwen3.8-Flash-Next) to Qwen4-35B-A3B (model_type qwen4_moe).
# Adaptations for released mlx-lm 0.32.x are marked in the import shims below;
# see mlx_qwen4/README.md for provenance and the registration hand-off.

# Qwen3.8-Flash-Next: qwen3_next with QSA sparse attention, hyper-connections
# and an n-gram embedding (PLE).

from mlx_lm.models.qwen4_exp.config import ModelArgs
from mlx_lm.models.qwen4_exp.model import Model

__all__ = [
    "Model",
    "ModelArgs",
]
