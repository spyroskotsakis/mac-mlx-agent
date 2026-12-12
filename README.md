# Mac Local AI Setup with Xcode Support

A fully **local** AI stack for Apple Silicon: run local models with **MLX** behind
an OpenAI-compatible **MLX-LM server**, and drive it from a native **macOS
menu-bar app** or the **CLI** — no cloud, no API keys. Xcode, OpenCode, and Claude
Code all talk to your own model on `127.0.0.1:8080/v1`.

<p align="center">
  <img src="docs/mlx-server-1.png" alt="MLX Server menu-bar app" width="360">
  <img src="docs/mlx-server-2.png" alt="MLX Server menu-bar app" width="360">
</p>

**MLX Server** is a native **macOS menu-bar app** — pick a model, click **Start**,
and it serves a local OpenAI-compatible API for Xcode, OpenCode, and Claude Code.
It installs `mlx-lm` (and `mlx-optiq`, for OptiQ models), downloads the model, and
writes the OpenCode + Claude Code configs for you.

Prefer the terminal? The **same 52-model stack** runs from the **CLI** —
[`setup.sh`](#quick-start-one-command-non-gui) installs the prerequisites and
downloads a model, then [`start_server.sh`](#step-3-start-the-server) starts the
server with the same memory-safety and sampling flags the app uses.

Run a fully **local** agentic AI stack on an Apple Silicon Mac — no cloud, no API
keys — and use it as the model behind your coding agents and Xcode itself.

It works with:

- **Xcode** (its "Add an ACP Agent" flow, through OpenCode's `acp` server)
- **Claude Code** (the CLI, pointed at the local model through a bridge)
- **OpenCode** (the open-source coding agent)

Everything runs on your own hardware. Your code never leaves your Mac.

## Quick start — install the macOS app

Paste this into Terminal to download and install the latest **MLX Server**
menu-bar app — no Gatekeeper prompt, because the download goes through `curl`
rather than a browser:

```bash
curl -fsSL https://raw.githubusercontent.com/spyroskotsakis/mac-mlx-agent/main/install.sh | bash
```

Then open **MLX Server**, pick a model, and click **Start**. It installs `mlx-lm`
(and `mlx-optiq`, if you pick an OptiQ model), downloads the model, and sets up
OpenCode and Claude Code automatically — so you can skip the manual steps below.
Prefer to download the zip yourself? See
[Use the menu-bar app](#use-the-menu-bar-app-recommended).

---

> ## ⚠️ Claude Code is crashing — use OpenCode instead
>
> **Claude Code is currently crashing on the local model** (its ~85k-token system
> prompt stalls or returns empty, and it can wedge the server's generation
> thread). **For now, use [OpenCode](#use-it-in-opencode) for local agent work** —
> it sends a far smaller prompt, caches reliably, and is the agent this project
> tests against. See [Which agent to use](#which-agent-to-use). This note will be
> removed when Claude Code is usable again.

---

## What is MLX — and why this is interesting

### MLX, in a paragraph

**MLX** is Apple's open-source machine-learning framework for Apple Silicon
(M-series Macs, M1–M5). It runs models on the GPU and Neural Engine through Metal,
and — critically — it uses the Mac's **unified memory**: the CPU and GPU share
one pool of RAM instead of copying data back and forth over a bus. That single
feature is what makes running a ~19 GB, 35-billion-parameter model on a laptop
practical at all.

**MLX-LM** is the LLM toolkit built on top of MLX (`pip install mlx-lm`). It can
load, run, quantize, and fine-tune models, and it ships **`mlx_lm.server`** — a
small HTTP server that loads a model and exposes it behind the same
**OpenAI chat-completions API** (`POST /v1/chat/completions`) that ChatGPT and
most AI libraries already speak, including tool calling.

### The MLX ecosystem — and where the models come from

All the models used here come from the **[`mlx-community`](https://huggingface.co/mlx-community)
organization on Hugging Face** — a community org hosting **pre-converted,
Apple-Silicon-ready model weights** (already quantized and in MLX format), so you
can run them straight from `mlx-lm` or integrate them into your own apps without
doing the conversion yourself.

MLX isn't just for chat — it's a small family of packages:

| Package | What it does |
|---------|--------------|
| **`mlx-lm`** | LLM text generation + fine-tuning (what this repo uses). |
| **`mlx-swift-examples`** | A Swift package to run MLX models in native apps. |
| **`mlx-vlm`** | Vision Language Models (inference + fine-tuning). |
| **`mlx-audio`** | Text-to-speech, speech-to-text, and speech-to-speech. |

**Quick start for LLMs** (from the `mlx-community` README):

```bash
pip install mlx-lm
mlx_lm.generate --model mlx-community/Qwen3-4B-Instruct-2507-4bit --prompt "hello"
mlx_lm.chat        # a chat REPL; context is preserved across turns
```

**Convert & quantize your own model** — and optionally upload it back to the
`mlx-community` org:

```bash
mlx_lm.convert --model Qwen/Qwen3-4B-Instruct-2507 -q
mlx_lm.convert --model Qwen/Qwen3-4B-Instruct-2507 -q \
  --upload-repo mlx-community/Qwen3-4B-Instruct-2507-4bit
```

For more (image generation with Flux/Stable Diffusion, LoRA fine-tuning, Whisper,
CLIP/LLaVA, and other examples), see the
[MLX Examples repo](https://github.com/ml-explore/mlx-examples).

### The MLX server, concretely

In this repo, `mlx_lm.server` loads `Qwen3.5-35B-A3B-4bit` into memory and
listens on `http://127.0.0.1:8080/v1`, where your model is reachable as
`default_model`. Because the API is OpenAI-compatible, **anything that can point
at an OpenAI-compatible URL can use it** — Xcode, Claude Code, OpenCode, a bare
`curl`, or your own app.

### Why this setup is interesting

| If someone cares about… | The point |
|-------------------------|-----------|
| **Privacy** | Your source code and prompts never leave the Mac — no cloud upload, no training on your code. |
| **Cost** | After the hardware, inference is unlimited with no per-token meter. |
| **Offline use** | Flights, bad Wi-Fi, or air-gapped machines — it still works. |
| **Control** | You own the model: swap it, quantize it, fine-tune it, pin a version. No vendor ToS changes or deprecations. |
| **"Is it a toy?"** | No — tool calling + reasoning drive a real agent that edits files, runs builds, and writes apps. |

In short: **one local model becomes the engine behind your whole dev toolchain.**
The same `127.0.0.1:8080/v1` endpoint powers Xcode's in-editor assistant, Claude
Code's CLI, and OpenCode, with nothing round-tripping to a cloud provider.

The honest tradeoff: a local 35B MoE is not a frontier cloud model — for the
hardest problems a hosted model can still win. But for most day-to-day coding,
"private, free, offline, and yours" is the reason to use it. See
[Performance notes](#performance-notes) and
[Caveats](#caveats-be-realistic) for the realistic picture.

---

## The stack (4 layers)

```
┌─────────────────────────────────────────────────────┐
│  Agent   — Xcode, Claude Code, OpenCode, any tool   │
│            that speaks the OpenAI chat-completions  │
│            protocol                                 │
├─────────────────────────────────────────────────────┤
│  MLX-LM server  — OpenAI-compatible HTTP server      │
│            (tool calling + reasoning support)        │
├─────────────────────────────────────────────────────┤
│  MLX-LM  — load / run / quantize / fine-tune LLMs    │
│            (CLI + Python API)                        │
├─────────────────────────────────────────────────────┤
│  MLX  — Apple's array framework for Apple Silicon    │
│            (Metal acceleration, memory management)   │
└─────────────────────────────────────────────────────┘
```

The one detail that makes everything connect: **the MLX-LM server exposes your
model under the name `default_model`** and serves a standard OpenAI API on
`http://127.0.0.1:8080/v1`. Any tool that can point at an OpenAI-compatible URL
can use it.

---

## Backends

The app runs **one inference backend at a time**, selected in the **Backend** picker:

- **MLX (default)** — Apple's `mlx_lm.server` on port `8080`, no API key. This is what every
  fresh install and upgrade uses, and what all the Steps below describe.
- **oMLX** — an opt-in second runtime on port `8000` with its own API key. Select it in the
  app's **Backend** picker, run `./setup.sh --backend omlx`, or `./start_server.sh --backend omlx`.
- **oMLX (M5 optimized)** — an oMLX launch profile for the Apple M5 Neural Accelerators
  (macOS 26.2+). Only shown on M5 Macs.
- **Kaggle (experimental)** — an opt-in remote backend: a local adapter on port `8001`
  (no API key in client configs) drives a private Kaggle notebook session with free-tier
  GPUs. Select it in the app's **Backend** picker, or `./setup.sh --backend kaggle` /
  `./start_server.sh --backend kaggle`. See [Kaggle backend](#kaggle-backend-experimental).

Switching backends rewrites the OpenCode and Claude Code (LiteLLM) configs to the active
backend's port and API key automatically. MLX stays the default; missing or invalid
preferences always fall back to MLX silently.

### Installing oMLX

oMLX is optional — you only need it if you pick the oMLX backend. Install it from the app's
**Requirements** tab (one-click **Install** button) or manually:

```bash
# Option 1 — Homebrew (recommended)
brew tap jundot/omlx https://github.com/jundot/omlx
brew install jundot/omlx/omlx

# Option 2 — DMG
# Download from https://github.com/jundot/omlx/releases and install it.
```

> **Qwen4 needs oMLX ≥ 0.8.5.** Qwen4 (`qwen4_moe`) support landed in oMLX 0.8.5;
> older versions can't load it (the app warns, and `start_server.sh` refuses with
> upgrade instructions). The MLX backend serves Qwen4 at any oMLX version — or
> with no oMLX at all — through the bundled `mlx_qwen4` runtime.

### oMLX memory guard

Unlike MLX (whose mmap'd weights over-commit and load even when RAM is tight), oMLX runs a
**memory guard** that hard-refuses a model that doesn't fit the Mac's *currently-free* RAM —
a `507 … does not fit` in the log. The guard tier — set in the app's **Advanced → oMLX memory
guard**, or `MEMORY_GUARD=… ./start_server.sh --backend omlx` — decides how much RAM stays free:

| Tier | Keeps free | Effect |
|------|-----------|--------|
| **Safe** | ~20% of RAM | Most conservative; refuses larger models. |
| **Balanced** *(default)* | ~8% of RAM | oMLX's own default. |
| **Aggressive** | ~2% of RAM | Compresses half of other apps' memory to fit a bigger model. |
| **Off** | nothing | No guard — a model that overflows free RAM can take the whole Mac down. |

For a `507 does not fit`, the safest fix is a smaller model; raise the tier to Aggressive/Off
only if you accept a sluggish machine or the risk of a whole-machine OOM.

### Kaggle backend (experimental)

Run inference on Kaggle's free-tier GPUs (dual T4) from the same local contract. A small
**adapter process** on `127.0.0.1:8001` exposes the same OpenAI-compatible API as the local
backends, so OpenCode, curl, and the OpenAI SDK work unchanged; internally it provisions a
**private** Kaggle notebook session (`{username}/mlserver-inference`, internet enabled only
for Hugging Face downloads) and tracks your GPU quota. No PyTorch/CUDA is installed on your
Mac — remote inference dependencies live only inside the Kaggle notebook.

```bash
./setup.sh --backend kaggle      # isolated venv + adapter + manifest (no local weights)
./kaggle.sh auth                 # browser login or KGAT token -> macOS Keychain
./start_server.sh --backend kaggle "Qwen/Qwen3-8B"
./kaggle.sh status               # session state + GPU quota (same numbers as the app)
./kaggle.sh doctor               # venv / imports / credentials checks
```

- **Models:** the remote manifest (`./kaggle.sh models`) — `Qwen/Qwen3-4B`, `Qwen/Qwen3-8B`
  (baseline), `Qwen/Qwen3-14B` (4-bit, dual T4). These are upstream Transformers repos; they
  never enter the local MLX/oMLX model list and are never downloaded to your Mac.
- **Quota tracking:** a local ledger (`usage.json`) of session wall-clock GPU time and
  per-request tokens over a rolling 7-day UTC window — cap 30 h/week (configurable),
  warnings at 80 %/95 %, and a **hard stop (default on)** that refuses new sessions at the
  cap. Kaggle exposes no machine-readable quota API, so reconcile with the authoritative
  number on [kaggle.com/settings](https://www.kaggle.com/settings) ("Verify on Kaggle" in
  the app).
- **Credentials:** stored only in the macOS Keychain (`com.mlserver.kaggle`); never in
  files, logs, or process arguments.
- **Streaming / Claude Code:** the verified transport is batch file-poll, which cannot
  produce genuine SSE. The adapter therefore serves **non-streaming** completions only and
  the app states that **Claude Code is unavailable** on this path (OpenCode/curl/SDK work).
  A Jupyter transport with real streaming is gated on live verification; nothing is faked.
- **Privacy / AUP (mandatory gate):** before the first remote request you must acknowledge
  that your code, prompts, and tool results are processed on external infrastructure, and
  that Kaggle's [Acceptable Use Policy](https://www.kaggle.com/aup) prohibits server farming
  and non-ML use — sustained use as a general-purpose coding API is subject to Kaggle's
  authorization and account-level enforcement. For confidential repositories, confirm you
  are authorized to transmit the content. This feature is experimental, free-tier only, and
  **not a production API host**.
- **Status:** session lifecycle, quota, and the error model are verified against mock
  responses; live Kaggle session/inference verification requires your Kaggle account
  (see `docs/Kaggle-Implementation-Research/PLAN.md`, gates L1–L4).

---

## Prerequisites

Everything the stack needs, grouped by what's **manual** (you install once) vs
**auto-installed/detected** (the app's one-click buttons or `setup.sh` handle it).
Both the menu-bar app and `setup.sh` detect each item and tell you exactly what's
missing, so a fresh machine shows its gaps up front.

**Manual (install yourself):**

- **Apple Silicon Mac** (M1 or newer) with enough unified memory for the model
  you pick (see the RAM guidance in Step 2). The app adapts its warnings to your
  Mac's actual RAM.
- **macOS 14+** (Sonoma) — the app's minimum.
- **Python 3.10+** with `pip`. Everything runs on Python — `mlx-lm`, the `hf`
  download tool, and the server itself. Install with `xcode-select --install`
  (provides `/usr/bin/python3`), `brew install python@3.12`, or python.org.
- **Xcode 26** or newer (for the Xcode integration; Xcode 26.2+ recommended).
- **~19 GB free disk** for the default Qwen3.5-35B-A3B MoE (4-bit).

**Auto-installed / detected (each missing item shows a warning + a fix):**

| Dependency | Why it's needed | Missing → the app does |
|---|---|---|
| **Python 3** | base runtime for mlx-lm, `hf`, and the server | warning + "How to install Python" instructions |
| **mlx-lm** (`mlx_lm.server`) | the local server | one-click **Install** (`pip install mlx-lm uvicorn fastapi tiktoken huggingface_hub 'brotli>=1.2.0'`) |
| **mlx-optiq** | second runtime for OptiQ (mixed 4/8-bit + MTP) models | one-click **Install** (`pip install mlx-optiq`) — only needed for the OptiQ models |
| **tiktoken** | tokenizer library for the Qwen4 oQ-e/affine8 remote-code tokenizers | one-click **Install** (`pip install tiktoken`) — only shown for those models |
| **oMLX** | optional second inference backend (port 8000) | one-click **Install** (`brew tap jundot/omlx && brew install jundot/omlx/omlx`, or the DMG) — only needed if you pick the oMLX backend |
| **`hf` CLI** (`huggingface_hub`) | downloads models | one-click **Install** (`pip install huggingface_hub 'brotli>=1.2.0'`) |
| **Model files** | the weights to serve | one-click **Download** with a progress bar |
| **OpenCode** | recommended agent | "How to install OpenCode" fold-out (not pip — manual) |
| **OpenCode config** | points OpenCode at the server | one-click **Set up** |
| **Claude Code** | optional agent | "How to install Claude Code" fold-out |
| **Claude Code profile** | points Claude Code at the bridge | one-click **Set up** |
| **LiteLLM** | Anthropic→OpenAI bridge for Claude Code | one-click **Install** into its own venv |
| **LiteLLM config** | bridge config | one-click **Set up / Update** |

- **Node.js is not a direct requirement**, but OpenCode and Claude Code are Node
  CLIs, so Node gets installed by their installers (`npm`/`nvm`). The app detects
  those CLIs, not Node itself.
- **No Hugging Face account is needed.** All models are public `mlx-community`
  repos; `hf download` works anonymously, and the app never asks for a token.

When the app opens, a **"Missing prerequisites"** banner lists everything still
needed (Python included) so you know at a glance what to install and where.

---

## Quick start — one command (non-GUI)

Skip the manual steps below: `setup.sh` checks every prerequisite, installs
what's missing (`mlx-lm`, `mlx-optiq`, `hf`/`huggingface_hub`, `uvicorn`/`fastapi`,
the LiteLLM venv, and the OpenCode CLI), then downloads a model of your choice and
writes the OpenCode + Claude Code configs that point at it.

```bash
./setup.sh                                          # check + install + pick a model (interactive menu)
./setup.sh --check                                  # only report status, install nothing
./setup.sh --yes                                    # non-interactive: install everything + the default model
./setup.sh --model mlx-community/Qwen3-14B-4bit     # a specific model
./setup.sh --context 32768                          # cap the context window (default 32768)
./setup.sh --backend omlx                           # use + install the oMLX backend (default mlx)
./setup.sh --project-config --model <id>            # write ./opencode.jsonc for this project
```

The menu offers the same 84 models as the app (see the table in Step 2).
`--project-config` writes a project-level `opencode.jsonc` into the directory you
run it from (no install, no download), so each agent project can control and see
its own context / output / sampling — the values the app writes to the global
`~/.config/opencode/opencode.jsonc` otherwise. Server-side values (KV bits, prompt
cache, top-k, thinking) are listed in the file's header for visibility but stay
set by the app / `start_server.sh`.
Everything below is the manual, step-by-step version of what `setup.sh` does.

---

## Step 1 — Install MLX-LM

```bash
pip install mlx-lm uvicorn fastapi tiktoken huggingface_hub 'brotli>=1.2.0'
```

This pulls in `mlx`, `mlx-metal`, `mlx-lm`, and its CLI tools; `uvicorn`/`fastapi`
back the server, `tiktoken` is needed by the Qwen4 oQ-e remote-code tokenizers,
and `huggingface_hub` (the `hf` CLI) + `brotli` handle model downloads.

> **OptiQ models need a second runtime.** The two OptiQ-quantized models
> (`Qwen3.8-27B-Uncensored-OptiQ-4bit`, `Qwen3.8-27B-OBLITERATED-OptiQ-4bit`) are
> mixed 4/8-bit-per-layer with an MTP sidecar that stock `mlx_lm.server` can't
> load. Install `mlx-optiq` (which registers the architecture) into the same
> Python env:
>
> ```bash
> python3 -m pip install --upgrade mlx-optiq
> ```
>
> `start_server.sh` and the app both launch those models through
> `python -c "import optiq; from mlx_lm.server import main; main()"` automatically.

> **Qwen4 models need no extra install.** No released mlx-lm ships `qwen4_moe`
> yet, so `start_server.sh` and the app register the vendored
> [`mlx_qwen4/`](mlx_qwen4/README.md) architecture in memory at launch (the same
> hand-off as OptiQ). The oQ-e/affine8 builds' remote-code tokenizer additionally
> needs `tiktoken` (included above) and gets `--trust-remote-code` automatically.
> On the oMLX backend, Qwen4 needs oMLX ≥ 0.8.5 instead.

> **Note:** `mlx-lm` upgrades `transformers`/`tokenizers` to recent versions.
> If you share a Python env with `litellm`, `sentence-transformers`, or
> `langchain-openai`, double-check those still work afterwards.

---

## Step 2 — Pick and download a model

The model must be **MLX format** — i.e. a pre-converted weight from the
[`mlx-community` organization on Hugging Face](https://huggingface.co/mlx-community).
The Qwen3-family and Qwen4 models are the ones that **support tool calling** reliably for
agents (Xcode / OpenCode / Claude Code); the rest are great for chat and
generation but aren't the pick for agentic work. Pick one that fits your RAM;
4-bit weights ≈ (parameters in billions) × 0.55 GB, 8-bit ≈ × 1 GB.

**Capability tags.** Each model is labeled with a short primary tag so you can
tell at a glance what it can and can't do:

| Tag | What it means |
|---|---|
| **Agent** | agentic / tool-calling oriented |
| **Code** | strong code generation |
| **Chat** | general assistant / generation |
| **Reasoning** | extended reasoning / thinking |
| **Pentesting** | security / offensive |
| **Uncensored** | reduced-refusal (safety training removed) |

There is **no `Vision` tag** — no model here serves image input (see below).
The same tags appear as `#hashtags` under the selected model in the menu-bar app,
and are mirrored in the table's **Agent** column.

| Model | Params | Weight (RAM) | Max context | Thinking | Agent | Notes |
|-------|:------:|-------------------|-------------|----------|:-----:|-------|
| `mlx-community/Qwen3.5-35B-A3B-4bit` | 35B (3B active) | 18 GB | 262,144 | ✅ | ✅ | **Default.** MoE coder (3B active → fast); tool calls parse reliably. |
| `mlx-community/Qwen3.6-35B-A3B-4bit` | 35B (3B active) | 18 GB | 262,144 | ✅ | ✅ | MoE coder (3B active), newer sibling of the default. |
| `ornith-ai/Ornith-1.5-35B-A3B-MLX-4bit` | 35B (3B active) | 19.51 GB | 262,144 | ✅ | — | Ornith self-improving coding MoE (Qwen3.5-based). |
| `mlx-community/Qwen3.8-27B-4bit` | 27B | 14 GB | 262,144 | ✅ | ✅ | 27B mid-size option. |
| `mlx-community/Qwen3-14B-4bit` | 14B | 7 GB | 40,960 | ✅ | ✅ | Smaller; natural pick for "concurrent requests" mode. |
| `mlx-community/Qwen3.5-9B-4bit` | 9B | 6 GB | 262,144 | ✅ | ✅ | Compact daily driver. |
| `mlx-community/Qwen2.5-Coder-7B-Instruct-4bit` | 7B | 4.28 GB | 32,768 | — | — | Code specialist. |
| `mlx-community/Qwen3.5-4B-4bit` | 4B | 3.03 GB | 262,144 | ✅ | ✅ | Tiny + long context. |
| `mlx-community/Qwen3.5-2B-4bit` | 2B | 1.72 GB | 262,144 | ✅ | ✅ | Smallest Qwen. |
| `RolanDorisTech/Qwen3.8-4B-Distill-MLX-4bit` | 4B | 2.49 GB | 262,144 | ✅ | — | Community Qwen3.8-4B distill (oQe 4-bit). |
| `RolanDorisTech/Qwen3.8-2B-Distill-MLX-4bit` | 2B | 1.11 GB | 262,144 | ✅ | — | Community Qwen3.8-2B distill (oQe 4-bit). |
| `mlx-community/Qwen4-35B-A3B-4bit` | 35B (3B active) | 32.15 GB | 1,048,576 | ✅ | ✅ | **Qwen4 flagship** MoE + 20B n-gram; long-horizon agentic coding, native 1M context. |
| `mlx-community/Qwen4-35B-A3B-4bit-text` | 35B (3B active) | 31.26 GB | 1,048,576 | ✅ | ✅ | Qwen4 text-only conversion (vision weights stripped). |
| `mlx-community/Qwen4-35B-A3B-8bit` | 35B (3B active) | 59.88 GB | 1,048,576 | ✅ | ✅ | Qwen4 8-bit — highest-quality standard quant; large-RAM Mac. |
| `mlx-community/Qwen4-35B-A3B-6bit` | 35B (3B active) | 46.03 GB | 1,048,576 | ✅ | ✅ | Qwen4 6-bit — quality/RAM middle ground. |
| `mlx-community/Qwen4-35B-A3B-6bit-text` | 35B (3B active) | 45.14 GB | 1,048,576 | ✅ | ✅ | Qwen4 6-bit, text-only. |
| `mlx-community/Qwen4-35B-A3B-3bit` | 35B (3B active) | 25.22 GB | 1,048,576 | ✅ | ✅ | Qwen4 3-bit — smallest standard quant. |
| `mlx-community/Qwen4-35B-A3B-3bit-text` | 35B (3B active) | 24.32 GB | 1,048,576 | ✅ | ✅ | Qwen4 3-bit, text-only — the smallest Qwen4 build. |
| `mlx-community/Qwen4-35B-A3B-oQ4e-mtp` | 35B (3B active) | 35.22 GB | 1,048,576 | ✅ | ✅ | oMLX oQ4e mixed-precision + MTP — flagship oMLX build; needs `--trust-remote-code`. |
| `mlx-community/Qwen4-35B-A3B-oQ6e-mtp` | 35B (3B active) | 48.72 GB | 1,048,576 | ✅ | ✅ | oMLX oQ6e + MTP; needs `--trust-remote-code`. |
| `mlx-community/Qwen4-35B-A3B-oQ8e-mtp` | 35B (3B active) | 62.05 GB | 1,048,576 | ✅ | ✅ | oMLX oQ8e + MTP — near-8-bit quality; needs `--trust-remote-code`. |
| `mlx-community/Qwen4-35B-A3B-oQ3e-mtp` | 35B (3B active) | 30.86 GB | 1,048,576 | ✅ | ✅ | oMLX oQ3e + MTP — compact oQ build; needs `--trust-remote-code`. |
| `mlx-community/Qwen4-35B-A3B-oQ5e-mtp` | 35B (3B active) | 41.86 GB | 1,048,576 | ✅ | ✅ | oMLX oQ5e + MTP — mid-tier oQ build; needs `--trust-remote-code`. |
| `mlx-community/Qwen4-35B-A3B-oQ2.5e-mtp` | 35B (3B active) | 27.83 GB | 1,048,576 | ✅ | ✅ | oMLX oQ2.5e + MTP — smallest oQ build; plain tokenizer. |
| `mlx-community/Qwen4-35B-A3B-oQ4h` | 35B (3B active) | 34.67 GB | 1,048,576 | ✅ | ✅ | oMLX oQ4h — 8-bit hyper-connection projections; plain tokenizer, no MTP. |
| `mlx-community/Qwen4-35B-A3B-oQ4h-mtp` | 35B (3B active) | 35.18 GB | 1,048,576 | ✅ | ✅ | oMLX oQ4h + MTP; plain tokenizer. |
| `mlx-community/Qwen4-35B-A3B-oQ8h` | 35B (3B active) | 60.14 GB | 1,048,576 | ✅ | ✅ | oMLX oQ8h — high-quality oQ build; plain tokenizer. |
| `mlx-community/Qwen4-35B-A3B-oQ8h-mtp` | 35B (3B active) | 61.05 GB | 1,048,576 | ✅ | ✅ | oMLX oQ8h + MTP; plain tokenizer. |
| `mlx-community/Qwen4-35B-A3B-affine8-mtp` | 35B (3B active) | 60.8 GB | 1,048,576 | ✅ | ✅ | Uniform affine 8-bit + MTP (full payload); needs `--trust-remote-code`. |
| `mlx-community/Devstral-Small-2-24B-Instruct-2512-4bit` | 24B | 15.10 GB | 393,216 | — | — | Mistral coding specialist. |
| `mlx-community/gemma-4-12B-it-qat-4bit` | 12B | 10.99 GB | 262,144 | — | — | Google, multilingual. |
| `mlx-community/Ministral-3-8B-Instruct-2512-4bit` | 8B | 5.60 GB | 262,144 | — | — | Edge/on-device, multilingual. |
| `mlx-community/gemma-4-e4b-it-4bit` | 4.5B effective | 5.15 GB | 131,072 | — | — | Efficient. |
| `mlx-community/gemma-4-e2b-it-4bit` | 2.3B effective | 3.55 GB | 131,072 | — | — | Small. |
| `mlx-community/Ministral-3-3B-Instruct-2512-4bit` | 3B | 2.75 GB | 262,144 | — | — | Tiny, multilingual. |
| `mlx-community/Llama-3.2-3B-Instruct-4bit` | 3B | 1.81 GB | 131,072 | — | — | On-device, multilingual. |
| `mlx-community/Qwen3-Coder-Next-4bit` | 80B (3B active) | 44.84 GB | 262,144 | — | — | Next-gen Qwen coder MoE (10 active). |
| `mlx-community/Qwen3-Coder-30B-A3B-Instruct-4bit` | 30B (3B active) | 17.18 GB | 262,144 | — | — | Coder MoE; drops the `<tool_call>` wrapper. |
| `mlx-community/DeepSeek-R1-Distill-Qwen-32B-4bit` | 32B | 18.43 GB | 131,072 | — | — | DeepSeek-R1 reasoning distilled into Qwen 32B. |
| `mlx-community/gpt-oss-120b-MXFP4-Q8` | 117B (5.1B active) | 63.39 GB | 131,072 | — | — | OpenAI's 120B MoE; thinking model (needs a maxed-out Mac). |
| `mlx-community/gpt-oss-20b-MXFP4-Q8` | 21B (3.6B active) | 12.08 GB | 131,072 | — | — | OpenAI's 20B MoE; thinking model. |
| `mlx-community/gemma-4-26B-A4B-it-qat-4bit` | 26B (4B active) | 15.61 GB | 262,144 | — | — | Google 26B-A4B MoE, **QAT** (quantization-aware) 4-bit — the higher-quality build. |
| `mlx-community/gemma-4-26b-a4b-it-4bit` | 26B (4B active) | 15.34 GB | 262,144 | — | — | Google 26B-A4B MoE, **standard (non-QAT)** 4-bit — same assistant, slightly smaller with a small quality tradeoff. |
| `mlx-community/GLM-4.7-Flash-4bit` | 30B (3B active) | 16.85 GB | 202,752 | ✅ | — | Zhipu GLM-4.7-Flash MoE. |
| `mlx-community/LFM2-24B-A2B-4bit` | 24B (2B active) | 12.49 GB | 128,000 | — | — | Liquid AI 24B-A2B MoE. |
| `mlx-community/LFM2.5-1.2B-Instruct-4bit` | 1.2B | 0.66 GB | 128,000 | — | — | Liquid AI tiny 1.2B. |
| `mlx-community/Apertus-8B-Instruct-2509-bf16` | 8B | 16.11 GB | 65,536 | ✅ | — | Swiss AI Apertus 8B Instruct — general assistant with tool calling and thinking; BF16. |
| `tthoman79/WhiteRabbitNeo-V3-7B-mlx-8bit` | 7B | 7.62 GB | 32,768 | — | — | **Pentesting** — code review, vuln discussion, DevSecOps (Qwen2.5-Coder fine-tune); 8-bit. |
| `tthoman79/Foundation-Sec-8B-Reasoning-mlx-8bit` | 8B | 8.03 GB | 131,072 | — | — | **Pentesting** — findings analysis, vuln prioritization, threat modeling; 8-bit. |
| `ahmedandaloes/CyberStrike-OffSec-35B-MLX-6bit` | 35B (3B active) | 28.17 GB | 262,144 | — | — | **Pentesting** — offensive-security Qwen3.6-35B-A3B MoE (red-team, pen-testing, CTF); 6-bit. |
| `MK4-Research/LOREA-cyber-v5.5` | 9B | 5.04 GB | 1,048,576 | ✅ | — | **Pentesting** — guarded cybersecurity Qwen3.5 (Qwythos 9B); security analysis, CTFs, reverse engineering. |
| `sahilchachra/Qwensploit-V2-9B-MXFP4` | 9B | 5.67 GB | 1,048,576 | ✅ | — | **Pentesting** — red-team Qwensploit V2 9B (Qwen3.5); MXFP4. |
| `mlx-community/Apriel-1.5-15b-Thinker-CYBERSEC-MERGED-4bit` | 15B | 8.12 GB | 262,400 | — | — | **Pentesting** — cybersecurity Apriel-1.5-15B (LlaVA); 4-bit, vision latent. |
| `peculiar-ragdoll/Cyber-Tiel-Coder-35B-A3B-MLX-oQ4e` | 35B (3B active) | 21.63 GB | 262,144 | ✅ | — | **Pentesting** — coding + cybersecurity Qwen3.6-35B-A3B MoE (agentic tool-use); oQe 4-bit. |
| `Soaperloafidksum/LOREA-cyber-coder-30B-A3B-v5.1` | 30B (3B active) | 17.18 GB | 262,144 | — | — | **Pentesting** — security + reverse-engineering Qwen3-MoE coder; 4-bit, agent tool use. |
| `sahilchachra/Qwensploit-V2-9B-MXFP8` | 9B | 10.15 GB | 1,048,576 | ✅ | — | **Pentesting** — red-team Qwensploit V2 9B; MXFP8. |
| `UraionLabs/Uraion-Cyber-V1.0-MLX-oQ4e` | 35B (3B active) | 22.13 GB | 262,144 | ✅ | — | **Pentesting** — defensive-security Qwen3.5-35B-A3B MoE; oQe 4-bit. |
| `mlx-community/glm-4.7-flash-abliterated-8bit` | 30B (3B active) | 29.94 GB | 202,752 | ✅ | — | **Uncensored** — huihui-ai abliterated; 8-bit, experimental. |
| `mlx-community/GLM-4.7-Flash-Derestricted-8bit-gs32` | 30B (3B active) | 29.94 GB | 202,752 | ✅ | — | **Uncensored** — koute derestricted; 8-bit, experimental. |
| `Foresee/Qwen3.8-9B-heretic-uncensored-5bit-MLX` | 9B | 6.9 GB | 262,144 | ✅ | — | **Uncensored** — Qwen3.8-9B Heretic Uncensored; 5-bit, experimental. |
| `avan-ag/Qwen3.5-4B-Uncensored-MLX-4bit` | 4B | 2.37 GB | 262,144 | ✅ | — | **Uncensored** — Qwen3.5-4B (Heretic-based); 4-bit, experimental. |
| `froggeric/Qwen3.6-35B-A3B-Uncensored-Heretic-MLX-4bit` | 35B (3B active) | 20.40 GB | 262,144 | ✅ | — | **Uncensored** — Qwen3.6-35B-A3B Heretic Uncensored; 4-bit, experimental. |
| `FrostWolfAI/Frost-Cyber-Mini-Uncensored-v1.1-MLX-8bit` | 4B | 4.37 GB | 131,072 | ✅ | — | **Uncensored** — abliterated cybersecurity agentic tool-use (Spark2.5); 8-bit, needs thinking. |
| `FrostWolfAI/Frost-Cyber-Mini-Uncensored-v1.1-MLX` | 4B | 2.32 GB | 131,072 | ✅ | — | **Uncensored** — abliterated cybersecurity agentic tool-use (Spark2.5); 4-bit, needs thinking. |
| `cmdhawk/Cyber-Ornith-1.5-9B-OBLITERATED-MLX-6bit` | 9B | 7.28 GB | 262,144 | ✅ | — | **Uncensored** — obliterated Cyber-Ornith 9B; cybersecurity, terminal, Hermes-style tool calls. |
| `TheCluster/Qwen3.5-2B-Uncensored-HauhauCS-Aggressive-MLX-bf16` | 2B | 4.43 GB | 262,144 | ✅ | — | **Uncensored** — strongly uncensored Qwen3.5-2B (aggressive); BF16. |
| `AITRADER/Jackrong-Qwen3.5-2B-Claude-Reasoning-abliterated-fp16-MLX` | 2B | 4.43 GB | 262,144 | — | — | **Uncensored** — reasoning-distilled, abliterated Qwen3.5-2B; FP16. |
| `mlx-community/SmolLM3-3B-abliterated-bf16` | 3B | 6.15 GB | 65,536 | ✅ | — | **Uncensored** — general-purpose abliterated SmolLM3-3B; BF16. |
| `mlx-community/Qwen4-35B-A3B-Uncensored-v2-MLX-8bit` | 35B (3B active) | 61.6 GB | 1,048,576 | ✅ | — | **Uncensored** — Qwen4 Uncensored v2; 8-bit + MTP, experimental. |
| `mlx-community/Huihui-Qwen4-35B-A3B-abliterated-oQ3e-mtp` | 35B (3B active) | 30.86 GB | 1,048,576 | ✅ | — | **Uncensored** — huihui-ai abliterated Qwen4; oQ3e + MTP, experimental. |
| `mlx-community/Huihui-Qwen4-35B-A3B-abliterated-oQ6e-mtp` | 35B (3B active) | 48.72 GB | 1,048,576 | ✅ | — | **Uncensored** — huihui-ai abliterated Qwen4; oQ6e + MTP, experimental. |
| `mlx-community/Huihui-Qwen4-35B-A3B-abliterated-oQ8e-mtp` | 35B (3B active) | 62.05 GB | 1,048,576 | ✅ | — | **Uncensored** — huihui-ai abliterated Qwen4; oQ8e + MTP, experimental. |
| `AtomicChat/Qwen4-35B-A3B-Uncensored-MLX-AD-4bit` | 35B (3B active) | 35.55 GB | 1,048,576 | ✅ | — | **Uncensored** — AtomicChat abliterated Qwen4; 4-bit, experimental (needs 48 GB+ RAM). |
| `AtomicChat/Qwen4-35B-A3B-Uncensored-MLX-AD-3bit` | 35B (3B active) | 26.95 GB | 1,048,576 | ✅ | — | **Uncensored** — AtomicChat abliterated Qwen4; 3-bit, experimental (tight on 36 GB Macs). |
| `AtomicChat/Qwen4-35B-A3B-Uncensored-MLX-AD-2bit` | 35B (3B active) | 20.36 GB | 1,048,576 | ✅ | — | **Uncensored** — AtomicChat abliterated Qwen4; 2-bit, experimental (fits 36 GB Macs). |
| `nokeepai/Qwen4-35B-A3B-Unbound-MLX-4bit` | 35B (3B active) | 32.65 GB | 1,048,576 | ✅ | — | **Uncensored** — nokeepai Unbound Qwen4; 4-bit, experimental. |
| `hletrd/Qwen4-35B-A3B-Uncensored-MLX-8bit` | 35B (3B active) | 60.26 GB | 1,048,576 | ✅ | — | **Uncensored** — hletrd abliterated Qwen4; 8-bit, experimental. |
| `alexcovo/Qwen4-35B-A3B-OBLITERATED-MLX-4bit-text` | 35B (3B active) | 31.26 GB | 1,048,576 | ✅ | — | **Uncensored** — OBLITERATUS Qwen4, text-only; 4-bit, experimental. |
| `Studio-Research-M1/Qwen4-35B-A3B-Abliterated-oQ4e-FP16-MTP-MLX` | 35B (3B active) | 36.11 GB | 1,048,576 | ✅ | — | **Uncensored** — abliterated Qwen4; oQ4e + MTP, experimental. |
| `Chungulus/Qwen4-35B-A3B-Uncensored-MLX-4bit` | 35B (3B active) | 33.85 GB | 1,048,576 | ✅ | — | **Uncensored** — OpenUncensored Qwen4; 4-bit, experimental; needs `--trust-remote-code`. |
| `Shiftedx/Qwen4-35B-A3B-MLX-4bit-Abliterated` | 35B (3B active) | 32.14 GB | 1,048,576 | ✅ | — | **Uncensored** — Shiftedx abliterated Qwen4; 4-bit, experimental; needs `--trust-remote-code`. |
| `benthecarman/Qwen4-35B-A3B-uncensored-MLX-4bit` | 35B (3B active) | 32.14 GB | 1,048,576 | ✅ | — | **Uncensored** — benthecarman abliterated Qwen4; 4-bit, experimental; needs `--trust-remote-code`. |
| `mlx-community/Qwen3.8-27B-Uncensored-OptiQ-4bit` | 27B | 19.8 GB | 262,144 | ✅ | — | **Uncensored (OptiQ)** — reduced-refusal Qwen3.8 in mixed 4/8-bit; requires `mlx-optiq`, experimental. |
| `mlx-community/Qwen3.8-27B-OBLITERATED-OptiQ-4bit` | 27B | 20.7 GB | 262,144 | ✅ | — | **Uncensored (OptiQ)** — reduced-refusal Qwen3.8 in mixed 4/8-bit; requires `mlx-optiq`, experimental. |

> **QAT vs standard 4-bit:** two variants of the same model are listed — a
> `…-qat-4bit` build (**quantization-aware trained**: the 4-bit rounding was part
> of training, so accuracy holds up better, and the files are slightly larger) and
> a plain `…-4bit` build (**post-training quantized**: weights rounded after
> training — a touch smaller but with a small accuracy tradeoff). Both run on MLX;
> the QAT build is the higher-quality choice when you have the RAM for it.

> **Security / pentesting models** (WhiteRabbitNeo, Foundation-Sec) are 8-bit
> quantizations for cybersecurity lab work — code review, vulnerability analysis,
> threat modeling, and DevSecOps. Use them for **authorized** testing on systems
> you own or are cleared to assess.

> **Reduced-refusal (abliterated/derestricted), Uncensored (4-bit/5-bit), and
> Uncensored/Obliterated (OptiQ) models** are experimental models with
> safety/refusal training removed. The OptiQ variants require the `mlx-optiq`
> runtime (see Step 1). Treat their output with caution and evaluate only on
> authorized or sandboxed targets.

> **Qwen4 models (`qwen4_moe`) — runtime requirements.** No released mlx-lm
> ships the Qwen4 architecture yet (upstream support is still an open PR), so on
> the **MLX backend** the app and `start_server.sh` launch Qwen4 through the
> vendored [`mlx_qwen4/`](mlx_qwen4/README.md) registration — the same hand-off
> as OptiQ (`register(); from mlx_lm.server import main; main()`). Nothing in
> your Python install is modified, and a future mlx-lm release with native
> Qwen4 support takes precedence automatically. A bare
> `mlx_lm.server --model …Qwen4…` outside the app/launcher won't load until
> upstream merges support. On the **oMLX backend**, Qwen4 needs **oMLX ≥ 0.8.5**
> (older versions refuse it); oMLX also unlocks the oQ builds' MTP decoding and
> SSD n-gram offload. The oQ-e/affine8 builds (and the Chungulus/Shiftedx/
> benthecarman converts) ship a custom remote-code tokenizer: the app and
> launcher pass `--trust-remote-code` for them automatically, and the tokenizer
> needs the `tiktoken` package (installed by setup). Two more Qwen4 notes:
> thinking defaults **on** (the app passes `enable_thinking=false` unless you
> enable it), and prompt-cache reuse is unavailable on the MLX backend (the
> hybrid linear-attention state can't be trimmed) — the architecture's
> sparse/linear attention keeps prefill cheap regardless. The plain-tokenizer
> builds (`-text`, standard quants, oQ2.5e/oQh) render special-token text like
> `<|im_start|>` inside messages as real control tokens — strip such text from
> untrusted prompts, or use an oQ-e build with the reference tokenizer.
> **RAM:** Qwen4's n-gram table lives in RAM on the MLX backend — the 4-bit
> builds are 31–35 GB and need a 48 GB+ Mac; on a 36 GB Mac use a 3-bit build
> (24–25 GB). 6-bit needs ~64 GB, 8-bit ~96 GB+. The app warns before Start when
> a model's weights are close to the Mac's total RAM, and on the MLX backend
> refuses to start a model whose weights exceed ~90% of total RAM (Metal can't
> load it alongside macOS).

> **Params:** dense models list total parameters; MoE models list `total (active per token)`. Gemma 4 “E” models are MoE and list *effective* parameters (their totals are higher).

> **No model serves image input — every model here is text-only.** Several models
> declare a `vision_config` and carry vision-tower weights, but `mlx_lm.server`
> can't use them yet: its image-processor registry (`mlx_lm/processors/__init__.py`)
> only implements `muse_spark`, so `load_processor()` returns `None` for every
> model in this list and any `image_url` content part is rejected with
> `ValueError("Only 'text' content type is supported.")`. Keep image requests out
> of `curl`/OpenAI SDK calls and keep the OpenCode config text-only. If `mlx-lm`
> later adds image processors for `qwen3_5` / `gemma4` / `mistral3`, revisit.

> **Some models emit tool calls in a format `mlx_lm.server`'s parser can't handle.**
> The Qwen coder variants and some non-Qwen models may return raw tool-call JSON as
> plain text (e.g. `{ "name": …, "parameters": {} }`) instead of an answer, so they
> may not *reliably* round-trip agent loops. That's a model/parser limitation, not
> a restriction the app imposes. (`Qwen3-Coder-30B-A3B` drops the `<tool_call>`
> wrapper, `Qwen3-Coder-Next` is unvalidated, and `Qwen2.5-Coder` wraps its call in
> `<tools>` instead — same symptom.)
>
> **GPT-OSS is a thinking model.** It always answers inside
> deliberative-alignment tags (`<|channel|>analysis<|message|> … <|end|>` then
> `<|channel|>final<|message|> … <|return|>`). The app (and `start_server.sh`)
> split that into a `reasoning` field plus a clean `content` answer via a small
> patch to mlx-lm's thinking detection — see [“GPT-OSS / mlx-lm patch”](#gpt-oss--mlx-lm-patch).
> It has no tool calling (a model limitation).

Download the model you picked (or run `./setup.sh`, which does this for you —
the server also auto-downloads on first launch). The repo ids are in the table
above; the default is:

```bash
hf download mlx-community/Qwen3.5-35B-A3B-4bit   # default
```

---

## Step 3 — Start the server

This repo ships `start_server.sh`, which launches the server and applies the
**KV-cache quantization** the larger models need:

```bash
./start_server.sh                                      # default: Qwen3.5-35B-A3B
```

It runs:

```bash
mlx_lm.server --model "$MODEL" --port "$PORT" \
  --kv-bits "$KV_BITS" --max-tokens "$MAX_TOKENS" \
  --temp "$TEMP" --top-p "$TOP_P" --top-k "$TOP_K" \
  --chat-template-args '{"enable_thinking":false}'
```

> **OptiQ models** are launched through the `mlx-optiq` runtime instead of the
> `mlx_lm.server` script: `start_server.sh` (and the app) run
> `python -c "import optiq; from mlx_lm.server import main; main()"` for them, so
> the `import optiq` registers the OptiQ architecture + MTP sidecar first. Install
> `mlx-optiq` before serving those two models (see Step 1).

> **Qwen4 models** use the same hand-off with the repo's vendored
> [`mlx_qwen4/`](mlx_qwen4/README.md) package: `start_server.sh` (and the app,
> from its bundled copy) run `python -c "…mlx_qwen4.register(); from
> mlx_lm.server import main; main()"`, registering the `qwen4_moe` architecture
> in memory — no released mlx-lm ships it yet. Builds with a remote-code
> tokenizer (the oQ-e/affine8 set and three third-party converts) also get
> `--trust-remote-code` automatically and need `tiktoken` (installed by setup).

The server loads the model and listens on `http://127.0.0.1:8080` (port `8080`
by default). Useful flags: `--host`, `--port`, `--max-tokens`, `--temp`,
`--kv-bits`, `--prompt-cache-bytes`, `--prompt-cache-size`,
`--chat-template-args` (thinking mode), `--backend mlx|omlx` (pick the runtime),
and `MEMORY_GUARD=off|safe|balanced|aggressive` (oMLX only — see
[Backends](#backends)).

> **35B-A3B MoE — KV-cache fix.** The MoE's ~19 GB weights fit in RAM on most
> Apple Silicon Macs, but its full-precision (16-bit) KV cache overflows Metal
> GPU memory during long agent prompts — the server dies with
> `[METAL] … Insufficient Memory` → `generation thread died`. `start_server.sh`
> sets `--kv-bits 4` (and `--max-tokens 8192`) to stay in budget. If output
> quality suffers, try `KV_BITS=8 ./start_server.sh …` (roughly doubles KV
> memory); to save RAM use `KV_BITS=2`; `KV_BITS=0` runs a full-precision (16-bit)
> KV cache — only for small models on Macs with RAM to spare.

**Smoke-test it** in another terminal:

```bash
curl -X POST http://127.0.0.1:8080/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{"model": "default_model", "messages": [{"role": "user", "content": "Hello!"}]}'
```

Endpoints exposed:
- `POST /v1/chat/completions` — OpenAI chat completions (with tool calling)
- `GET /v1/models` — lists every locally cached model by its HF id, not just the
  loaded one; the loaded model is still served to clients as `default_model`

---

## MLX server — memory & settings

The app (**Model settings**) and `start_server.sh` drive the same server flags. The
three that matter most for **long tasks** (agents that grow the KV cache over many
turns):

| Setting | Flag / app | What it does | Default |
|---|---|---|---|
| **KV-cache bits** | `--kv-bits` / Model settings | Quantizes the key/value cache (`2`/`4`/`8`; `0` = full 16-bit). 4-bit is the memory-safe default; 8-bit trades RAM for quality; 2-bit saves the most RAM. | `4` |
| **Prompt cache** | `--prompt-cache-bytes` + `--prompt-cache-size` / Model settings | Caps cached prompt/KV memory (bytes) and how many sequences it keeps. Must hold the system prompt's KV cache **twice** (stored + in-flight). | `6 GB` / `10` |
| **Max tokens** | `--max-tokens` / Model settings | Caps a single reply. 8192 lets tool calls finish; raising it lets a long generation grow the KV cache. | `8192` |

Plus the **Context window** (client-side `limit.context`, default 32768) — every
token of context grows the KV cache, so it's the single biggest memory lever.

**Rotating-KV models skip `--kv-bits`.** Gemma 4, Ministral 3, Llama 3.2, and
GPT-OSS have no quantized KV form, so `start_server.sh` / the app omit `--kv-bits`
for them — they always run a full-precision KV cache.

**Memory-safety guard.** "Allow concurrent requests" drops the 4-bit KV cache and the
prompt-cache byte cap (full precision + parallel batching), which needs roughly 4×
the model's weights free in unified memory. The app hard-blocks Start for a model
larger than ~¼ of the Mac's RAM in that mode and auto-clamps the toggle — that guard
is what stops a *whole-machine* OOM (not just the server). Keep it off for the 35B.

**Sampling.** `mlx_lm.server` ignores the model's `generation_config.json` and
defaults to greedy decoding with no repetition penalty, which makes these Qwen models
loop. The app/scripts set `--temp 0.2 --top-p 0.8 --top-k 20` to break the loop.

**Thinking mode** is per-model and off by default; enabling it for a `.toggleable`
model adds a hidden reasoning pass (extra tokens, slower turns). See the model
table's **Thinking** column.

---

## Use the menu-bar app (recommended)

This repo also ships a native macOS **menu-bar app** (`MLXServer/`) that
**installs itself** — it replaces all the manual steps below.

**Install in one command (recommended — skips the Gatekeeper warning):**

```bash
curl -fsSL https://raw.githubusercontent.com/spyroskotsakis/mac-mlx-agent/main/install.sh | bash
```

This fetches the *latest* release, unzips it to `/Applications`, and launches it.
Because the download goes through `curl` rather than a browser, macOS never
applies the quarantine flag, so it opens with no `xattr` step.

**Or download it manually:**

1. Download `MLXServer-<version>.zip` from the
   [latest release](https://github.com/spyroskotsakis/mac-mlx-agent/releases/latest).
2. Unzip and drop `MLXServer.app` into `/Applications`.
3. Run it. The app then **installs `mlx-lm`** for you (one click when it's
   missing), **downloads the selected model** into the HuggingFace cache (with a
   live progress bar — or auto-downloads on first Start), **sets up OpenCode**
   automatically (writes `~/.config/opencode/opencode.jsonc` pointing at the
   server, with the right per-model `limit.context`), and **sets up Claude Code**
   with a separate env profile (`~/.config/mlx-local/claude-code.env`) pointing at
   the LiteLLM bridge on port 4001 — or shows you the exact config to write by
   hand.

> **Manually downloaded? macOS will block the app on first launch.** The build is ad-hoc signed (no
> Apple Developer ID, not notarized), so Gatekeeper shows *“Apple could not
> verify MLXServer is free of malware….”* Clear the quarantine flag once, then
> open it normally:
>
> ```bash
> /usr/bin/xattr -cr /Applications/MLXServer.app
> ```
>
> No terminal? Try to open it, click **Done** on the warning, then **System
> Settings → Privacy & Security → Open Anyway**. (`/usr/bin/xattr -cr` is the
> reliable one-liner — use the full path so a conda/PATH `xattr` can't shadow it;
> right-click → **Open** isn't usually offered for ad-hoc builds.)

So **Steps 1–3 above are optional** — they're kept to explain what the app does
under the hood and for people who prefer the terminal. The app defaults to the
same flags as `start_server.sh` — `--kv-bits 4 --max-tokens 8192 --temp 0.2
--top-p 0.8 --top-k 20` — all editable in its **Model settings** section, plus a
per-model **Thinking mode** toggle, an adjustable **Context window**, and a live
**Memory** card showing machine / server / model memory with a pressure level
(`./memory_status.sh` prints the same overview from the terminal).

- Click the **MLX Server** icon in the menu bar to open the control panel.
- **Start / Stop** the server, pick the model, and watch the live log.
- Add models later in `MLXServer/MLXServer/ServerController.swift`
  (`ServerController.availableModels`).

To build from source instead, open `MLXServer/MLXServer.xcodeproj` and press
**Run**, or:

```bash
xcodebuild -project MLXServer/MLXServer.xcodeproj -target MLXServer -configuration Release build
```

See `MLXServer/README.md` for details.

---

## How to use it day-to-day

### Chat from the terminal (no server)

```bash
mlx_lm chat --model mlx-community/Qwen3.5-35B-A3B-4bit
```

### Any OpenAI SDK / `curl`

Use `base_url = http://127.0.0.1:8080/v1` and model `"default_model"`:

```python
from openai import OpenAI

client = OpenAI(base_url="http://127.0.0.1:8080/v1", api_key="not-needed")
resp = client.chat.completions.create(
    model="default_model",
    messages=[{"role": "user", "content": "Write a Swift function to reverse a string."}],
)
print(resp.choices[0].message.content)
```

---

## Use it in Xcode (create Xcode apps)

Xcode 26 exposes external coding agents through the **Agent Client Protocol
(ACP)**. The **"Add an ACP Agent"** dialog (in Xcode's agent/settings area) is
the current path — the older "Intelligence → Add Sub Provider → Locally Hosted
Provider" flow is gone in recent Xcode builds.

The model you pick in the app is served under the alias `default_model`, and
Xcode reaches it through OpenCode's `acp` server. The chain is:

```
Xcode → OpenCode (acp) → MLX-LM server (127.0.0.1:8080/v1) → default_model
```

### A. Register OpenCode as an ACP agent (in-editor assistant)

The ACP agent is OpenCode's `acp` server, so set up OpenCode first, then register
it in Xcode.

1. **Pick and download a model** — select it in the menu-bar app (or run
   `./setup.sh`), then press **Start**. The server serves *whatever model is
   loaded* as `default_model` on `http://127.0.0.1:8080/v1`.
2. **Point OpenCode at it** — the app's Install / `setup.sh` already write
   `~/.config/opencode/opencode.jsonc` using `mlx/default_model` (see "Use it in
   OpenCode" below). If you switch models, the app re-syncs the context window
   for you; the terminal path re-runs `setup.sh` (or `--context N`) to match.
3. **Add the agent in Xcode** — open the **Add an ACP Agent** dialog and fill in:
   - **Executable**: `/path/to/opencode` (your OpenCode
     binary — find it with `which opencode`)
   - **Arguments**: `acp`
   - **Interpreter**: (empty)
   - **Environment variables**: (empty)
4. **Save it** — Xcode's in-editor chat now runs through OpenCode on your local
   model. Switch models by repeating steps 1–2; Xcode needs no changes.

### B. Agent-driven development (build the app for you)

An **agent** writes the code and runs `xcodebuild` to compile and fix it, while
the project is open in Xcode.

1. Open (or create) your Xcode project.
2. Launch the agent on the local model — OpenCode (`opencode run`) pointed at
   `mlx/default_model`, or `./claude-local.sh` (see the Claude Code section).
3. Ask it to build a feature; it writes files, runs `xcodebuild`, reads the
   errors, and iterates until it compiles.

Both paths keep your code entirely on your Mac — nothing is sent to the cloud.

---

## Use it in OpenCode

[OpenCode](https://opencode.ai) is an open-source terminal coding agent. Point it
at the local server with a config file — `~/.config/opencode/opencode.jsonc`
(global, note the `.jsonc` extension) or an `opencode.json` in the project root:

```jsonc
{
  "$schema": "https://opencode.ai/config.json",
  "model": "mlx/default_model",
  "provider": {
    "mlx": {
      "npm": "@ai-sdk/openai-compatible",
      "name": "MLX (local)",
      "options": {
        "baseURL": "http://127.0.0.1:8080/v1",
        "chunkTimeout": false,
        "headerTimeout": false
      },
      "models": {
        "default_model": {
          "name": "Qwen3.5-35B-A3B (local)",
          "limit": { "context": 32768, "output": 8192 }
        }
      }
    }
  }
}
```

`mlx/default_model` means "provider `mlx`, model `default_model`" — matching the
name the MLX-LM server serves. Start OpenCode and every interaction now runs
through your local model.

> **The `"name"` is just a label.** `default_model` is the alias the server
> serves, pointing at *whatever model you launched* — the `"name"` field in the
> config is only cosmetic picker text. If you switch models, update that `name`
> too, or OpenCode keeps showing the old label.
>
> **`limit.output` is load-bearing.** OpenCode hard-codes `max_tokens=32000` for
> custom providers, which overrides the server's `--max-tokens 8192` and makes
> the model generate a huge response that hangs the server when a client
> disconnects mid-generation. Setting `limit.output: 8192` caps OpenCode's
> requests to match the server. Without it, the agent can wedge the single
> generation thread and the server stops responding until restarted.
>
> **`limit.context` is the context window.** It's a client-side cap (the server
> has no context limit), and every token grows the KV cache — a value too large
> for your RAM can exhaust memory. The menu-bar app and `setup.sh` write a safe
> **32768** by default; adjust it in the app's **Context window** setting or with
> `setup.sh --context N`. Set it by hand only if you configure OpenCode without
> them, and keep it at 32768 unless your Mac has RAM to spare.

---

## Use it in Claude Code

> ## ⚠️ Claude Code is crashing — use OpenCode instead
>
> Claude Code is currently crashing/hanging on the local model (empty replies,
> stalled turns, and it can wedge the server's single generation thread).
> **Do not rely on Claude Code for local work right now — use
> [OpenCode](#use-it-in-opencode) instead.** The setup below is kept so it's
> ready when this is fixed.

> **Important:** Claude Code speaks the **Anthropic Messages API**
> (`POST /v1/messages`); the MLX-LM server speaks **OpenAI chat-completions**
> (`POST /v1/chat/completions`). Claude Code has *no* native OpenAI mode, so you
> must run a translating proxy in front of MLX-LM. The standard bridge is
> [LiteLLM](https://docs.litellm.ai).

### 1. Install LiteLLM (isolated venv)

LiteLLM's proxy pins older `click`/`tokenizers` versions that conflict with
`mlx-lm`, so install it in its own virtualenv rather than the same env as MLX:

```bash
python3 -m venv .venv-litellm
.venv-litellm/bin/pip install 'litellm[proxy]'
```

The repo ships `litellm-mlx.yaml`:

```yaml
model_list:
  - model_name: default_model              # id Claude Code will request
    litellm_params:
      model: custom_openai/default_model   # "custom_openai/" = OpenAI-compatible backend;
                                           # routes /v1/messages -> /v1/chat/completions
      api_base: http://127.0.0.1:8080/v1   # must end in /v1
      api_key: sk-no-key-needed            # LiteLLM requires a value; MLX ignores it
      use_chat_completions_api: true       # force /chat/completions (not /responses)

litellm_settings:
  drop_params: true

general_settings:
  master_key: sk-local-claude              # credential Claude Code must present
```

### 2. Start the bridge

```bash
# (MLX-LM server already running on 8080)
.venv-litellm/bin/litellm --config litellm-mlx.yaml --host 127.0.0.1 --port 4001
```

> **Why port 4001, not 4000?** Port 4000 is commonly taken by another LiteLLM
> instance. Keeping this bridge on 4001 avoids a bind collision, so the two can
> run at the same time.

### 3. Verify the bridge before touching Claude Code

```bash
curl -sS -X POST http://127.0.0.1:4001/v1/messages \
  -H "Authorization: Bearer sk-local-claude" \
  -H "anthropic-version: 2023-06-01" \
  -H "content-type: application/json" \
  -d '{"model":"default_model","max_tokens":32,"messages":[{"role":"user","content":"Say hi"}]}'
```

Success is a body starting with `{"id":"msg_…"` containing a `content` array.

### 4. Point Claude Code at the bridge

```bash
export ANTHROPIC_BASE_URL=http://127.0.0.1:4001
export ANTHROPIC_AUTH_TOKEN=sk-local-claude      # -> Authorization: Bearer
export ANTHROPIC_MODEL=default_model
export ANTHROPIC_DEFAULT_HAIKU_MODEL=default_model
export ANTHROPIC_DEFAULT_SONNET_MODEL=default_model
export ANTHROPIC_DEFAULT_OPUS_MODEL=default_model
export CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS=1
export MAX_THINKING_TOKENS=0
claude
```

Header mapping: `ANTHROPIC_AUTH_TOKEN` → `Authorization: Bearer`,
`ANTHROPIC_API_KEY` → `x-api-key`. A non-empty credential is **mandatory**
(otherwise Claude Code shows the login screen), and the model id must match
`model_name` in the LiteLLM config.

To make it persistent, put the `env` block in `~/.claude/settings.json` (not a
committed project settings file):

```json
{
  "env": {
    "ANTHROPIC_BASE_URL": "http://127.0.0.1:4001",
    "ANTHROPIC_AUTH_TOKEN": "sk-local-claude",
    "ANTHROPIC_MODEL": "default_model",
    "ANTHROPIC_DEFAULT_HAIKU_MODEL": "default_model",
    "CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS": "1"
  }
}
```

### 5. One-command launcher (script)

The repo ships `claude-local.sh`, which sets the same env vars and launches
Claude Code pointed at the bridge. With both servers running:

```bash
./claude-local.sh              # launches Claude Code on the local model
./claude-local.sh -p "…"       # extra args are passed through to `claude`
```

The script exports `ANTHROPIC_BASE_URL`, `ANTHROPIC_AUTH_TOKEN`,
`ANTHROPIC_MODEL` (plus the `ANTHROPIC_DEFAULT_*_MODEL` aliases),
`CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS=1`, and `MAX_THINKING_TOKENS=0`, then
`exec`s `claude "$@"`.

Because the env vars live in the script's process rather than your shell profile
or `~/.claude/settings.json`, your normal Claude Code login is left untouched.

### Caveats (be realistic)

- Anthropic does **not** support routing Claude Code to non-Claude models; this
  runs "best-effort" through the gateway.
- Tool calling is translated by LiteLLM, but the agent loop (many tools, long
  multi-turn context) is where a local model breaks first — test with a
  single-tool prompt before relying on it.
- Keep `CLAUDE_CODE_MAX_OUTPUT_TOKENS` below the backend limit, and expect the
  local model to be slower than cloud Claude.
- **Speed (the real one):** Claude Code sends an ~85k-token system prompt (its
  tools + your MCP servers) on *every* message, and a local model must prefill
  all of it before answering — minutes per message even for a fast MoE.
  **OpenCode sends a far smaller prompt and is the recommended agent for local
  models.**

---

## Which agent to use

The same local model drives every agent, but they're **not interchangeable** —
the prompt each one sends decides speed and whether caching helps.

| Agent | Prompt per turn | Speed (35B, Apple Silicon) | Use it for |
|-------|----------------|------------------------|------------|
| **OpenCode** | small — ~15k tokens | fast, prompt caches well | **Everyday local agent work — the recommended choice.** |
| **Xcode** (via OpenCode `acp`) | small | fast | In-editor assistant and agent-driven app building. |
| **Claude Code** | ~66k-token system prompt (measured; more with extra MCP servers + skills) | slow — minutes/turn, cache can't help | Occasional use, after trimming MCP servers/skills. |
| **curl / OpenAI SDK** | tiny | fast | Quick smoke test or a script. |

**Why Claude Code is slow:** it resends its system prompt every turn — ~66k
tokens on a trimmed setup (OpenCode: ~15k), up to ~85k with all MCP servers +
skills. That prompt's 4-bit KV cache fills the app's default
`--prompt-cache-bytes 6GB` cap, and the cache must hold the prompt twice (stored
+ in-flight), so every turn re-prefills the whole thing (`system: 0 sequences` in
the server log). Claude Code also sends `max_tokens=32000` on every request,
overriding the server's `--max-tokens 8192`, so cap output client-side
(`CLAUDE_CODE_MAX_OUTPUT_TOKENS`, written by the app). To make it usable: trim
MCP servers/skills, keep Thinking mode off, keep Max tokens at 8192, or raise
**Prompt cache** in Model settings (KV-cache bits and the prompt-cache sequence
count live there too). For most local work, **OpenCode is the better default.**

---

## Performance notes

- **Neural accelerators** (M5): MLX targets them automatically — ~4× faster
  matrix multiplication vs M4, which translates almost 1:1 to faster prompt
  processing (important for agents reading large codebases). No code changes.
- **Continuous batching**: the server batches concurrent requests on the GPU, so
  parallel sub-agents don't queue — they're served concurrently.
- **Distributed inference** (advanced): MLX can spread a model across multiple
  Macs over Thunderbolt/Ethernet to run models too large for one machine.

---

## Troubleshooting

- **Port already in use** — pass `--port 8081` and update every client's URL.
- **Server says model not found** — make sure the model was downloaded to the
  default HuggingFace cache, or pass the local path instead of the HF id.
- **Slow first token** — first request compiles kernels; subsequent requests are
  faster.
- **`generation thread died` / `[METAL] Insufficient Memory`** — the model's KV
  cache overflowed GPU memory during a long prompt (common with the 35B-A3B MoE
  on Macs where the model and its KV cache don't both fit). Relaunch with
  `--kv-bits 4` (or `8`) — `start_server.sh` already does this. Reduce the
  client's context/`max_tokens` if it persists.
- **Tool calls malformed** — use a model whose tool-call format mlx_lm.server
  actually parses. The default Qwen3.5-35B-A3B emits `<tool_call>\n<function=…>`
  (the `qwen3_coder` parser). The older Qwen3-Coder-30B drops the `<tool_call>`
  wrapper and Qwen2.5-Coder-14B wraps its call in `<tools>` instead — both come
  back as plain text and stall the agent loop.
- **`Failed to parse tool call … No function provided`** — the model hit its
  `max_tokens` cap mid tool-call (these Qwen coder models spend output tokens on
  reasoning first). Raise `MAX_TOKENS` (`start_server.sh` defaults to 8192).
- **Model repeats the same phrase/sentence in a loop** — `mlx_lm.server` ignores
  the model's `generation_config.json` and defaults to **greedy** decoding
  (`temp 0.0`, `top_p 1.0`, `top_k 0`) with **no repetition penalty**, which
  causes these Qwen models to degenerate into a fixed-point loop.
  `start_server.sh` sets deterministic sampling (`--temp 0.2 --top-p 0.8
  --top-k 20`),
  which breaks the loop. (The server has no `--repetition-penalty` flag; it only
  reads `repetition_penalty` from the request body, which most OpenAI-compatible
  clients don't send. The sampling params are the real fix.)
- **Agent narrates instead of acting (tool call shows up as raw text)** — the
  model is emitting its tool call in a format mlx_lm.server doesn't recognize as
  a structured `tool_calls` block (e.g. `<function=read>` without a `<tool_call>`
  wrapper, or `<tools>…</tools>`), so OpenCode ignores it and the loop ends
  without doing anything. This is a **model choice** issue, not a sampling issue:
  switch to a model whose chat template matches mlx_lm.server's parser (the
  default Qwen3.5-35B-A3B works; see the model table above).

### GPT-OSS / mlx-lm patch

GPT-OSS (120B/20B) always answers inside deliberative-alignment channels —
`<|channel|>analysis<|message|>…<|end|>` (its reasoning) then
`<|channel|>final<|message|>…<|return|>` (its answer). mlx-lm 0.32.2's thinking
detector doesn't recognize those tags (it probes for the non-existent
`<|channel>thought` / `<channel|>` tokens), so the raw tags leaked into the reply
and the next turn 404'd with *"you have passed a message containing `<|channel|>`
tags"*.

The fix is a small addition to `_infer_thinking` in mlx-lm's
`tokenizer_utils.py` that maps the analysis channel to the `reasoning` field and
the final channel to `content`, leaving OpenCode/Claude Code a clean answer.
`./setup.sh` applies it automatically after installing mlx-lm — via
[`patch_mlx_gptoss.py`](patch_mlx_gptoss.py), which is idempotent — and it's
already applied to this environment. A future `pip install -U mlx-lm` will
overwrite it, so re-run `python3 patch_mlx_gptoss.py` (or `./setup.sh`) after any
upgrade. The script inserts this just before the `# Multi token thinking modes`
branch:

```python
# GPT-OSS deliberative-alignment channels: split analysis → reasoning, final → content.
if "<|channel|>" in vocab and "<|message|>" in vocab:
    think_start = "<|channel|>analysis"
    think_end = "<|channel|>final<|message|>"
    return (
        think_start,
        think_end,
        tuple(tokenizer.encode(think_start, add_special_tokens=False)),
        tuple(tokenizer.encode(think_end, add_special_tokens=False)),
    )
```

GPT-OSS still has no tool calling, so even with clean replies it can't drive
agent loops that need tools — a model limitation, not a restriction.

---

## Related files in this repo

- `setup.sh` — one-command terminal setup: check/install prerequisites, download a model, write configs.
- `install.sh` — one-line installer: downloads + installs the latest `MLXServer.app` via `curl` (no Gatekeeper prompt).
- `start_server.sh` — launches the MLX-LM server with the KV-cache + sampling fixes.
- `litellm-mlx.yaml` — LiteLLM config for the Anthropic→OpenAI bridge.
- `claude-local.sh` — launches Claude Code pointed at the local bridge.
- `MLXServer/` — native menu-bar app to start/stop the server and switch models.
- `CHANGELOG.md` — release history (versions, features, and fixes).

---

## License

This project is MIT-licensed. See the [`LICENSE`](LICENSE) file for details.
