# Mac Local AI Setup with Xcode Support

A fully **local** agentic AI stack for Apple Silicon: run a Qwen model with MLX-LM
behind an OpenAI-compatible HTTP API, and use it as the model for Xcode, Claude
Code, and OpenCode — no cloud, no API keys. Full user-facing docs are in
[`README.md`](README.md); this file is the agent-facing map and the invariants you
must not break.

## Architecture (4 layers)

```
Agent (Xcode / Claude Code / OpenCode / curl / OpenAI SDK)
   │  OpenAI chat-completions  (POST /v1/chat/completions)
MLX-LM server  (mlx_lm.server)  ← serves the loaded model as `default_model`
   │
MLX-LM  (pip package: load / run / quantize / fine-tune)
   │
MLX  (Apple's Metal / Neural-Engine array framework, unified memory)
```

The one fact that connects everything: the server exposes **whatever model is
loaded under the alias `default_model`** on `http://127.0.0.1:8080/v1`.

There is a **second runtime path** for OptiQ-quantized models (mixed 4/8-bit per
layer with an MTP sidecar): stock `mlx_lm.server` can't load them, so the `optiq`
package registers the architecture and the server launches via
`python -c "import optiq; from mlx_lm.server import main; main()"`. This is gated
by `ModelProfile.requiresOptiQ` in `ServerController` and `OPTIQ_MODELS` in
`start_server.sh`; `setup.sh` and the app both install `mlx-optiq`.

There is a **third registration path** for Qwen4 (`model_type: qwen4_moe`): no
released mlx-lm ships that architecture (upstream PR ml-explore/mlx-lm#2140 is
still open), so the vendored `mlx_qwen4/` package (that PR's `qwen4_exp` extension
+ QSA Metal kernel, MIT, adapted for released mlx-lm's import layout) is
registered **in memory** at launch — `python -c "…mlx_qwen4.register(); from
mlx_lm.server import main; main()"` — the same hand-off as OptiQ. Nothing in
site-packages is modified; a release that remaps `qwen4_moe` natively takes
precedence. Gated by `ModelProfile.requiresQwen4` / `QWEN4_MODELS`; the app
bundles `mlx_qwen4/` as a resource (folder reference in the Xcode project), the
CLI uses the repo-root copy. oMLX ≥ 0.8.5 runs Qwen4 natively. The oQ-e/affine8
Qwen4 builds (and some third-party converts) ship a remote-code tokenizer —
`ModelProfile.requiresTrustRemoteCode` / `TRUST_REMOTE_CODE_MODELS` add
`--trust-remote-code`, and both installers install `tiktoken` for it. Qwen4's
hybrid caches (CacheList/ArraysCache) can't be trimmed, so prompt-cache reuse
doesn't apply on the MLX backend; `--kv-bits` is a harmless no-op for them.

## Backends (MLX vs oMLX vs oMLX-M5 vs Kaggle)

The server runs **one backend at a time** (`ServerController.Backend`). MLX is the
default; oMLX, its M5 profile, and Kaggle are opt-in.

- **`.mlx`** — `mlx_lm.server` on port `8080`, no API key, model served as the
  fixed alias `default_model`. Everything else in this file assumes this backend.
- **`.omlx`** — a separate inference runtime (`omlx serve`) on port `8000` with its
  own API key. Install via `brew tap jundot/omlx https://github.com/jundot/omlx &&
  brew install jundot/omlx/omlx` (or the DMG from github.com/jundot/omlx/releases);
  the CLI resolves to `~/.omlx/bin/omlx` or `/opt/homebrew/bin/omlx`
  (`resolveOMLXCLI()`, `installOMLX()`, `checkOMLXRuntime()`).
- **`.omlxM5`** — the same oMLX binary with the Neural-Accelerator (NAX) kernels
  **on**; gated to Apple M5 + macOS 26.2+ (`isM5Chip` && `isMacOS26_2OrLater`),
  otherwise it downgrades to `.omlx`. `.omlx` sets `OMLX_QWEN35_QMM_NAX=0` (the
  kill switch) for a deterministic cross-chip baseline; `.omlxM5` leaves it unset.
- **`.kaggle`** (experimental) — a local **adapter subprocess** on port `8001`, no
  API key in client configs, that drives a private Kaggle notebook session (free-tier
  GPUs). Same shared lifecycle as the other backends — never a second controller.
  See the Kaggle rules below and `docs/Kaggle-Implementation-Research/PLAN.md`.

### oMLX architecture rules (must not break)

- **Port 8000, own API key, isolated state.** oMLX binds `127.0.0.1:8000` (MLX stays
  on `8080`). It authenticates with a per-install key created once by
  `omlxAPIKeyOrCreate()` and passed as `OMLX_API_KEY`; state lives under
  `OMLX_BASE_PATH` = `~/Library/Application Support/MLXServer/omlx`
  (`Self.omlxStateDir`), models under `<state>/models`. Every oMLX client config
  (OpenCode / LiteLLM) must carry that key (`Backend.requiresAPIKey`).
- **Model ids use `--`, not `/`.** oMLX's catalog spells `mlx-community/Qwen3.5-35B`
  as `mlx-community--Qwen3.5-35B`. The app keeps the client-facing key stable as
  `default_model` (`modelAlias`) and puts the `--` id in `apiModelID` / `modelID`.
  Never send a `/` id to oMLX or a `--` id to MLX.
- **Memory guard is on by default (`balanced`).** Unlike MLX (mmap'd weights
  over-commit and load anyway), oMLX hard-refuses a model that doesn't fit the
  Mac's *currently-free* RAM (HTTP `507 … does not fit`). The tier is
  `--memory-guard {off,safe,balanced,aggressive}`, surfaced as
  `ServerController.omlxMemoryGuard` (`MemoryGuardTier`) and `MEMORY_GUARD` in
  `start_server.sh`. Keep `balanced` the default; `off` can take the whole machine
  down, so never set it without surfacing the risk.
- **Launch shape.** `omlx serve --host 127.0.0.1 --port 8000 --model-dir
  <state>/models --headless --paged-ssd-cache-max-size 20GB --memory-guard <tier>`,
  with `OMLX_BASE_PATH` + `OMLX_API_KEY` set and all inherited `OMLX_*` / `PYTHON*`
  stripped from the env (isolation from any other oMLX install).
- **Switching backends rewrites client configs.** `switchBackend(to:)` re-points
  OpenCode / Claude Code to the new port + key and refreshes `activePort`
  (MLX → the user's `port`, oMLX/oMLX-M5 → 8000, Kaggle → 8001). MLX is always the
  safe fallback for a missing/invalid stored backend (`resolveBackend`).

### Kaggle architecture rules (must not break)

- **Adapter subprocess, one controller.** `.kaggle` launches
  `<kaggle-venv>/bin/python -m kaggle_adapter --port 8001 --state <state-dir>`
  from the same `start()`; stop/exit-confirmation/health-poll/config-writers are
  reused unchanged. Never fork a second controller. The adapter source of truth
  is the repo's `kaggle_adapter/` (bundled as an app resource; copied to
  `<state>/runtime/` at install). State dir:
  `~/Library/Application Support/MLXServer/kaggle` (shared app + CLI).
- **Port 8001, key-less local contract.** Client configs stay key-less like MLX
  (`requiresAPIKey == false`); the adapter authenticates to Kaggle itself from the
  Keychain (`com.mlserver.kaggle` / `api-token`) — never secrets in argv, files,
  or logs (redaction scrubber in `log.py`).
- **Remote models never enter `availableModels`.** The manifest
  (`kaggle_adapter/manifests/models.json`, Qwen3-4B/8B/14B) is a separate list
  persisted via `Keys.kaggleModel`; upstream Transformers repos must never reach
  the MLX/oMLX launch paths or be downloaded locally.
- **Local gates skipped, remote gates apply.** `memorySafetyBlock()` and
  `modelIsCached` are skipped for `.kaggle`; the adapter gates on install/auth/
  quota/manifest instead, and does a VRAM preflight before `load_model`.
- **Quota hard stop defaults ON.** Rolling 7-day UTC ledger (`usage.json`), 30 h
  cap configurable, 80/95 % warnings, `QUOTA_EXHAUSTED` refuses provisioning at
  the cap. Crash-idempotent; CLI and GUI read the same `QuotaTracker.summary`.
- **AUP gate is mandatory.** `Keys.kaggleAUPAcknowledged` must be true before the
  first remote request (`start()` hard-blocks otherwise); disclosure text in
  `ServerController.kaggleAUPDisclosure`.
- **No fake streaming, no silent fallback.** File-poll is batch-only:
  `stream=true` → `FEATURE_UNSUPPORTED`, and the GUI states Claude Code is
  unavailable. Failed Kaggle requests surface `KAGGLE_*` errors — never rerouted
  to MLX (or vice versa). Jupyter transport stays gated on live verification L4.
- **Orphan sweep.** `killAllServers()` matches `python.* -m kaggle_adapter`;
  SIGTERM triggers a best-effort `cancel_notebook_session` so a quit never leaves
  a session burning quota.

## Repo layout

- `MLXServer/` — the **product**: a native macOS menu-bar app (Swift/SwiftUI).
  - `MLXServer/MLXServer/ServerController.swift` — owns the `mlx_lm.server` and
    LiteLLM-bridge subprocesses, the model list, settings, and the memory-safety guard.
  - `MLXServer/MLXServer/ContentView.swift` — the SwiftUI control panel.
  - `MLXServer/MLXServer/MLXServerApp.swift` — app entry / menu-bar lifecycle.
  - `MLXServer/MLXServer.xcodeproj` — the Xcode project.
  - `MLXServer/build/` — (gitignored) build products, signed `.app`, and release `.zip`.
- `setup.sh` — one-command terminal setup: check/install prerequisites, download a model, write OpenCode + Claude Code configs.
- `kaggle.sh` — Kaggle backend companion CLI (setup / auth / doctor / models / status / repair / uninstall).
- `kaggle_adapter/` — the Kaggle adapter package (local OpenAI front, MCP client, session lifecycle, transports, quota ledger, Keychain auth) + `manifests/models.json`; `runtime/` holds the notebook-side inference runtime; `notebooks/inference-template.ipynb` is generated from it.
- `install.sh` — one-line `curl | bash` installer: fetches the latest GitHub release and installs `MLXServer.app` via curl/ditto, so no Gatekeeper quarantine (version-agnostic; README points at `main/install.sh`).
- `start_server.sh` — terminal launcher for `mlx_lm.server` (KV-cache + sampling fixes).
- `mlx_qwen4/` — vendored Qwen4 (`qwen4_moe`) architecture support for released
  mlx-lm (PR ml-explore/mlx-lm#2140 + the QSA kernel, MIT); registered in memory
  at launch by the app (bundled resource) and `start_server.sh`. See its README.
- `claude-local.sh` — launches Claude Code pointed at the local LiteLLM bridge.
- `litellm-mlx.yaml` — LiteLLM config translating Anthropic → OpenAI for the bridge.
- `.venv-litellm/` — (gitignored) isolated venv for `litellm[proxy]`.
- `README.md` — full user docs. `CHANGELOG.md` — release history.

## Two ways to run it

1. **Menu-bar app (recommended):** build `MLXServer/`, run it, click **Start**. It
   installs mlx-lm (and mlx-optiq, for OptiQ models), downloads the model, writes
   OpenCode + Claude Code config, and starts the server + bridge.
2. **Terminal:** `./setup.sh` installs the prerequisites and downloads a model,
   then `./start_server.sh` (server on 8080; `--backend omlx` for the oMLX runtime
   on 8000); for Claude Code:
   `.venv-litellm/bin/litellm --config litellm-mlx.yaml --host 127.0.0.1 --port 4001`
   and `./claude-local.sh`.

## Models & capability classification

`ServerController.availableModels` is the single source of truth for the picker
(84 models). Every model is classified by a **primary capability tag**, which must
be the *first* entry in its `highlights` array, plus optional modifiers. The tag
vocabulary is fixed — don't invent new primary tags without updating this file,
`README.md`, and `MLXServer/README.md` together.

| Primary tag | Meaning |
|---|---|
| `Agent` | agentic / tool-calling oriented |
| `Code` | strong code generation |
| `Chat` | general assistant / generation |
| `Reasoning` | extended reasoning / thinking |
| `Pentesting` | security / offensive |
| `Uncensored` | reduced-refusal (safety training removed) |

Modifier tags (add after the primary tag when true): `OptiQ` (requires the
`mlx-optiq` runtime), `Distill` (community distill, oQe quant). There is **no
`Vision` tag** — image input isn't served (see below).

**Every model is served with full tool/agent capability — nothing is blocked.**
The OpenCode config writes `"tools": true` for every model, and no model carries an
`agentNote` restriction. The user is responsible for how each model is used. A model
whose tool-call format differs from the server's Qwen parser (e.g. the Qwen3-Coder
line, `Qwen2.5-Coder`) or that ships no chat template may not *reliably* round-trip
tool calls — that is a model limitation, not a restriction this app imposes.

**No model serves image input — every model is text-only.** `mlx_lm.server`'s
image-processor registry (`mlx_lm/processors/__init__.py` → `PROCESSORS`) only
implements `muse_spark`, so `load_processor()` returns `None` for every model here,
`keep_images` is `False`, and an `image_url` content part raises
`ValueError("Only 'text' content type is supported.")`. Several models declare a
`vision_config` and carry vision-tower weights, but that is *latent* — it does not
work end-to-end through mlx-lm today. Do **not** label any model `Vision`, and keep
the OpenCode config text-only (`modalities` / `attachment` in `opencode.jsonc`). If
mlx-lm later gains image processors for `qwen3_5` / `gemma4` / `mistral3`, revisit.

### How to add a model (do all of these, or the picker lies to users)

0. **Verify the model is MLX-compatible first.** Only add an MLX-format repo that
   `mlx_lm.server` (or the OptiQ runtime) actually loads — `mlx-community/*`-style
   `.safetensors` shards plus a `config.json` with an MLX `quantization` dict and a
   `model_type` mlx-lm supports. Never add a raw GGUF or Transformers/PyTorch-only
   model — it won't load here and lies to users. Check
   `GET https://huggingface.co/api/models/{repo}` and its `config.json` first.
   **Also read the model card (`README.md`) and its front-matter tags** — they state
   the model's real capability (tool-use / agentic, cybersecurity, thinking, param
   count, documented context) and any special requirements (e.g. "always run with
   thinking enabled"). The card is authoritative over `config.json` when they
   disagree.

1. Add one `ModelOption` to `ServerController.availableModels`.
2. Set `profile` correctly:
   - `maxContext` = the model's `max_position_embeddings`, **cross-checked against
     the model card's documented context**. `max_position_embeddings` may live at
     the top level *or* under `text_config` (multimodal models), and can be a
     misleading RoPE ceiling — e.g. Spark2.5's config says 1,048,576 while its card
     documents 131,072 native. Use the card's native context when they disagree.
   - `thinking` = `ThinkingMode`, one of `.toggleable` / `.none` / `.alwaysOn`,
     set by checking the model's chat template (often a **separate
     `chat_template.jinja` file**, not `config.json` / `tokenizer_config.json`):
       * `.toggleable` — the template accepts an `enable_thinking` argument and
         mlx-lm extracts the reasoning cleanly via `<think>`/`</think>` (Qwen3
         family, GLM-4.7, Ornith, …). Only these go in `THINKING_MODELS`
         (`start_server.sh`) and `MODELS_THINK=yes` (`setup.sh`).
       * `.alwaysOn` — the model always reasons with no off switch (DeepSeek-R1,
         GPT-OSS); no `enable_thinking` arg is passed.
       * `.none` — no thinking channel; no `enable_thinking` arg is passed.
     Passing the flag to a `.none`/`.alwaysOn` model is harmless but meaningless;
     *missing* a `.toggleable` is the real bug — its template defaults to
     thinking *on* when the flag is absent, so the model silently reasons every
     turn (wasted tokens) while the app claims "no thinking mode".
   - `weightGB` = **decimal GB = safetensors bytes ÷ 1e9**. Do **not** use the HF
     `safetensors.total` field (unreliable — it under-reports). Read real file sizes
     from `GET https://huggingface.co/api/models/{repo}/tree/main`.
   - `rotatingKVCache: true` for Gemma 4 / Ministral 3 / Llama 3.2 / GPT-OSS
     (they have no quantized KV form, so `--kv-bits` must be skipped).
   - `requiresOptiQ: true` for OptiQ-quantized models.
   - `requiresQwen4: true` for Qwen4 (`qwen4_moe`) checkpoints — they launch via
     the vendored `mlx_qwen4` registration on the MLX backend (oMLX ≥ 0.8.5 runs
     them natively). Also add them to `QWEN4_MODELS` in `start_server.sh`.
   - `requiresTrustRemoteCode: true` when the repo's tokenizer_config.json has
     an `auto_map` (custom remote-code tokenizer) — adds `--trust-remote-code`;
     mirror in `TRUST_REMOTE_CODE_MODELS`. The tokenizer needs `tiktoken`.
3. Classify: first `highlight` = one of the six primary tags. Do **not** add a
   `Vision` tag — image input isn't served (see above). Add `Distill` / `OptiQ` as
   applicable.
4. Do **not** set `agentNote` — no model is blocked from tool/agent use; the field
   stays `nil` for every model. Record any special requirement (e.g. "enable
   thinking; degrades severely without it") in `summary` instead.
5. Keep `summary` to one sentence stating the capability. `summary` and the first
   `highlight` (the primary tag) are the model's **description + tag**, surfaced in
   *both* the macOS app and the CLI picker — the two must stay in sync (step 6).
6. Mirror the model into `setup.sh` (**all 7 parallel arrays**: `MODELS_REPO`,
   `MODELS_NAME`, `MODELS_CTX`, `MODELS_WGT`, `MODELS_THINK`, **`MODELS_TAG`** =
   `highlights[0]`, **`MODELS_DESC`** = `summary`), `start_server.sh`
   (`THINKING_MODELS`; `OPTIQ_MODELS` or the rotating-KV list as needed), and the
   `README.md` model table (keep its "Agent" column accurate). The description and
   tags are a **standard, non-optional step** — a model added to the app but not to
   `MODELS_TAG` / `MODELS_DESC` shows up in the CLI with no tag or description.

## Critical invariants (do not violate)

- **Only add MLX-compatible models.** Every model in `availableModels` must be an
  MLX-format repo that `mlx_lm.server` (or the OptiQ runtime, or the vendored
  `mlx_qwen4` registration for Qwen4) actually loads —
  `mlx-community/*` safetensors with an MLX `quantization` dict, never a GGUF or
  Transformers/PyTorch-only repo. Verify before adding (see "How to add a model",
  step 0).
- **Memory safety / whole-machine OOM.** The 35B model combined with "Allow
  concurrent requests" (full-precision KV cache, no byte cap) can exhaust the
  *entire Mac's* unified memory and take the whole machine down — not just the
  server. The app
  enforces this in `ServerController`: `concurrentRequestsSafe` requires
  `model.weightGB <= physicalRAMGB / 4`; `start()` hard-blocks otherwise, the
  toggle is disabled for too-large models, and launching auto-clamps the setting.
  `memorySafetyBlock()` also hard-blocks a model whose weights exceed total RAM
  (any backend) or ~90% of total RAM on the MLX backend (Metal can't materialize
  the weights alongside macOS — `mx.eval` OOMs at load); oMLX is exempt from the
  90% rule (SSD n-gram offload + its own memory guard). Keep this guard intact.
- **KV-cache quantization is load-bearing.** The 35B needs `--kv-bits 4`
  (+ `--max-tokens 8192`) to fit in unified memory. Full-precision KV OOMs on
  long agent prompts.
- **LiteLLM lives in its own venv** (`.venv-litellm`): it pins `tokenizers==0.22.2`
  while mlx-lm's transformers needs `>=0.23.1`.
- **Ports.** MLX server = `8080`; oMLX server = `8000`; Kaggle adapter = `8001`;
  LiteLLM bridge = `4001`
  (NOT 4000 — that's commonly taken by another LiteLLM instance).
- **No duplicated backend code.** The MLX (default) and oMLX (opt-in) backend
  paths share one implementation of common lifecycle logic — process-tree
  stop/exit confirmation, health polling, client-config writing, the memory
  guard, port checks — parameterized per backend, never copy-pasted into a
  second controller. A refactor to enable sharing is allowed, but only after a
  written analysis (what is duplicated, why the current shape blocks sharing,
  the blast radius, what must stay byte-identical); do not refactor for its
  own sake.
- **Orphaned-server recovery + single instance.** A crash / force-quit must never
  leave a stale `mlx_lm.server` or LiteLLM bridge running. `main.swift` holds a
  `flock` single-instance lock (kernel-released on exit, even a crash), so a
  duplicate launch exits before it can sweep the running instance's server. On
  relaunch and before `start()`, `killAllServers()` sweeps any `mlx_lm.server` /
  `litellm-mlx.yaml` process — matched by **command line**, so it also catches the
  OptiQ `python -c "import optiq; from mlx_lm.server import main; main()"` path —
  and clean quit runs `stopSynchronouslyForQuit()`. Keep this sweep before start,
  and never match by port alone: a stale server on a different port must still be
  reclaimed.
- **Thinking mode stays off by default** (and that's fine). mlx-lm ≥ 0.32 keeps
  the answer clean when thinking is on — it emits the reasoning in a separate
  `reasoning` field, not inline — so OpenCode (reads `reasoning`/`reasoning_content`
  directly) and Claude Code (LiteLLM maps `reasoning` → `reasoning_content`) both
  still get a clean answer. It just costs extra reasoning tokens per turn, so keep
  it off unless you want the longer reasoning pass.
- **OpenCode `limit.output` must match the server's max tokens** (8192). OpenCode
  otherwise hard-codes 32000 and can wedge the single generation thread.
- **Client-config backward compatibility (OpenCode / Claude Code / LiteLLM).** Every
  setting the app writes into a client config file — `~/.config/opencode/opencode.jsonc`,
  `~/.config/mlx-local/claude-code.env`, `~/.config/mlx-local/litellm-mlx.yaml` — must
  keep working across app updates, not just on first install:
  - **Re-synced on every launch** (and on model / context / max-tokens change) via
    `autoSyncOpenCodeConfig` / `autoSyncClaudeCodeConfig`, so a changed default or a new
    field in a later version applies to existing configs without re-running setup.
  - **Merged, never clobbered**: the OpenCode write replaces only its own `mlx` provider
    entry (`mergedOpenCodeConfig`) and keeps the user's other providers / MCP servers /
    agent settings; the Claude/LiteLLM profiles are app-owned and regenerated whole.
  - **Backwards-compatible across shape changes**: the app writes its *full current* entry
    (and re-detects OpenCode v1 vs v2), so a config written by an older app version is
    upgraded in place — never leave a stale field or the wrong provider shape behind.
  - **Warn on mismatch + a manual or automatic fix**: a port change surfaces as a mismatch
    (`.portMismatch` / `claudeCodeProfilePortMismatch` / `litellmConfigPortMismatch`) for
    the user to fix with "Set up"/"Update", while model/context/output changes auto-sync
    silently. Any new client-facing setting must plug into this same check + sync + warn flow.
- **Sampling params matter.** `mlx_lm.server` ignores `generation_config.json` and
  defaults to greedy decoding with no repetition penalty → repetition loops. The
  scripts/app set `--temp 0.2 --top-p 0.8 --top-k 20`.
- **Prompt cache must be sized ~2× the system prompt** (`--prompt-cache-bytes`,
  Model settings). Claude Code's ~85k-token system prompt quantizes to ~6 GB,
  which fills the 6 GB default and defeats caching (`system: 0 sequences`). See
  [Agent recommendations](#agent-recommendations-which-agent-for-which-job).
- **Every release ships the Gatekeeper unblock.** The `.app` is ad-hoc signed
  only (no Apple Developer ID, not notarized), so a downloaded copy is blocked on
  first launch. **Every** release — no exceptions — must include the one-line
  unblock in **both** the GitHub release notes and the README's "Use the menu-bar
  app" section:

      /usr/bin/xattr -cr /Applications/MLXServer.app

  Use the full `/usr/bin/xattr` path — Anaconda's `xattr` (when it shadows on
  `PATH`) has no `-r` flag and fails with "option -r not recognized". See
  [Build & release](#build--release).
- **Every release ships the one-line installer.** `install.sh` on `main` fetches
  the latest release dynamically (no version hardcoded), so the Gatekeeper-free
  install path is version-agnostic and never needs a version bump. **Every**
  release — no exceptions — must keep the README and the GitHub release notes
  pointing at this one-liner, and must keep `install.sh` at the repo root on the
  default branch:

      curl -fsSL https://raw.githubusercontent.com/spyroskotsakis/mac-mlx-agent/main/install.sh | bash

  Never rename/move `install.sh` or change the default branch without updating
  every place this URL is referenced.
- **No Claude Code / AI-assistant attribution anywhere.** This project is
  human-authored and carries **no** Claude Code attribution — not in files, the
  README, the CHANGELOG, GitHub release notes, **and not in git commit messages**.
  Never add:
    - a `Co-Authored-By: Claude Code <…>` trailer to a commit,
    - a `🤖 Generated with [Claude Code](…)` footer to release notes or docs,
    - or any other AI-assistant generation/attribution line.
  If one slips in, strip it from every file, commit, and release that has it.
  (This forbids *attribution markers* only: the words "Claude Code" still appear
  throughout as the name of a supported agent — that's a product reference, not
  attribution, and stays.)

## Agent recommendations (which agent for which job)

The local model can drive several agents, but they are **not interchangeable**:
their prompt sizes differ by ~10×, which decides speed and whether the prompt
cache works at all.

| Agent | Prompt / turn | Speed (35B, Apple Silicon) | Verdict |
|---|---|---|---|
| **OpenCode** | small (a few k tokens) | fast — prompt caches well | **Recommended for local agent work.** |
| **Xcode (via OpenCode `acp`)** | small | fast | Same OpenCode path. |
| **Claude Code** | ~85k-token system prompt (built-in tools + every MCP server + every skill) | slow — 6–8 min/turn, cache can't help | Occasional use only; trim MCP/skills first. |
| **curl / OpenAI SDK** | tiny | fast | Quick smoke test or a script. |

Why Claude Code is slow here: it resends its full ~85k-token system prompt on
every message, and that prompt's 4-bit KV cache is ~6 GB — exactly the size of
the default `--prompt-cache-bytes 6GB` cap. The cache therefore can't hold the
system prompt twice (stored copy + in-flight copy), the server log shows
`system: 0 sequences`, and every turn re-prefills the whole prompt. OpenCode's
small prompt caches fine.

To make Claude Code usable (if you need it):
1. **Trim MCP servers/skills** — they are the main system-prompt bloat. For local
   work you usually need zero or one of them. Disable the rest
   (`claude mcp remove <name>`, or scope them off for this project).
2. **Keep Thinking mode off** and **Max tokens at 8192** (the app defaults).
3. **Raise `--prompt-cache-bytes`** (Model settings → Prompt cache) to ~2× your
   system prompt if the Mac has spare RAM — but shrinking the prompt is the
   better fix, since a 35B model already leaves little RAM free.
4. Or just use **OpenCode**, the recommended local agent.

## Build & release

```bash
cd MLXServer
xcodebuild -project MLXServer.xcodeproj -scheme MLXServer \
  -configuration Release -destination 'platform=macOS' \
  SYMROOT="$PWD/build" CODE_SIGNING_ALLOWED=NO build
codesign --force --deep --sign - build/Release/MLXServer.app   # ad-hoc sign
ditto -c -k --keepParent build/Release/MLXServer.app \
  build/MLXServer-<version>-macos.zip
```

The signed `.app` lands in `MLXServer/build/Release/`, the zip in `MLXServer/build/`.
Version/build are the Xcode target's `CFBundleShortVersionString` / `CFBundleVersion`
(check `MLXServer/MLXServer.xcodeproj` or the built Info.plist).

### First-launch Gatekeeper note (required in every release)

The `.app` is **ad-hoc signed only** — no Apple Developer ID, not notarized — so a
downloaded copy is blocked on first launch by macOS Gatekeeper (*"Apple could not
verify MLXServer is free of malware…"*). This is expected and **cannot be fixed in
code**: the browser stamps the downloaded zip with `com.apple.quarantine`, and only
an Apple Developer ID + notarization (a paid account) removes the block. So **every
release must ship the one-line unblock**, in *both* the GitHub release notes and the
README's "Use the menu-bar app" section:

    /usr/bin/xattr -cr /Applications/MLXServer.app

Use the full `/usr/bin/xattr` path — Anaconda's `xattr` (when it shadows on `PATH`)
has no `-r` flag and fails with "option -r not recognized". Clearing
`com.apple.quarantine` once per downloaded copy is all that's needed; a locally
built `.app` carries no quarantine flag and opens without this step.

### One-line installer (required in every release)

Every release must also ship the **one-line installer** — the Gatekeeper-free
install path. It works because `curl` + `ditto` don't stamp `com.apple.quarantine`
(unlike a browser download), so the app opens with no `xattr` step at all.
`install.sh` fetches the *latest* release via the GitHub API, so this URL is
version-agnostic and never needs a version bump:

    curl -fsSL https://raw.githubusercontent.com/spyroskotsakis/mac-mlx-agent/main/install.sh | bash

Keep `install.sh` at the repo root on the default branch (`main`); the release
notes must include this one-liner alongside the Gatekeeper unblock above.

## Key endpoints (when running)

- `GET  http://127.0.0.1:8080/v1/models` — MLX server health / cached models.
- `POST http://127.0.0.1:8080/v1/chat/completions` — MLX OpenAI chat + tool calling.
- `GET  http://127.0.0.1:8000/v1/models` — oMLX server health (oMLX backend, API key required).
- `POST http://127.0.0.1:8000/v1/chat/completions` — oMLX OpenAI chat + tool calling.
- `POST http://127.0.0.1:4001/v1/messages` — LiteLLM bridge (Anthropic API for Claude Code).
