"""Register the vendored Qwen4 architecture with the installed mlx-lm, in memory.

Released mlx-lm (<= 0.32.2) has no ``qwen4_moe`` module, so ``mlx_lm.server``
cannot load Qwen4-35B-A3B checkpoints. Upstream support is still an open PR
(ml-explore/mlx-lm#2140); this package vendors that PR's ``qwen4_exp`` extension
and registers it the same way the ``mlx-optiq`` runtime registers its own
architectures: inject the module into ``sys.modules`` and add the ``model_type``
remap, then hand off to ``mlx_lm.server.main()``. Nothing on disk is modified, so
the registration survives ``pip install -U mlx-lm`` and never touches a future
release that ships Qwen4 natively.

Launch hand-off (what the app and start_server.sh run):
    python -c "import sys; sys.path.insert(0, '<dir containing mlx_qwen4>'); \\
        from mlx_qwen4 import register; register(); \\
        from mlx_lm.server import main; main()" <server args>
"""
import importlib.util
import os
import sys


def register() -> None:
    import mlx_lm.utils as utils

    # A release that remaps qwen4_moe natively needs nothing from us.
    if utils.MODEL_REMAPPING.get("qwen4_moe") == "qwen4_exp":
        return

    pkg_dir = os.path.join(os.path.dirname(os.path.abspath(__file__)), "qwen4_exp")
    spec = importlib.util.spec_from_file_location(
        "mlx_lm.models.qwen4_exp",
        os.path.join(pkg_dir, "__init__.py"),
        submodule_search_locations=[pkg_dir],
    )
    pkg = importlib.util.module_from_spec(spec)
    sys.modules["mlx_lm.models.qwen4_exp"] = pkg
    spec.loader.exec_module(pkg)
    utils.MODEL_REMAPPING["qwen4_moe"] = "qwen4_exp"