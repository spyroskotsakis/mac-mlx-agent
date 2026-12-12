# Changelog

All notable changes to this project are documented here, grouped by release.
Versions follow [Semantic Versioning](https://semver.org) (`MAJOR.MINOR.PATCH`).
The version is bumped in `MLXServer/MLXServer.xcodeproj` (`MARKETING_VERSION`) and
tagged in git (`vX.Y.Z`); each tag has a matching GitHub release with the built
app attached.

## [Unreleased]

### Added

- **Kaggle backend (experimental, opt-in).** A third inference backend alongside MLX
  (default) and oMLX: a local adapter subprocess on `127.0.0.1:8001` exposes the same
  OpenAI-compatible contract and drives a private Kaggle notebook session on free-tier
  GPUs. `Backend.kaggle` in the app picker, `--backend kaggle` in `setup.sh` /
  `start_server.sh`, and a new `kaggle.sh` (setup / auth / doctor / models / status /
  repair / uninstall). Remote models come from a separate manifest (Qwen3-4B/8B/14B) —
  never the local MLX list, never downloaded to the Mac. Credentials live only in the
  macOS Keychain; a mandatory AUP/privacy disclosure gates first use.
- **GPU quota tracking (CLI + GUI).** A local rolling-7-day ledger of session GPU time
  and per-request tokens: configurable 30 h/week cap, 80 %/95 % warnings, hard stop
  (default on) refusing new sessions at the cap, crash-idempotent accounting, and a
  "Verify on Kaggle" reconciliation link. The app's quota ring and `kaggle.sh status`
  read the same tracker, so the numbers always agree.
- **Reasoning/tool contract parity.** The adapter reproduces mlx-lm's separate
  `reasoning` field and OpenAI tool-call shape (Anthropic `input_schema` tools converted
  both directions), so OpenCode and the LiteLLM bridge work unchanged.
- **Streaming honesty.** The verified file-poll transport is batch-only: `stream=true`
  is refused (never faked), and the app states Claude Code is unavailable on that path.
  A Jupyter transport with genuine streaming is gated on live verification (L4).

### Notes

- MLX remains the default everywhere; local backends are byte-identical in behavior
  (regression-verified). Live Kaggle session/inference steps require the operator's
  account and are tracked as gates L1–L4 in `docs/Kaggle-Implementation-Research/PLAN.md`.

## [1.35.1] — 2026-12-11

### Added

- **Qwen4 setup UX completes the OptiQ pattern.** Models with a remote-code
  tokenizer (the Qwen4 oQ-e/affine8 builds and three third-party converts) now
  get their own **tiktoken** requirements row in the app — health probe,
  one-click Install, and a "How to install tiktoken" fold-out — shown only when
  such a model is selected, exactly like the mlx-optiq row for OptiQ models.
  `isReady` / the setup guide account for it, and `setup.sh --check` reports
  tiktoken status alongside mlx-optiq.

## [1.35.0] — 2026-12-11

### Added

- **MLX pre-flight memory warning + load-fit hard block.** When the selected
  model's weights are close to the Mac's total RAM (> 75%), the Model section
  warns before Start that Metal may fail to load it with "Insufficient Memory".
  On the MLX backend, weights above ~90% of total RAM are now hard-blocked at
  Start (the failure mode hit when a 35 GB Qwen4 4-bit build is started on a
  36 GB Mac — `mx.eval` OOMs at load and every request 404s); the block points
  at a smaller quant. oMLX is exempt (SSD n-gram offload + its own memory
  guard). Mirrors the existing concurrent-requests safety block.
- **Qwen4 support — 32 new models (84 total), on both backends.** Added the full
  `mlx-community` Qwen4-35B-A3B set (3/4/6/8-bit, text-only conversions, the oQ
  mixed-precision builds with MTP, Uncensored v2, and the Huihui abliterated oQ
  builds) plus 10 verified third-party uncensored/abliterated Qwen4 converts
  (AtomicChat AD 4/3/2-bit, nokeepai Unbound, hletrd, alexcovo OBLITERATED,
  Studio-Research-M1, Chungulus, Shiftedx, benthecarman). All are 35B MoE (3B active) + 20B n-gram
  embedding with native 1M context and toggleable thinking.
  - **MLX backend:** no released mlx-lm ships `qwen4_moe` yet (upstream PR
    ml-explore/mlx-lm#2140 is open), so the app and `start_server.sh` launch Qwen4
    through the new vendored [`mlx_qwen4/`](mlx_qwen4/README.md) registration —
    the same in-memory hand-off as OptiQ, bundled as an app resource. Nothing in
    site-packages is modified; a future mlx-lm release with native support takes
    precedence. Verified end-to-end (chat, thinking on/off, tool-call round-trips).
  - **oMLX backend:** requires oMLX ≥ 0.8.5 (Qwen4 support landed there); models
    are discovered from the shared HuggingFace cache. Verified end-to-end.
  - The oQ-e/affine8 builds and three third-party converts ship a remote-code
    tokenizer: new `requiresTrustRemoteCode` profile flag / `TRUST_REMOTE_CODE_MODELS`
    pass `--trust-remote-code` automatically; `tiktoken` added to both installers.
  - New `requiresQwen4` profile flag / `QWEN4_MODELS` list select the registration
    launch path. Known limitation: prompt-cache reuse is unavailable for Qwen4 on
    the MLX backend (hybrid linear-attention state can't be trimmed).

### Fixed

- **OpenCode config check misread other providers' ports.** The "points at port
  X, not Y" check scanned the whole config file for the first local URL, so a
  user's own provider on another local port (e.g. an OAuth proxy on 8865) made
  the check report a permanent mismatch — "Update" rewrote the app's `mlx`
  entry correctly but the warning never cleared, and auto-sync stayed skipped.
  The check now inspects only the app's own `mlx` provider entry (v1 `provider`
  and v2 `providers` shapes), keeping the whole-file scan as a fallback for
  hand-written or unparseable (commented JSONC) configs.
- **`start_server.sh` thinking list entries.** Six `THINKING_MODELS` entries had
  trailing commas inside the bash array strings (SmolLM3, Apertus, Ornith,
  GLM-4.7-Flash and its two reduced-refusal variants), so the `enable_thinking`
  flag was silently never passed for them. Removed the commas.

## [1.34.2] — 2026-11-27

### Added

- **oMLX memory-guard control + pre-flight warning.** oMLX's memory guard hard-refuses a
  model that doesn't fit the Mac's currently-free RAM (a `507 … does not fit` in the log),
  where MLX's mmap'd weights over-commit and load anyway. There's now a
  **Memory guard** setting in Advanced (oMLX backends only — Off / Safe / Balanced /
  Aggressive, passed as `--memory-guard`), and a warning next to the backend picker when the
  selected model is over roughly half the Mac's RAM. `start_server.sh` also accepts
  `MEMORY_GUARD` (default `balanced`).

## [1.34.1] — 2026-11-27

### Added

- **oMLX install button + manual instructions.** The app's Requirements now offer an
  **Install** button for oMLX (Homebrew `brew tap jundot/omlx && brew install jundot/omlx/omlx`),
  plus a "How to install oMLX" manual path (Homebrew command + DMG link), mirroring the other
  prerequisites. This is the step M5 users hit when oMLX wasn't installed yet.

### Fixed

- **CLI backend output.** `setup.sh` now documents `--backend`, prints the manual oMLX install
  command in `--check`, and its next-steps show the correct port + `--backend` flag for the
  active backend. `start_server.sh` prints a backend-aware banner (oMLX on port `8000` with the
  `--` model-id separator) so the smoke test matches the running backend.

## [1.34.0] — 2026-11-27

### Added

- **Second inference backend (oMLX).** An opt-in oMLX runtime next to MLX, in both the
  macOS app and the CLI. MLX stays the default everywhere; oMLX runs on its own port
  (`8000`) with its own API key and isolated environment. Switching rewrites the OpenCode
  and Claude Code (LiteLLM) configs to the active backend, keeping the `default_model`
  key stable while routing the API model id under the hood. An **oMLX (M5 optimized)**
  launch profile is offered on Apple M5 Macs (macOS 26.2+), gated on the chip. Install via
  `./setup.sh --backend omlx`; select in the app's Backend picker or
  `./start_server.sh --backend omlx`.

## [1.33.2] — 2026-11-26

### Added

- **Connect tab — third-party app essentials.** Added a copyable API key and the
  current context window / max output, so any OpenAI-compatible third-party app
  can be configured directly from the Connect tab.

## [1.33.1] — 2026-11-26

### Added

- **Clickable info popovers for Context window and KV-cache bits.** The Model
  settings now show an "i" badge next to **Context window** and **KV-cache
  bits** that expands a decision guide — what to change when output quality is
  off, when memory runs out, or when you want maximum context/quality — so the
  two memory levers are self-explanatory in the app.

## [1.33.0] — 2026-11-26

### Added

- **Per-model thinking mode (`ThinkingMode`).** The boolean `thinkingSupported`
  flag is now a `ThinkingMode` enum — `.toggleable` (Qwen3/GLM/Ornith/Frost-style
  `enable_thinking`), `.alwaysOn` (DeepSeek-R1, GPT-OSS), and `.none` — so each
  model's thinking behavior is explicit and the UI explains all three.

- **Configurable KV-cache bits.** Model settings now expose a KV-cache
  quantization picker (2/4/6/8-bit, or off = full precision), defaulting to the
  safe 4-bit (previously hard-coded). `start_server.sh` accepts `KV_BITS=0` for
  full precision.

- **Configurable prompt-cache sequence count.** The number of cached prompt/KV
  sequences (`--prompt-cache-size`) is now adjustable (default 10), alongside the
  byte cap.

- **Memory estimator + "Estimated footprint".** Model settings show an estimated
  total server footprint (weights + KV cache + prompt cache), and the
  context / max-tokens / KV-bits warnings now key off that estimate instead of
  weights alone — a small model at a huge native context no longer OOMs silently.

### Fixed

- **Thinking-mode misclassification.** Four models that accept `enable_thinking` —
  `ornith-ai/Ornith-1.5-35B-A3B-MLX-4bit` and the three GLM-4.7-Flash variants —
  were marked non-thinking; their templates default to thinking *on*, so they were
  silently reasoning every turn. Now `.toggleable`.

- **Thinking-mode output-token exhaustion.** A long reasoning pass shares the
  `max_tokens` budget with the answer, so complex tasks (e.g. OpenCode compaction)
  could leave the answer empty ("output token limit" error). The Thinking-mode
  warning now explains this; raise Max tokens to fix.

### Changed

- `CLAUDE.md` documents two new hard invariants: client-config backward
  compatibility, and orphaned-server recovery + single instance.

## [1.32.3] — 2026-11-25

### Added

- **Live Memory overview.** The app's Server tab now shows a **Memory** card — a
  stacked bar (model weights / server runtime / other / free) plus used/free/total
  and the server process's live footprint — with a color-coded pressure level.
  A new `./memory_status.sh` prints the same overview from the terminal.

## [1.32.2] — 2026-11-25

### Fixed

- **MPICH warning / server abort.** On Macs where Anaconda ships MPICH, MLX's
  startup MPI probe printed a scary "[mpi] … not Open MPI" warning and could
  abort `mlx_lm.server` (SIGABRT, status 6). The server now disables the probe by
  setting `MLX_MPI_LIBNAME` to a non-existent library — the app is single-machine
  and never uses MPI.

## [1.32.1] — 2026-11-25

### Fixed

- **Claude Code install command.** The app's "How to install Claude Code"
  fold-out and the prerequisite hints now use the official installer
  (`curl -fsSL https://claude.ai/install.sh | bash`) instead of the deprecated
  `npm install -g @anthropic-ai/claude-code`.

## [1.32.0] — 2026-11-25

### Fixed

- **Whole-machine GPU OOM panic on memory-tight models.** The 35B-class models
  advertised a 262K context window that, once filled by a long agent session,
  exhausted unified memory and panicked the GPU driver (`completeMemory() prepare
  count underflow` in `AGXG16X`/`IOGPUFamily`), taking the whole Mac down. The
  context the agent may send is now a client-side, RAM-aware setting with a safe
  default, so the KV cache stays inside RAM.

### Added

- **Adjustable context window.** The menu-bar app's **Model settings** now expose
  a **Context window** setting whose default is auto-sized to the Mac's RAM —
  32768 for a memory-tight model (weights > RAM/4, e.g. a 35B on 36 GB), up to
  64K/128K otherwise — clamped to each model's `maxContext`, with a warning when
  raised past the safe floor. `setup.sh` accepts `--context N` (plus a `CONTEXT`
  env var). This is the client-side lever that keeps the KV cache — and thus
  unified-memory use — inside the Mac's RAM, since `mlx_lm.server` has no
  server-side context cap.
- **Per-project OpenCode config.** `setup.sh --project-config --model <id>`
  writes a project-level `opencode.jsonc` into the directory it's run from (no
  install, no download), so each agent project controls and shows its own
  context, output, temperature, and top-p. Server-side values (KV bits, prompt
  cache, top-k, thinking) are listed in the file's header for visibility.
- **Configs self-sync on launch.** The app now re-writes the OpenCode + Claude
  Code configs on launch when they're already set up, so an upgrade applies the
  new RAM-aware context (and any model/output changes) automatically — no
  re-running "Set up OpenCode" needed.

## [1.31.0] — 2026-11-24

### Added

- **Downloaded-model badge in the CLI.** `setup.sh`'s model list now appends a
  `⬇ downloaded` marker to models already in the local HuggingFace cache, matching
  the badge the app's dropdown shows.

## [1.30.0] — 2026-11-24

### Added

- **Downloaded-model badge in the picker.** Models already in the local HuggingFace
  cache now show a small green down-arrow badge next to their name in the model
  dropdown, so you can tell at a glance which ones are downloaded.

## [1.29.0] — 2026-11-24

### Added

- **Apertus 8B Instruct (52 total).** Added `mlx-community/Apertus-8B-Instruct-2509-bf16`
  — Swiss AI's general assistant with tool calling and thinking, in BF16
  (16.11 GB, 64K context). Mirrored across the app, `setup.sh`, `start_server.sh`,
  and the README.

## [1.28.0] — 2026-11-24

### Added

- **Three new abliterated models (51 total).** Added
  `TheCluster/Qwen3.5-2B-Uncensored-HauhauCS-Aggressive-MLX-bf16` (strongly
  uncensored Qwen3.5-2B, BF16), `AITRADER/Jackrong-Qwen3.5-2B-Claude-Reasoning-abliterated-fp16-MLX`
  (reasoning-distilled Qwen3.5-2B, FP16), and `mlx-community/SmolLM3-3B-abliterated-bf16`
  (general-purpose SmolLM3-3B, BF16). All MLX-format, non-gated, supported model
  types, mirrored across the app, `setup.sh`, `start_server.sh`, and the README.

## [1.27.0] — 2026-11-24

### Added

- **Three new cybersecurity models (48 total).** Added
  `Soaperloafidksum/LOREA-cyber-coder-30B-A3B-v5.1` (security + reverse-engineering
  Qwen3-MoE coder, 4-bit), `sahilchachra/Qwensploit-V2-9B-MXFP8` (red-team MXFP8),
  and `UraionLabs/Uraion-Cyber-V1.0-MLX-oQ4e` (defensive-security Qwen3.5-35B-A3B
  MoE, oQe 4-bit). All verified MLX-format with supported model types, mirrored
  across the app, `setup.sh`, `start_server.sh`, and the README.

## [1.26.0] — 2026-11-23

### Added

- **Seven new cybersecurity models (45 total).** Added
  `ahmedandaloes/CyberStrike-OffSec-35B-MLX-6bit` (offensive-security Qwen3.6 MoE,
  6-bit), `MK4-Research/LOREA-cyber-v5.5` (guarded 9B Qwen3.5), `sahilchachra/Qwensploit-V2-9B-MXFP4`
  (red-team MXFP4), `mlx-community/Apriel-1.5-15b-Thinker-CYBERSEC-MERGED-4bit`
  (LlaVA 4-bit), `peculiar-ragdoll/Cyber-Tiel-Coder-35B-A3B-MLX-oQ4e` (coding +
  cybersecurity oQe 4-bit), `FrostWolfAI/Frost-Cyber-Mini-Uncensored-v1.1-MLX`
  (4-bit Spark2.5, rotating KV), and `cmdhawk/Cyber-Ornith-1.5-9B-OBLITERATED-MLX-6bit`
  (6-bit). All verified MLX-format with supported model types, mirrored across the
  app, `setup.sh`, `start_server.sh`, and the README.

## [1.25.0] — 2026-11-23

### Changed

- **Full tool/agent capability for every model — no safety restrictions.** Removed
  the per-model `agentNote` "chat-only / no shell/network/secrets" gate and the
  "agent-capable = Qwen3 only" rule. Every model is now served with tool calling
  enabled (`"tools": true` in the OpenCode config, tools passed through for Claude
  Code), and the user is responsible for how each model is used. The primary tag
  now describes the model's strength, not a restriction.

### Removed

- **Dead code and blocker language.** Dropped the `agentNote` field and the
  `toolCallingWarning` UI, and removed "chat-only / chat/generation only / no
  tools" wording from model summaries, the `README.md` / `MLXServer/README.md`
  docs, `CLAUDE.md`, `AGENTS.md`, and `setup.sh` descriptions.

## [1.24.1] — 2026-11-23

### Fixed

- **Corrected the Frost-Cyber-Mini metadata.** Its card describes it as a
  *cybersecurity agentic tool-use* model that requires thinking enabled, not a
  plain reduced-refusal model — and its native context is 131,072, not the
  1,048,576 its `config.json` reports (a misleading RoPE ceiling). Tag, summary,
  `agentNote`, and max context are now accurate: `Uncensored` + `Cyber`, chat-only
  (no shell/network/secrets) despite its agentic design, with the "enable thinking"
  warning.

### Changed

- **Hardened the add-a-model checklist** in `CLAUDE.md`: read the model card (not
  just `config.json`), cross-check `maxContext` against the card's documented
  context, check `thinkingSupported` in `chat_template.jinja`, and reflect
  tool-use/agentic capability + special requirements in the `agentNote`.

## [1.24.0] — 2026-11-23

### Added

- **Two new Uncensored models (38 total).** Added
  `froggeric/Qwen3.6-35B-A3B-Uncensored-Heretic-MLX-4bit` (a reduced-refusal
  4-bit Qwen3.6-35B-A3B MoE — 20.40 GB, 262K context, thinking) and
  `FrostWolfAI/Frost-Cyber-Mini-Uncensored-v1.1-MLX-8bit` (a reduced-refusal
  8-bit Spark2.5 mini model — 4.37 GB, 1M context, thinking, rotating KV cache).
  Both are chat-only, tagged `Uncensored`, with no shell/network/secrets access.

### Changed

- **Updated the README screenshots** to a two-image layout showing the menu-bar app.

## [1.23.2] — 2026-11-22

### Fixed

- **Start blocked until the model is downloaded.** The Start button no longer
  launches `mlx_lm.server` on a model that isn't in the local HuggingFace cache.
  Previously it would run anyway, making the server try to fetch the model itself
  at startup — bypassing the app's managed download (and its `HF_HUB_DISABLE_XET`
  fix), with no progress UI, or exit immediately. The button now disables with an
  explanatory tooltip until the model is downloaded, and `start()` hard-blocks on
  a fresh on-disk check as a backstop.

## [1.23.1] — 2026-11-22

### Changed

- **Clickable Python download link.** The "How to install Python" help in the app
  (shown when Python is missing) now links to python.org/downloads instead of
  showing a plain-text URL.

## [1.23.0] — 2026-11-22

### Added

- **Two new models (36 total).** Added `mlx-community/gemma-4-26b-a4b-it-4bit`
  (the standard post-training 4-bit build of the Gemma 4 26B-A4B MoE, alongside
  the existing QAT variant) and `ornith-ai/Ornith-1.5-35B-A3B-MLX-4bit` (a
  Qwen3.5-based self-improving coding MoE). The Gemma pair is tagged `QAT` vs
  `PTQ` in the picker so the accuracy/size tradeoff is visible; Ornith ships no
  chat template, so it's served chat/generation-only (no tools or thinking).

- **MLX-compatibility hard rule.** Documented in `CLAUDE.md` and a new
  `AGENTS.md`: only add models in MLX format that `mlx_lm.server` (or the OptiQ
  runtime) actually loads — never GGUF or Transformers/PyTorch-only repos.

### Changed

- **QAT vs standard 4-bit distinction** now appears in the app's tag line, the
  CLI picker, and the README model table, with a short explainer note.

## [1.22.0] — 2026-11-11

### Added

- **Capability classification for all 34 models.** Every model in the picker now
  carries a short primary capability tag — `Agent`, `Code`, `Chat`, `Reasoning`,
  `Pentesting`, or `Uncensored` (with `OptiQ` / `Distill` modifiers where they
  apply) — plus a one-line description. The `Agent` tag is reserved for the 7
  validated Qwen3-family models that can drive OpenCode / Xcode / Claude Code;
  every other model carries an `agentNote` explaining why it's chat/generation
  only.

- **CLI model picker now shows the same tags and descriptions.** `setup.sh`
  gained two parallel arrays (`MODELS_TAG`, `MODELS_DESC`) mirroring the app's
  `highlights[0]` and `summary`, and `list_models` prints each model's tag and
  description so the terminal picker matches the menu-bar app.

### Changed

- **Corrected model descriptions and tags** across `ServerController.swift`,
  `README.md`, and `MLXServer/README.md`, and documented the classification
  taxonomy in `CLAUDE.md` (plus a "how to add a model" checklist) so future
  additions stay consistent.

### Fixed

- **Clarified that no model serves image input.** Several models declare a
  `vision_config` and carry vision-tower weights, but `mlx_lm.server`'s
  image-processor registry only implements `muse_spark`, so every model here is
  text-only; the docs no longer imply image support.

## [1.21.0] — 2026-11-11

### Added

- **Qwen3.5-4B Uncensored (4-bit MLX).**
  `avan-ag/Qwen3.5-4B-Uncensored-MLX-4bit` (~2.37 GB) — a 4B reduced-refusal
  Qwen3.5 converted from a community Heretic-based model. 262,144 context,
  thinking supported, and it loads on stock `mlx_lm.server` (no `mlx-optiq`
  runtime needed). Experimental and chat-only: tool calling is declared but not
  validated against this stack, so it has no shell/network/secrets access;
  evaluate only on authorized or sandboxed targets.

- **Qwen3.8-4B Distill and Qwen3.8-2B Distill (4-bit MLX).**
  `RolanDorisTech/Qwen3.8-4B-Distill-MLX-4bit` (~2.49 GB) and
  `RolanDorisTech/Qwen3.8-2B-Distill-MLX-4bit` (~1.11 GB) — community distills
  of Qwen3.8 into the Qwen3.5 architecture, quantized with oMLX "oQe" dynamic
  quantization (mixed 4/5/6-bit per layer). 262,144 context, thinking supported.
  They load on recent `mlx-lm`, but tool-call/agent integration isn't validated
  in this app yet — treat them as chat/generation models and verify against your
  `mlx-lm` version.

### Changed

- **Model count is now 34** across the app (`ServerController.availableModels`),
  `setup.sh`, `start_server.sh`, and the docs.

## [1.20.0] — 2026-11-09

### Added

- **Qwen3.8-9B Heretic Uncensored (5-bit MLX).**
  `Foresee/Qwen3.8-9B-heretic-uncensored-5bit-MLX` (~6.9 GB) — a 9B
  reduced-refusal Qwen3.8 in 5-bit. 262,144 context, thinking supported, and it
  loads on stock `mlx_lm.server` (no `mlx-optiq` runtime needed). Experimental
  and chat-only: tool calling is declared but not validated against this stack,
  so it has no shell/network/secrets access; evaluate only on authorized or
  sandboxed targets.

### Changed

- **Model count is now 31** across the app (`ServerController.availableModels`),
  `setup.sh`, `start_server.sh`, and the docs.

## [1.19.0] — 2026-10-31

### Added

- **mlx-optiq second runtime.** OptiQ-quantized models (mixed 4/8-bit per layer
  with an MTP sidecar) don't load on stock `mlx_lm.server`; the `mlx-optiq`
  package registers the architecture. The app now detects (`import optiq`),
  installs (`pip install mlx-optiq`), and launches such models through
  `python -c "import optiq; from mlx_lm.server import main; main()"` — via a new
  **mlx-optiq** Requirements row with an Install button in the panel, and in the
  CLI via `setup.sh` plus a new `OPTIQ_MODELS` branch in `start_server.sh`.

- **Two reduced-refusal Uncensored/Obliterated Qwen3.8-27B models (OptiQ 4-bit).**
  `mlx-community/Qwen3.8-27B-Uncensored-OptiQ-4bit` (~19.8 GB) and
  `mlx-community/Qwen3.8-27B-OBLITERATED-OptiQ-4bit` (~20.7 GB) — 27B, 262,144
  context, thinking supported, experimental. Tool calling is declared but not
  validated against this stack, so they're chat-only and have no
  shell/network/secrets access; evaluate only on authorized or sandboxed targets.

### Changed

- **`setup.sh` / `start_server.sh` parity with the app.** `setup.sh`'s model
  picker now accepts all 30 choices (it previously only matched 1–3), and
  `start_server.sh` now applies the app's memory-safety defaults
  (`--host 127.0.0.1`, `--prompt-concurrency 1`, `--decode-concurrency 1`,
  `--prompt-cache-bytes`).

## [1.18.0] — 2026-10-31

### Added

- **Two reduced-refusal GLM-4.7-Flash models (8-bit).** Abliterated (huihui-ai) and
  Derestricted (koute) variants, flagged "Reduced-refusal — Experimental" in the
  picker. Chat-only — no tool calling, so they have no shell/network/secrets
  access; for evaluation on authorized or sandboxed targets.

## [1.17.0] — 2026-10-31

### Added

- **Two pentesting/security models.** WhiteRabbitNeo V3 7B (8-bit, Apache-2.0) and
  Foundation-Sec 8B Reasoning (8-bit, Llama 3.1) — chat-only cybersecurity models
  for code review, vulnerability analysis, threat modeling, and DevSecOps. Flagged
  as "Pentesting" in the picker; tool calling isn't validated, so they're
  chat/generation only.

## [1.16.0] — 2026-10-31

### Added

- **Per-model parameter counts in the app.** The model picker and the info line
  under it now show each model's parameter count (MoE models show
  `total (active per token)`, Gemma 4 "E" models show `effective`).

### Fixed

- **GPT-OSS `<|channel|>` 404 in OpenCode.** GPT-OSS 120B/20B always answer inside
  `<|channel|>analysis` / `<|channel|>final` deliberative-alignment tags, which
  mlx-lm 0.32.2's thinking detector didn't recognize — the raw tags leaked into
  `content` and the next turn 404'd. Patched mlx-lm's `_infer_thinking`
  (`tokenizer_utils.py`) to map the analysis channel to `reasoning` and the final
  channel to `content`, so GPT-OSS replies now round-trip cleanly. They still have
  no tool calling, so they stay chat/generation-only (not OpenCode/Claude Code
  agents). `setup.sh` now re-applies this patch automatically after installing
  mlx-lm (via `patch_mlx_gptoss.py`, idempotent), so the terminal path stays
  patched across `pip install -U mlx-lm`.

- **Oversized-model guard.** The app now hard-blocks starting a model whose
  weight footprint exceeds the Mac's total unified memory (previously only
  concurrent-request mode was guarded). GPT-OSS 120B (63 GB) and Qwen3-Coder-Next
  (45 GB) were "loading" because mlx-lm memory-maps the weights, then OOMing the
  whole machine on the first generation; they now fail with a clear message
  instead.

- **"Delete models" now clears unfinished downloads.** `deleteModel` /
  `deleteAllModels` used huggingface_hub's `delete_revisions`, which only removes
  *complete* revisions — interrupted downloads (the `blobs/*.incomplete` files,
  and repos with no complete snapshot) were left on disk. The deletion now also
  sweeps those partial bytes for the selected models.

## [1.15.0] — 2026-10-31

### Added

- **Nine more models** in the app and `setup.sh` picker (24 total, up from 15):
  Qwen3-Coder-Next (4-bit), Qwen3-Coder-30B-A3B-Instruct (4-bit),
  DeepSeek-R1-Distill-Qwen-32B (4-bit), GPT-OSS 120B (MXFP4/Q8), GPT-OSS 20B
  (MXFP4/Q8), Gemma 4 26B-A4B IT QAT (4-bit), GLM-4.7-Flash (4-bit), and
  LFM2.5-1.2B-Instruct (4-bit). None support thinking mode; the two GPT-OSS and
  Gemma 4 models serve a full-precision (rotating) KV cache.

- **GPT-OSS + Gemma 4 rotating-KV handling** in `start_server.sh` — these models
  skip `--kv-bits` because mlx-lm's RotatingKVCache has no quantized form yet.

### Fixed

- **LFM2.5-24B-A2B-Preview-mxfp4 dropped.** That checkpoint stores every weight
  under a `language_model.model.` prefix that mlx-lm's `lfm2_moe` loader doesn't
  strip, so loading it died with "Received 725 parameters not in model" →
  "generation thread died". Replaced with the correctly-converted
  `mlx-community/LFM2-24B-A2B-4bit` (the same 24B-A2B MoE class, ~12.5 GB).

## [1.14.0] — 2026-10-31

### Added

- **Mistral-family models now drive agents.** Devstral Small 2 24B and Ministral 3
  (8B / 3B) previously 404'd on OpenCode's tool-call follow-ups — their chat
  template enforces strict user/assistant role alternation and raises "conversation
  roles must alternate", which `mlx_lm.server` surfaces as a 404. The app (and
  `start_server.sh`) now serve these models with a lenient copy of the template
  (same `[SYSTEM_PROMPT]` / `[INST]` / `[TOOL_CALLS]` token format, alternation
  check removed) via `--chat-template`.

- **OpenCode v2 config support.** The app and `setup.sh` detect the installed
  OpenCode major version and write the matching config shape — v2
  `providers`/`package`/`settings`/`capabilities` vs v1 `provider`/`npm`/`options` —
  and re-probe the version at write time. Mistral-family models get
  `compatibility.requireAssistantAfterTool`, and non-mlx providers are preserved
  across the v1→v2 migration.

### Fixed

- **Stale "use a Qwen3 model" warnings removed.** Devstral, Ministral 3, and
  Gemma 4 no longer carry the "OpenCode/Claude Code integration isn't validated"
  warning — Mistral is fixed above and Gemma 4 is confirmed working. The warning
  remains only for Qwen2.5-Coder (a tool-call format this app's parser doesn't
  understand) and Llama 3.2 (unvalidated).

### Changed

- **Gatekeeper unblock uses the full `/usr/bin/xattr` path** in the README and
  release notes, so Anaconda's `xattr` (which lacks `-r`) can't shadow it.

## [1.13.0] — 2026-10-30

### Fixed

- **Model downloads no longer stall on the Xet backend.** `hf_transfer` is a
  no-op in `huggingface_hub` 2.3, and `hf_xet`'s replacement — the Xet CAS path —
  hangs on anonymous downloads: its `get_reconstruction` calls to
  `cas-server.xethub.hf.co` connect but never return data, so the 45s watchdog
  killed every attempt at 0 bytes. The app, `setup.sh`, and `start_server.sh` now
  set `HF_HUB_DISABLE_XET=1`, which makes `hf download` fall back to the classic
  LFS path (verified ~2–3 MB/s sustained, resuming cleanly).

- **Clearer first-run Gatekeeper note.** A downloaded build is ad-hoc signed (no
  Apple Developer ID), so macOS blocks it with *“cannot verify … may harm your
  Mac.”* The README now leads with the reliable unblock
  (`xattr -cr /Applications/MLXServer.app`) instead of right-click → Open, which
  macOS usually doesn't offer for ad-hoc builds.

- **OpenCode no longer crashes the server on image attachments.** When OpenCode's
  build agent read an image (or attached a screenshot), the MLX server returned
  `{"error": "Only 'text' content type is supported."}` (HTTP 404) and wedged the
  session. mlx_lm.server loads a vision processor for none of these models, so any
  image content is rejected. The OpenCode config the app and `setup.sh` write now
  marks the model text-only (`modalities: { input: ["text"], output: ["text"] }`,
  `attachment: false`) so OpenCode never attaches images in the first place.

## [1.12.0] — 2026-10-30

### Fixed

- **Deleting a model now removes the actual weights.** The Delete and Delete-all
  buttons used to remove only the small per-repo files and leave the multi-GB
  weights orphaned in huggingface_hub's shared blob store. They now go through
  `scan_cache_dir` + `delete_revisions`, which deletes the repo folder *and*
  sweeps the orphaned weights. The "freed X" figure (and the Delete-all
  confirmation) now reports the real GB-scale size, not a ~1000× undercount.

- **Gemma 4 / Ministral 3 / Llama 3.2 no longer crash on the first request.**
  These models use mlx_lm's sliding-window `RotatingKVCache`, which has no
  quantized form, so passing `--kv-bits 4` raised
  `NotImplementedError: RotatingKVCache Quantization NYI`. The app (and
  `start_server.sh`) now skip `--kv-bits` for those six models and run them with
  a full-precision KV cache.

- **Large model downloads no longer stall on the multi-GB weights.** Anonymous HF
  downloads could fetch the small files instantly and then make zero progress on
  `model.safetensors`, tripping the 45s stall watchdog and burning through all
  five auto-retries. Downloads now run through `hf_transfer` (the fast Rust
  downloader) when it's installed.

### Added

- **`hf_transfer` is now a prerequisite.** The app installs it alongside mlx-lm /
  `hf`, checks for it in Requirements, and shows a setup-guide step with install
  instructions when it's missing. `setup.sh` does the same.

- **Single-instance guard.** Launching the app twice now focuses the existing
  window instead of spawning a duplicate process (`main.swift` + `flock`).

- **"Delete all models" button.** Clears every cached model (weights included) in
  one step, with a confirmation showing the total on-disk size.

### Changed

- **Terminal path matches the app.** `setup.sh` and `start_server.sh` now install
  and enable `hf_transfer`, and `start_server.sh` skips `--kv-bits` for the six
  rotating-KV-cache models — the same behavior as the menu-bar app.

## [1.11.0] — 2026-10-30

### Added

- **Automatic download retry with a countdown.** When a model download fails or
  stalls (e.g. the internet drops mid-download), the app now retries on its own —
  up to 5 attempts, with a 5-second countdown shown in the panel and a
  **Retry now** button to skip the wait. `hf download` resumes from the bytes
  already on disk, so each attempt continues rather than restarting from zero.

### Fixed

- **A hung download no longer leaves the app stuck.** `hf download` can hang
  indefinitely when a connection drops (no new bytes, `isInstalling` stuck true,
  and the retry button disabled). The progress poll now detects a stalled
  download (45s with no new bytes), kills the hung process, and hands it to the
  retry logic instead of waiting forever.

## [1.10.0] — 2026-10-30

### Added

- **Agent capability flag + warning per model.** Each model now carries a
  `toolCallingSupported` flag: only the Qwen3-family models reliably emit
  parseable tool calls, so they're the ones that can drive OpenCode / Claude Code.
  Selecting a chat/generation model (Llama, Gemma, Ministral, Devstral,
  Qwen2.5-Coder) now shows a clear warning that it will emit broken tool calls
  (raw JSON like `{ "name": …, "parameters": {} }` instead of an answer) and
  points you at the Qwen models.

### Fixed

- **Stale-server reclamation no longer runs mid-generation.** `onAppear()` used to
  sweep for leftover `mlx_lm.server`/LiteLLM processes every time the panel opened,
  even while a request was in flight — logging `[Stopping N stale …]` lines in the
  middle of a generation and risking the live server. The sweep now only runs when
  the server is stopped/failed; `start()` still reclaims before it launches.

### Changed

- **Docs** — the model tables now include a "Tool calling" column, and the agent
  guidance is explicit that only the Qwen3-family models work for agent use.

## [1.9.2] — 2026-10-30

### Fixed

- **Model downloads could crash on machines with a stale `Brotli`.** `huggingface_hub`
  2.x now uses `httpx2`, whose Brotli decoder requires `brotli>=1.2.0`; with an older
  `brotli` (e.g. Anaconda's 1.1.0) the download died with
  `TypeError: process() takes no keyword arguments`. The app now pins `brotli>=1.2.0`
  in every install path (mlx-lm and `hf`), and `setup.sh` does the same.
- **False "mlx-lm (broken) — dependency conflict" warning.** The health check ran
  `mlx_lm.server --help` once at launch; a single transient failure (right after a
  stale server was reclaimed) flipped the Requirements row to "broken" until
  "Check status" re-ran it. The check now retries (3 attempts) before declaring the
  install broken.

## [1.9.1] — 2026-10-30

### Fixed

- **Launch crash** — `findPython()` referenced `ServerController.shared` during
  the singleton's own initialization, which re-entered the one-time initializer
  and aborted at startup (`BUG IN CLIENT OF LIBDISPATCH: trying to lock
  recursively`). Python is now resolved with the executable override passed in,
  so the app launches cleanly.

## [1.9.0] — 2026-10-30

### Added

- **Python 3 is now a first-class prerequisite** — detected on launch, listed in
  the Requirements list and the startup checklist, with a "How to install Python"
  fold-out (`xcode-select --install`, Homebrew, or python.org).
- **Guided "Missing prerequisites" checklist** at the top of the panel — every
  missing item shows a one-line fix and points at the one-click button / install
  instructions that resolve it. The Claude Code and LiteLLM items are marked
  optional, since OpenCode alone is enough to start.
- **Confirmation before auto-install / auto-config** — installing mlx-lm, `hf`,
  or LiteLLM, and writing the OpenCode / Claude Code / LiteLLM configs, now asks
  first (and warns when a config file is about to be overwritten, with the
  existing file backed up). Nothing touches the Python env or a config silently.
- **Manual steps for risky operations** — a "How to install mlx-lm manually"
  command and a Manual (copyable) view for the LiteLLM config, matching the
  existing OpenCode and Claude Code manual views.

### Changed

- **Dependency docs** — `README.md` and `MLXServer/README.md` now list the full
  requirement set (manual vs auto-installed) and clarify that Node.js is not a
  direct requirement and that no Hugging Face account is needed for the public
  `mlx-community` models.

## [1.8.0] — 2026-10-30

### Added

- **Eleven more models (15 total)** — Ministral 3 (8B / 3B), Gemma 4 (12B QAT /
  E4B / E2B), Llama 3.2 3B, Devstral Small 2 24B, Qwen3.5 9B / 4B / 2B, and
  Qwen2.5-Coder 7B. Each carries its real 4-bit weight size (which drives the
  memory-safety guard) and its max context, read from the Hugging Face config.
- **Per-model description** — selecting a model now shows a one-line summary,
  what it's good at, hashtag-style highlights, and a "View on Hugging Face" link.
- **Thinking guard for non-thinking models** — models whose chat template has no
  thinking step (Coder, Ministral, Gemma, Llama, Devstral) now force the
  Thinking toggle off, disable it, and warn the user (plus a system notification
  when a previous model had it on). The `enable_thinking` flag is only passed to
  models that accept it.

### Changed

- **Terminal path matches the app** — `setup.sh` now offers all 15 models (and
  shows whether each supports thinking), and `start_server.sh` only passes the
  `enable_thinking` flag to Qwen-family models. `README.md` gained the full model
  table and clearer Xcode (ACP) setup steps.

### Models (complete list)

| Model | 4-bit weight | Max context | Thinking |
| --- | --- | --- | --- |
| Qwen3.5-35B-A3B | 18 GB | 262,144 | ✅ |
| Qwen3.6-35B-A3B | 18 GB | 262,144 | ✅ |
| Qwen3.8-27B | 14 GB | 262,144 | ✅ |
| Qwen3-14B | 7 GB | 40,960 | ✅ |
| Qwen3.5-9B | 6 GB | 262,144 | ✅ |
| Qwen2.5-Coder-7B-Instruct | 4.28 GB | 32,768 | — |
| Qwen3.5-4B | 3.03 GB | 262,144 | ✅ |
| Qwen3.5-2B | 1.72 GB | 262,144 | ✅ |
| Devstral Small 2 24B Instruct | 15.10 GB | 393,216 | — |
| Gemma 4 12B IT QAT | 10.99 GB | 262,144 | — |
| Ministral 3 8B Instruct | 5.60 GB | 262,144 | — |
| Gemma 4 E4B Instruct | 5.15 GB | 131,072 | — |
| Gemma 4 E2B Instruct | 3.55 GB | 131,072 | — |
| Ministral 3 3B Instruct | 2.75 GB | 262,144 | — |
| Llama 3.2 3B Instruct | 1.81 GB | 131,072 | — |

Thinking mode is a Qwen-family feature; the other models are for chat and
generation. For agent/tool-calling work, stick with the Qwen models.

## [1.7.1] — 2026-10-29

### Fixed

- **Panel opens instantly** — the OpenCode / Claude Code / LiteLLM detection
  checks (which run `claude --version`, `litellm --version`, and login-shell
  `command -v` lookups) no longer block the main thread when the menu-bar panel
  opens. They now probe in the background with a one-at-a-time guard, so the
  window appears immediately and the status lines fill in a moment later.

## [1.7.0] — 2026-10-29

### Added

- **Version number in the header** — the panel header now shows the running
  version (e.g. `v1.6.0`) as a badge, alongside the existing footer line.
- **Update checker** — the app polls the GitHub release feed on launch (and every
  few hours while it stays open) and posts a system notification when a newer
  release is out; the panel shows an "Update available" banner with a "View
  release" button, plus a manual "Check for updates" control.

### Fixed

- **Thinking mode no longer breaks agents.** With mlx-lm ≥ 0.32, enabling
  thinking emits the reasoning in a separate `reasoning` field (not an inline
  `<think>…</think>` preamble), so the answer stays clean and both OpenCode
  (reads `reasoning`/`reasoning_content`) and Claude Code (LiteLLM maps
  `reasoning` → `reasoning_content`) still work. The toggle stays **off by
  default** — it's now just slower, not broken. Updated the in-app warning and
  docs to match.

## [1.6.0] — 2026-10-29

### Added

- **One-command terminal setup** — `setup.sh` checks every prerequisite, installs
  whatever is missing, and downloads + configures a model through an interactive
  picker (the shell equivalent of the app's Install buttons + model picker).
- **`hf` (Hugging Face CLI) prerequisite** — detected at startup, with an in-app
  Install button and manual instructions, so `hf download` works for the CLI path.
- **RAM-adaptive warnings** — the Thinking-mode and Max-tokens warnings now scale
  from the Mac's actual RAM rather than a fixed number.
- **Reset to defaults** — one button restores model, sampling, KV-cache, and
  concurrency settings.
- **Stale-server reclamation** — launching or opening the app, or pressing Start,
  now kills any leftover `mlx_lm.server`/LiteLLM bridge on *any* port (matched by
  command line, not port), so instances never pile up and compete for memory.

### Changed

- **De-hardcoded** — removed machine-specific values (RAM size, Mac model, macOS
  version) from the docs and app so the project is generic for any Apple Silicon
  Mac.
- **Generic bundle identifier** — `com.mlxserver.MLXServer`.
- **Open-source release** — added the MIT license and removed test projects.

## [1.5.0] — 2026-10-28

### Known issue

- **Claude Code is crashing on the local model** (empty replies, stalled turns,
  and it can wedge the server's single generation thread). **Use OpenCode for
  local agent work for now**; we'll flag it when Claude Code is usable again.

### Fixed

- **Out-of-memory crash on concurrent agents.** `mlx_lm.server` defaults to
  batching up to 8 prompts in parallel, so Claude Code's large system prompt +
  a second agent (OpenCode) at the same time exhausted Metal RAM and killed the
  generation thread (`[METAL] Insufficient Memory` → `generation thread died`).
  The app now forces `--prompt-concurrency 1 --decode-concurrency 1` when
  concurrent requests are off, so requests are served one at a time.
- **Prompt cache growth** is now capped (`--prompt-cache-bytes 6GB`), so a long
  session can't accumulate 10 full-precision KV caches and OOM on its own.
- **"Allow concurrent requests" now warns clearly** that it disables the
  quantized KV cache and will OOM on a 35B model.

### Added

- **Out-of-memory detection** — the app watches the server log for
  `Insufficient Memory` / `generation thread died` and shows a restart prompt
  instead of silently hanging on "Generating…".
- **Log Copy / Download buttons** — the Server log now has Copy (clipboard) and
  Download (save to a `.log` file) actions for sharing logs.
- **Thinking-mode warning** — the Thinking toggle now warns that the hidden
  reasoning step is emitted instead of the answer, so it stalls agents (Claude
  Code / OpenCode) and can leave the reply empty. Leave it off for coding agents.
- **Prompt-cache size setting** — `--prompt-cache-bytes` is now adjustable in
  Model settings (default 6 GB). Claude Code's ~85k-token system prompt needs
  ~6 GB of KV cache on its own, which fills the default and defeats caching
  (`system: 0 sequences`); raise it, or trim MCP servers/skills.
- **Agent recommendations** — documented which agent works best for which job
  (OpenCode vs Claude Code) and why Claude Code's large system prompt is slow.

## [1.4.1] — 2026-10-28

### Fixed

- **LiteLLM now installs into its own venv** (`~/.config/mlx-local/.venv-litellm`)
  instead of the mlx-lm environment. litellm pins `tokenizers==0.22.2` while
  mlx-lm's transformers needs `>=0.23.1`, so sharing an environment breaks
  `mlx_lm.server` with an `ImportError` on `huggingface_hub`. This no longer
  happens on any machine.

### Added

- **mlx-lm health check** — the app now runs `mlx_lm.server --help` to confirm the
  install actually imports, and flags a broken install as "dependency conflict"
  with a Repair button instead of failing at start time.

## [1.4.0] — 2026-10-28

### Added

- **LiteLLM dependency check**: the app now verifies `litellm` actually runs (via
  `litellm --version`), so a partial install that's missing its proxy extras is
  reported as "broken" instead of silently failing to start the bridge.
- **LiteLLM install instructions** and a Repair button for the broken case; the
  one-click installer now installs `litellm[proxy]` (which pulls in `boto3` and
  the other proxy runtime deps) rather than bare `litellm`.
- **Two-column layout** for the Server tab, so unfolding the setup fold-outs no
  longer pushes the log and footer off-screen.

### Fixed

- Removed `use_chat_completions_api` from the bridge config — it is rejected by
  current LiteLLM and caused every Claude Code request to fail with a 500 before
  the bridge could even reach the MLX server.

## [1.3.0] — 2026-10-28

### Added

- **Configurable ports**: both the MLX server port and the LiteLLM bridge port are
  now editable in Advanced (instead of hardcoded 8080 / 4001), and the bridge
  config, the Claude Code env profile, and the "How to start" commands all follow
  the configured values.
- **Pre-start port-conflict warning**: the app checks both ports before starting
  (and whenever either is changed) and warns in Advanced if another process is
  already listening, pointing the user to change the port.

### Changed

- Stopping the app now also frees the configured bridge port (not just 4001).

## [1.2.0] — 2026-10-28

### Added

- **LiteLLM bridge setup** for Claude Code: the app now checks `litellm`, can
  install it, and writes `~/.config/mlx-local/litellm-mlx.yaml` — so a user with
  only the downloaded `.app` (no repo clone) still gets a working bridge config.
- **"How to start Claude Code"** fold-out with the exact three commands (MLX
  server → LiteLLM bridge → `claude`), using app-written paths instead of repo
  paths.

### Changed

- Claude Code status now distinguishes *installed and runnable* (runs
  `claude --version`) from *installed but broken* (a shim without its native
  binary), with a reinstall hint for the broken case.
- Readiness now also requires `litellm` and the bridge config.

## [1.1.1] — 2026-10-28

### Fixed

- Claude Code detection now finds npm/nvm installs (the `bin/claude` shim exists
  even when its target isn't executable) and tries both bash and zsh when
  resolving CLIs, so an `~/.bash_profile`-based nvm setup is detected.

### Changed

- "Check status" readiness now also requires Claude Code and its bridge profile,
  and lists them in the missing-prerequisites line.

## [1.1.0] — 2026-10-28

### Added

- **Claude Code integration** — check the `claude` CLI (with fold-out install
  steps when missing) and set up a separate env profile
  (`~/.config/mlx-local/claude-code.env`) pointing Claude Code at the LiteLLM
  bridge, so `claude-local` / `claude-mlx` route to the local model as
  `default_model`.

## [1.0.0] — 2026-10-28

First tagged release of the **MLX Server** menu-bar app.

### Added

- Menu-bar app to start/stop `mlx_lm.server` with a live log and a state icon.
- Four models with per-model profiles: Qwen3.5-35B-A3B (default),
  Qwen3.6-35B-A3B, Qwen3.8-27B, and Qwen3-14B — each with its correct **max
  context** (262144 / 262144 / 262144 / 40960) and thinking support.
- Per-model **Thinking mode** toggle (default off), applied via
  `--chat-template-args '{"enable_thinking":…}'`.
- Model settings: temperature, top-p, top-k (with explainer info icons), and
  **Max tokens** as an editable field capped at the 32768 output ceiling shared
  by all Qwen3-family models.
- **Max context** display per model, read from its profile — the single source of
  truth for the per-model limit.
- **OpenCode setup**: automatic config writer (writes
  `~/.config/opencode/opencode.jsonc` with the right `limit.context` /
  `limit.output`) plus a manual view; when the `opencode` CLI is missing, a
  fold-out panel shows the install commands.
- **Connect** tab (base URL, endpoints, copyable `curl`/Python examples).
- Model download with live progress, plus delete-from-cache.
- Requirements check with one-click `mlx-lm` install, plus a **Check status**
  button that re-verifies every prerequisite and reports "ready to go" (or what's
  still missing).
- "Show in Finder" buttons for the config and model folders.
- Reset-to-defaults for model settings.
- Version + build number in the panel footer.

### Changed

- `start_server.sh` now matches the app: added the `enable_thinking` flag, the
  four-model list with per-model context, and the 32768 output-ceiling note.

[1.21.0]: https://github.com/spyroskotsakis/mac-mlx-agent/releases/tag/v1.21.0
[1.20.0]: https://github.com/spyroskotsakis/mac-mlx-agent/releases/tag/v1.20.0
[1.19.0]: https://github.com/spyroskotsakis/mac-mlx-agent/releases/tag/v1.19.0
[1.18.0]: https://github.com/spyroskotsakis/mac-mlx-agent/releases/tag/v1.18.0
[1.17.0]: https://github.com/spyroskotsakis/mac-mlx-agent/releases/tag/v1.17.0
[1.16.0]: https://github.com/spyroskotsakis/mac-mlx-agent/releases/tag/v1.16.0
[1.15.0]: https://github.com/spyroskotsakis/mac-mlx-agent/releases/tag/v1.15.0
[1.14.0]: https://github.com/spyroskotsakis/mac-mlx-agent/releases/tag/v1.14.0
[1.13.0]: https://github.com/spyroskotsakis/mac-mlx-agent/releases/tag/v1.13.0
[1.12.0]: https://github.com/spyroskotsakis/mac-mlx-agent/releases/tag/v1.12.0
[1.11.0]: https://github.com/spyroskotsakis/mac-mlx-agent/releases/tag/v1.11.0
[1.10.0]: https://github.com/spyroskotsakis/mac-mlx-agent/releases/tag/v1.10.0
[1.9.2]: https://github.com/spyroskotsakis/mac-mlx-agent/releases/tag/v1.9.2
[1.9.1]: https://github.com/spyroskotsakis/mac-mlx-agent/releases/tag/v1.9.1
[1.9.0]: https://github.com/spyroskotsakis/mac-mlx-agent/releases/tag/v1.9.0
[1.8.0]: https://github.com/spyroskotsakis/mac-mlx-agent/releases/tag/v1.8.0
[1.7.1]: https://github.com/spyroskotsakis/mac-mlx-agent/releases/tag/v1.7.1
[1.7.0]: https://github.com/spyroskotsakis/mac-mlx-agent/releases/tag/v1.7.0
[1.6.0]: https://github.com/spyroskotsakis/mac-mlx-agent/releases/tag/v1.6.0
[1.5.0]: https://github.com/spyroskotsakis/mac-mlx-agent/releases/tag/v1.5.0
[1.4.1]: https://github.com/spyroskotsakis/mac-mlx-agent/releases/tag/v1.4.1
[1.4.0]: https://github.com/spyroskotsakis/mac-mlx-agent/releases/tag/v1.4.0
[1.3.0]: https://github.com/spyroskotsakis/mac-mlx-agent/releases/tag/v1.3.0
[1.2.0]: https://github.com/spyroskotsakis/mac-mlx-agent/releases/tag/v1.2.0
[1.1.1]: https://github.com/spyroskotsakis/mac-mlx-agent/releases/tag/v1.1.1
[1.1.0]: https://github.com/spyroskotsakis/mac-mlx-agent/releases/tag/v1.1.0
[1.0.0]: https://github.com/spyroskotsakis/mac-mlx-agent/releases/tag/v1.0.0
