# MLX Server (menu bar app)

A small native macOS **menu-bar app** that starts and stops the local
`mlx_lm.server` (or the `mlx-optiq` runtime for OptiQ models, or the bundled
`mlx_qwen4` registration for Qwen4) for any of the 84
models in the picker, so you don't have to run `./start_server.sh` by hand. It
can also drive the opt-in **oMLX** and **Kaggle** backends from the same panel.
It lives in the menu bar, next to the clock.

## What it does

- **Start / Stop** the MLX-LM server (OpenAI-compatible,
  `http://127.0.0.1:8080/v1`).
- **Pick the backend** — MLX (default), oMLX, oMLX (M5 optimized), or Kaggle
  (experimental remote GPU). Switching re-points the OpenCode/Claude Code configs
  to the active backend's port automatically; MLX stays the default. See
  [Backends](#backends).
- **Pick the model** — 84 models (the Qwen3/3.5/3.6/3.8 and Qwen4 families, Qwen2.5-Coder,
  Devstral, Gemma 4, Ministral 3, Llama 3.2, GPT-OSS, GLM-4.7, LFM2, DeepSeek-R1,
  the cybersecurity set — WhiteRabbitNeo, Foundation-Sec, CyberStrike-OffSec,
  LOREA Cyber, LOREA Cyber Coder, Qwensploit, Apriel, Cyber-Tiel Coder, Uraion
  Cyber — the reduced-refusal GLM pair, the Qwen3.8-9B Heretic Uncensored,
  Qwen3.5-4B Uncensored, Qwen3.6-35B-A3B Heretic Uncensored, Frost-Cyber-Mini
  Uncensored, Cyber-Ornith, Qwen3.5-2B Uncensored, Claude-Reasoning 2B, SmolLM3-3B,
  the Qwen3.8-4B/2B Distills, the two OptiQ Qwen3.8 Uncensored/Obliterated
  models, the full Qwen4-35B-A3B set — standard 3/4/6/8-bit and text-only
  conversions, the oQ mixed-precision MTP builds, Uncensored v2, the Huihui
  abliterated oQ builds — and 10 third-party uncensored Qwen4 converts), each
  with its own profile, description, and highlights.
- Shows a **live log** of the server (model load progress, requests, errors).
- Lets you override the **port** and the **`mlx_lm.server` path** under *Advanced*.
- **Model settings** — per-model **thinking mode** toggle and an adjustable
  **context window** (capped at each model's `maxContext`), plus temperature,
  top-p, top-k, and max tokens (applied on the next Start); **Reset to defaults**
  restores the shipped values.
- A **folder** button next to the model files and the OpenCode config opens that
  folder in Finder (the model cache, or `~/.config/opencode`).
- **OpenCode setup, automatic or manual** — writes (or shows you) a global
  OpenCode config pointing at the server (see below).
- A **Connect** tab with everything you need to call the model from custom code
  (base URL, model name, endpoints, ready-to-paste `curl` and Python examples).

The server is launched with `start_server.sh`'s defaults, all configurable in
the **Model settings** section (thinking mode, temperature, top-p, top-k, max
tokens):

```
--model <model> --host 127.0.0.1 --port <port> \
  --kv-bits 4 --max-tokens 8192 --temp 0.2 --top-p 0.8 --top-k 20 \
  --chat-template-args '{"enable_thinking":false}'
```

## Backends

The **Backend** picker (segmented, above the model picker) selects one inference
backend at a time. MLX is the default for fresh installs and upgrades; a missing
or invalid stored preference always falls back to MLX silently.

| Backend | Port | API key in client configs | What runs |
|---|---|---|---|
| **MLX (default)** | 8080 | no | `mlx_lm.server` locally (OptiQ / Qwen4 registrations as needed) |
| **oMLX** | 8000 | yes (per-install key) | the oMLX runtime locally |
| **oMLX (M5 optimized)** | 8000 | yes | oMLX with Neural-Accelerator kernels (M5 + macOS 26.2+ only) |
| **Kaggle (experimental)** | 8001 | no | a local adapter driving a private Kaggle notebook session (free-tier GPUs) |

Switching backends stops the current server (confirmed process-tree exit),
rewrites the OpenCode + Claude Code (LiteLLM) configs to the new port/key, and
restarts; a failed start rolls back to the previous backend.

### Kaggle (experimental)

Selecting **Kaggle** reveals a dedicated section (mirroring the oMLX requirements
pattern) and swaps the model picker to the **remote manifest** — `Qwen/Qwen3-4B`,
`Qwen/Qwen3-8B` (baseline), `Qwen/Qwen3-14B` (4-bit, dual T4). These are upstream
Transformers repos loaded only inside Kaggle; they are never downloaded to your
Mac and never enter the local MLX/oMLX model list.

- **Install** — one-click isolated venv + pinned adapter deps (the same installer
  as `./kaggle.sh setup`); progress streams into the panel.
- **Connect** — paste a `KGAT…` token (stored only in the macOS Keychain,
  `com.mlserver.kaggle`) or use **Browser login** (official Kaggle OAuth).
- **Quota ring** — GPU time this week vs the 30 h cap (configurable), hours left,
  80 %/95 % warnings, and a hard stop (default on) that refuses new sessions at
  the cap. The numbers are the same ones `./kaggle.sh status` prints.
  **Verify on Kaggle** links to the authoritative quota page.
- **AUP/privacy gate** — a mandatory disclosure (external processing of your
  code/prompts; Kaggle's Acceptable Use Policy prohibits server farming and
  non-ML use) must be acknowledged before the first remote request; Start is
  hard-blocked until then.
- **Streaming honesty** — the verified file-poll transport is batch-only, so the
  adapter serves non-streaming completions and the panel states that **Claude
  Code is unavailable** on this path (OpenCode / curl / OpenAI SDK work). Nothing
  is faked; a genuine-streaming Jupyter transport is gated on live verification.

Full details, CLI commands, and the live-verification gates: the main
[`README.md`](../README.md#kaggle-backend-experimental) and
[`docs/Kaggle-Implementation-Research/PLAN.md`](../docs/Kaggle-Implementation-Research/PLAN.md).

## Requirements check

When the panel opens it verifies **everything** the stack needs and shows a
prominent **"Missing prerequisites"** banner at the top listing what's still
needed, so a fresh machine knows at a glance what to install and where. Each item
also has its own row in the **Requirements** list with a one-click fix (or an
install instruction) when it's missing:

| Dependency | Why it's needed | Missing → the app does |
|---|---|---|
| **Python 3** | base runtime for mlx-lm, `hf`, and the server | warning + "How to install Python" instructions |
| **mlx-lm** (`mlx_lm.server`) | the local server | **Install** (`pip install mlx-lm uvicorn fastapi tiktoken huggingface_hub 'brotli>=1.2.0'`) |
| **mlx-optiq** | second runtime for OptiQ (4/8-bit + MTP) models | **Install** (`pip install mlx-optiq`) — only shown for OptiQ models |
| **tiktoken** | tokenizer library for the Qwen4 oQ-e/affine8 remote-code tokenizers | **Install** (`pip install tiktoken`) — only shown for those models |
| **oMLX** | optional second backend (port 8000) | **Install** (Homebrew or DMG) — Qwen4 needs oMLX ≥ 0.8.5 |
| **Kaggle adapter** | optional remote backend (port 8001) | **Install** (isolated venv) + **Connect** (Keychain auth) — only shown when Kaggle is selected |
| **`hf` CLI** (`huggingface_hub`) | downloads models | **Install** (`pip install huggingface_hub 'brotli>=1.2.0'`) |
| **Model files** | the weights to serve | **Download** with a live progress bar |
| **OpenCode** | recommended agent | "How to install OpenCode" fold-out |
| **OpenCode config** | points OpenCode at the server | **Set up** / **Manual** |
| **Claude Code** | optional agent | "How to install Claude Code" fold-out |
| **Claude Code profile** | points Claude Code at the bridge | **Set up** |
| **LiteLLM** | Anthropic→OpenAI bridge for Claude Code | **Install** into its own venv |
| **LiteLLM config** | bridge config | **Set up** / **Update** |

The checks run when you open the panel and whenever you switch models, and
"Check status" re-runs them after you install something. Python is the one item
the app can't install for you, so its row shows clear install steps
(`xcode-select --install`, `brew install python@3.12`, or python.org) — no
Hugging Face account or `hf login` is ever needed, since the models are public.

## Concurrent requests

By default the server uses a **4-bit KV cache** (`--kv-bits 4`), which keeps big
models inside Metal memory but makes `mlx_lm.server` serve requests one at a time.

For a **smaller model**, turn on **Advanced → Allow concurrent requests**. This
drops the quantized KV cache (full precision), so the server can batch concurrent
requests in parallel (`--prompt-concurrency` / `--decode-concurrency`). It's **off
by default** because it needs more memory — enable it only when the model leaves
room to spare. The setting is remembered and only takes effect on the next Start.

**KV-cache bits** are configurable in **Model settings** (default **4-bit**):
8-bit trades RAM for quality, 2-bit saves the most RAM, and **Off** runs full
precision (16-bit) — only for small models on Macs with RAM to spare. Sliding-window
(rotating) KV models always run full precision and ignore this setting, and it's
also ignored while **Allow concurrent requests** is on. The **Prompt cache** byte
cap and sequence count sit beside it in the same section.

**Memory pre-flight.** A model whose weights are close to the Mac's total RAM
(> 75%) shows a warning under the picker before Start; on the MLX backend, weights
above ~90% of total RAM are hard-blocked at Start — Metal can't materialize them
alongside macOS ("Insufficient Memory" at load). For Qwen4 on a 36 GB Mac, pick a
3-bit or 2-bit build. oMLX applies its own memory guard instead (Advanced).

## OpenCode setup (automatic or manual)

The **Integrations** section first checks whether the `opencode` CLI is
installed. If it isn't, the automatic setup button is disabled and the panel
shows the one-liner to install it:

```bash
curl -fsSL https://opencode.ai/install | bash
```

Once OpenCode is present, you choose how to set up the config that points it at
this server (`~/.config/opencode/opencode.jsonc`):

- **Automatic** — click **Set up**. It writes the config for you, using the
  app's **current port** and **selected model**, and backs up any existing
  `opencode.jsonc` to a timestamped `.bak-…` file before overwriting.
- **Manual** — click **Manual** to see the exact config text, then write it
  yourself (or click **Copy config**). Click **Verify** to re-check it.

The config sets `model: "mlx/default_model"`,
`baseURL: http://127.0.0.1:<port>/v1`, a `limit.context` matching the app's
**Context window** setting (capped at the model's `maxContext`), and a
`limit.output` matching the app's configured **Max tokens** (so a mid-generation
disconnect can't wedge the single generation thread — see the main repo
`README.md`).

Because the config is **port-specific**, the status re-checks the current port
every time the panel opens (and whenever you change the port). The check inspects
**only the app's own `mlx` provider entry** — your other providers may point at
other local ports (an OAuth proxy, another server) without triggering a false
mismatch:

| Status | Meaning |
|--------|---------|
| ✓ configured for port N | config points at the current port — done |
| ⚠ points at port M, not N | stale port — click **Update** to fix |
| ⚠ no config yet | missing — **Set up** or **Manual** |

Once the config correctly points at the current port, the automatic button is
hidden so a setup you did by hand can't be overwritten by an accidental click.

## Connect info (tab)

The **Connect** tab shows what any OpenAI-compatible client needs to reach the
running server, live-updated for the current port and model:

- **Base URL** — `http://127.0.0.1:<port>/v1`
- **Model** — use `default_model` (the alias `mlx_lm.server` serves the loaded
  model under, regardless of which model you selected)
- **Loaded model (HF id)** — the actual `mlx-community/…` model behind the alias
- **Endpoints** — `POST /v1/chat/completions` (chat + tool calling) and
  `GET /v1/models`
- **curl** and **Python (OpenAI SDK)** examples, with copy buttons.

`api_key` is not checked — pass any non-empty value (e.g. `"not-needed"`).

## Build & run

Open `MLXServer.xcodeproj` in Xcode and press **Run**, or build from the terminal:

```bash
xcodebuild -project MLXServer.xcodeproj -target MLXServer -configuration Debug build
```

The app runs as a **menu bar extra** (no Dock icon — `LSUIElement`). Click its
icon (a circle) next to the clock to open the control panel. The icon shape
tracks the server state:

| Icon | State |
|------|-------|
| `○` circle | stopped |
| `◌` circle.dotted | starting / stopping |
| `●` circle.fill | running |
| `!` exclamationmark.circle | failed |

## Quitting

Because it's a menu-bar-only app (no Dock icon or menu bar), you quit it from
inside the panel:

- Click **Quit MLX Server** at the bottom of the panel, or
- press **⌘Q**.

Quitting first stops the model server and every process it spawned (SIGTERM,
then SIGKILL if anything lingers), and as a final safety net sweeps the
configured port to kill any `mlx_lm.server` still listening there — so you never
leave an orphaned server holding the port.

### Can't delete the app ("it's in use")

If you try to drag `MLXServer.app` out of Applications (or empty the Trash) and
macOS says it's **in use**, that just means the app is still running — the
running process holds the `.app` bundle open. Quit it first, then delete:

1. Quit from inside the app (**Quit MLX Server** or **⌘Q**), or quit it from a
   terminal:
   ```bash
   osascript -e 'tell application "MLXServer" to quit'
   ```

2. If that doesn't work (or it already crashed and left the process behind),
   find and kill the leftover process:
   ```bash
   pkill -f '/Applications/MLXServer.app/Contents/MacOS/MLXServer'
   ```

   (If the app lives elsewhere, point the path at wherever you installed it.)

Then delete `MLXServer.app` as usual. You can confirm nothing is left running
with:

```bash
ps aux | grep -iE 'MLXServer|mlx_lm.server' | grep -v grep
```

## How it finds `mlx_lm.server`

GUI apps don't inherit your shell `PATH`, so the app auto-detects the binary by
checking common install locations (`/opt/anaconda3/bin/mlx_lm.server`,
`/opt/homebrew/bin/…`, `~/miniconda3/bin/…`, …) and falls back to asking your
login shell (`zsh -ic "command -v mlx_lm.server"`). If it still can't find it,
paste the full path into **Advanced → mlx_lm.server path** (blank = auto-detect).

## Adding more models later

Edit `ServerController.availableModels` in `MLXServer/ServerController.swift`:

```swift
static let availableModels: [ModelOption] = [
    ModelOption(repoID: "mlx-community/Qwen3.5-35B-A3B-4bit",
                displayName: "Qwen3.5-35B-A3B (4-bit)",
                profile: ModelProfile(maxContext: 262_144, thinking: .toggleable, weightGB: 18),
                params: "35B (3B active)",
                summary: "Flagship Qwen MoE — the strongest agentic coding and reasoning here.",
                highlights: ["Agent", "MoE 3B active", "262K ctx"]),
    ModelOption(repoID: "mlx-community/Qwen2.5-Coder-7B-Instruct-4bit",
                displayName: "Qwen2.5-Coder-7B-Instruct (4-bit)",
                profile: ModelProfile(maxContext: 32_768, thinking: .none, weightGB: 4.28),
                params: "7B",
                summary: "Dedicated code model — strong at snippets and refactors.",
                highlights: ["Code", "Fast", "No thinking", "32K ctx"]),
    ModelOption(repoID: "mlx-community/Qwen3.8-27B-Uncensored-OptiQ-4bit",
                displayName: "Qwen3.8-27B Uncensored OptiQ (4-bit)",
                profile: ModelProfile(maxContext: 262_144, thinking: .toggleable, weightGB: 19.8,
                                      requiresOptiQ: true),
                params: "27B",
                summary: "Reduced-refusal Qwen3.8 in OptiQ mixed 4/8-bit — experimental.",
                highlights: ["Uncensored", "OptiQ", "Experimental"]),
    ModelOption(repoID: "mlx-community/Qwen4-35B-A3B-3bit-text",
                displayName: "Qwen4-35B-A3B (3-bit, text-only)",
                profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 24.32,
                                      requiresQwen4: true),
                params: "35B (3B active)",
                summary: "Text-only Qwen4 in 3-bit — the smallest Qwen4 build.",
                highlights: ["Agent", "Text-only", "3-bit", "1M ctx"]),
    ModelOption(repoID: "mlx-community/Your-New-Model-4bit",
                displayName: "Your New Model (4-bit)",
                profile: ModelProfile(maxContext: 32768, thinking: .none, weightGB: 4),
                params: "…",
                summary: "…",
                highlights: ["…"]),
]
```

**Capability tags.** The *first* entry in `highlights` must be the model's primary
capability, drawn from a fixed vocabulary: `Agent` (agentic / tool-calling
oriented), `Code`, `Chat`, `Reasoning`, `Pentesting`, `Uncensored`.
Add modifiers after it when true: `OptiQ`, `Distill`. There is **no `Vision`
tag** — image input isn't served: `mlx_lm.server`'s image-processor registry only
implements `muse_spark`, so `load_processor()` returns `None` for every model and
an `image_url` content part is rejected. These tags are rendered as `#hashtags`
under the selected model and mirrored in the main `README.md` table.

The same description + tag must also reach the **CLI** picker: `setup.sh` mirrors
`summary` → `MODELS_DESC` and `highlights[0]` → `MODELS_TAG` (parallel arrays, in
`MODELS_REPO` order). Update those two arrays with every new model, or the model
appears in `./setup.sh`'s list with no tag and no description.

**Every model is served with full tool/agent capability.** There is no
`agentNote` restriction — `summary` carries any special note (e.g. "enable
thinking").

Each model carries a **profile** with seven fields:

- `maxContext` — the model's maximum context length (its
  `max_position_embeddings`); this is the upper bound for the **Context window**
  setting. The actual `limit.context` written to OpenCode is the user's context
  window (default 32768), never exceeding `maxContext`.
- `thinking` — a `ThinkingMode` enum: `.toggleable` (template accepts
  `enable_thinking` and mlx-lm extracts the reasoning cleanly — the **Thinking
  mode** toggle is shown), `.alwaysOn` (always reasons, no toggle), or `.none`
  (no thinking channel — the toggle is disabled).
- `weightGB` — weight RAM in **decimal GB = safetensors bytes ÷ 1e9**, used by the
  memory-safety guard. Read real file sizes from
  `GET https://huggingface.co/api/models/{repo}/tree/main` — the HF
  `safetensors.total` API field under-reports, so don't use it.
- `rotatingKVCache` — true for models whose KV cache is mlx_lm's
  `RotatingKVCache` (Gemma 4, Ministral 3, Llama 3.2 sliding-window, GPT-OSS);
  these skip `--kv-bits` (no quantized form yet).
- `requiresOptiQ` — true for OptiQ-quantized models (mixed 4/8-bit + MTP
  sidecar); they launch through `python -c "import optiq; …"` and need the
  `mlx-optiq` package.
- `requiresQwen4` — true for Qwen4 (`qwen4_moe`) checkpoints; no released
  mlx-lm ships that architecture, so they launch through the bundled
  `mlx_qwen4` registration (`python -c "…register(); …"`). oMLX ≥ 0.8.5 runs
  them natively. Mirror in `QWEN4_MODELS` (`start_server.sh`).
- `requiresTrustRemoteCode` — true when the repo ships a custom remote-code
  tokenizer (`auto_map` in tokenizer_config.json — the Qwen4 oQ-e/affine8
  builds and some third-party converts); adds `--trust-remote-code`, and the
  tokenizer needs `tiktoken`. Mirror in `TRUST_REMOTE_CODE_MODELS`.

The **Max tokens** output limit is *not* per-model — every Qwen3-family model
generates at most 32,768 tokens per response, so it lives as a single constant
(`ModelDefaults.maxOutputTokens`).

`thinking` (on/off) is a **per-model** preference: each model remembers its own
toggle state independently, defaulting to **off**.

Download the model first (the server also auto-downloads on first launch). The
selected model is remembered across launches.

> Only use a model whose tool-call format `mlx_lm.server` can actually parse —
> for agent work that's the Qwen3-family and Qwen4 models. See the main repo
> `README.md`.
