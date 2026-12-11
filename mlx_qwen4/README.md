# mlx_qwen4 — vendored Qwen4 support for the MLX backend

Qwen4-35B-A3B (`model_type: qwen4_moe`) is **not loadable by any released
mlx-lm** (≤ 0.32.2): upstream support is still an open PR. This package vendors
that support so the app and `start_server.sh` can serve every Qwen4 checkpoint
on the plain MLX backend, with no oMLX required.

## Provenance

- `qwen4_exp/` is vendored from **jundot/mlx-lm@7b35ab57159442082a64f0a8282ea61b4940cd17**
  (branch `qwen4-moe`, the head of [ml-explore/mlx-lm PR #2140 "Add Qwen4 MoE"](https://github.com/ml-explore/mlx-lm/pull/2140),
  MIT). That PR extends mlx-lm main's `qwen4_exp` package (the Qwen3.8-Flash-Next
  port) to Qwen4: a `qwen4_moe → qwen4_exp` model-type remap, the
  `indexed_attention → full_attention` layer-type mapping, and checkpoint
  sanitize fixes (per-expert weight stacking, FP8 block dequant, n-gram scales,
  vision-tower prefixes, MTP-head skip).
- `_sparse_attention_kernel.py` is vendored from the same commit's
  `mlx_lm/kernels/sparse_attention.py` (the fused QSA/DSA prefill Metal kernel,
  MIT). It is self-contained (only `mlx.core` + stdlib) and verified against
  mlx 0.32.4 on M1–M5 class GPUs; `layers.py` falls back to gather + SDPA when
  the kernel doesn't support the inputs.

### Adaptations (marked in the files)

Released mlx-lm 0.32.x keeps helpers in `mlx_lm.models.base` /
`models.gated_delta` / `models.switch_layers` and has no `mlx_lm.kernels.
sparse_attention`; main moved them to `mlx_lm.layers.*` / `mlx_lm.kernels`.
The vendored files try the new layout first and fall back to the released one,
so the same copy works on both. No other logic is changed.

## How it is used

`register()` injects the package into `sys.modules` and adds the remap to
`mlx_lm.utils.MODEL_REMAPPING` **in memory** — the same hand-off the
`mlx-optiq` runtime uses (`import optiq; from mlx_lm.server import main;
main()`). Nothing in site-packages is modified; a future mlx-lm release that
ships `qwen4_moe` natively takes precedence automatically.

- **App:** `ServerController` launches Qwen4 models (`requiresQwen4` profile
  flag) via `python -c "…register(); from mlx_lm.server import main; main()"`,
  with `mlx_qwen4/` bundled as an app resource.
- **CLI:** `start_server.sh` does the same with `mlx_qwen4/` from the repo root
  (`QWEN4_MODELS` list).

oMLX (≥ 0.8.5) runs Qwen4 natively and needs none of this.

## Requirements it does NOT remove

- The six oQ-e `-mtp` builds (and a few third-party converts) ship a custom
  remote-code tokenizer — they additionally need `--trust-remote-code`
  (`requiresTrustRemoteCode` profile flag / `TRUST_REMOTE_CODE_MODELS`).
- MTP speculative decoding and SSD n-gram offload are oMLX features; on the
  MLX backend the MTP head is skipped and the n-gram table stays in RAM.