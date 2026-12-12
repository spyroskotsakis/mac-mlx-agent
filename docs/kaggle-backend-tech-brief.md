# Kaggle Backend — Technical Implementation Brief

**Status:** Proposal for the next sprint. No code has been written; every design
decision below is grounded in the current implementation as it exists on `main`
(v1.35.1).

**Branch & merge policy:** All implementation work happens on a dedicated
feature branch (`feat/kaggle-backend`), never on `main`. Merging to `main`
happens **only after** the automated acceptance suite passes **and** the
project owner has completed their own manual end-to-end testing (macOS app,
CLI, live Kaggle sessions, regression) and explicitly approves the merge.
Until then, the feature branch is the only integration point.

**Execution autonomy:** Development agents run fully autonomously — no
approval prompts, sign-offs, or check-ins during implementation. The
expectation is a **production-ready delivery** at the end of the phases: real
builds, real tests, real verification output, no stubs or placeholders left
behind. The only hard stops are the pre-declared gates: the live-Kaggle steps
that physically need the owner's Kaggle account (§20) and the merge to
`main` itself.


**Goal in one sentence:** add Google Kaggle as a third, explicit opt-in
inference backend (`mlx` / `omlx` / `omlx-m5` / `kaggle`) in both the macOS app
and the shell CLI, reusing the existing shared lifecycle controller — with
first-class **GPU usage / quota tracking** (time spent, time left, usage
history) and zero changes to the default local path.

---

## 1. Goals and non-goals

### Goals

| # | Requirement |
|---|---|
| G1 | Kaggle is an **extra backend option** in the existing Backend picker (macOS app) and `--backend` flag (CLI) — exactly like the MLX ↔ oMLX choice today. |
| G2 | **Minimal refactoring of the working local logic.** MLX stays the default for fresh installs and upgrades; missing/invalid stored backend still resolves to `.mlx`. A Kaggle problem must never make MLX/oMLX less usable. |
| G3 | **One controller, no second server.** The Kaggle path reuses `start()` / `stop()` / health polling / client-config writing / process-tree handling, parameterized per backend. |
| G4 | **Scalable provider skeleton.** The transport/protocol layer is written behind a small adapter interface so a future remote provider can reuse installation, auth, quota, and lifecycle machinery. |
| G5 | **Usage & quota tracking is a first-class feature**: GPU time spent, time remaining in the free weekly quota, per-session and per-request token usage, warnings at thresholds, and a user-facing status in both CLI and GUI. |
| G6 | Existing API surface and integrations (Claude Code, OpenCode, Xcode via OpenCode) keep working, with the remote adapter satisfying the same OpenAI-compatible local contract. |
| G7 | Free-tier only. No extra subscriptions; Kaggle's free GPU quota is the only assumed resource. |
| G8 | All work lands on a dedicated `feat/kaggle-backend` branch; `main` is merged only after the automated suite passes **and** the project owner's own manual end-to-end testing is complete and explicitly approved. |

### Non-goals (explicit exclusions)

- No llama.cpp / GGUF anywhere (local or remote).
- No CUDA, NVIDIA drivers, Docker, or PyTorch installed **locally** on the Mac.
- No second competing HTTP API — Kaggle requests flow through the existing
  local server contract (the adapter is the server, on its own port, same shape).
- No changes to oMLX or MLX dependencies, launch commands, or defaults.
- No auto-fallback between cloud and local: a failed Kaggle request must not
  silently reroute to MLX, and vice versa.
- Qwen 4 remote support is **deferred** (see §10) — first release validates
  Qwen 3.

---

## 2. Current architecture (grounding)

Everything below references the code as it exists today.

- **Single lifecycle controller** — `MLXServer/MLXServer/ServerController.swift`
  owns both local backends. There is no second controller class for oMLX; the
  two paths share one implementation, parameterized per backend.
- **Backend enum** — `ServerController.swift:146`:
  `enum Backend: String, CaseIterable { case mlx, omlx, omlxM5 }` with
  `displayName`, `serverPort` (`:160`, MLX 8080 / oMLX 8000), `requiresAPIKey`
  (`:163`).
- **Active port routing** — `activePort { backend == .mlx ? port : 8000 }`
  (`:1084`). Every consumer (health poll, config writers, status checks,
  bridge config) reads `activePort`, never the raw port.
- **Persistence** — app: `Keys.backend = "mlxServerBackend"` in UserDefaults
  (`:1007`), resolved by `resolveBackend(_:)` (`:1115`, invalid → `.mlx`,
  M5-gate downgrade). CLI: state file `~/.config/mac-mlx-agent/backend`
  (`setup.sh:48,919-922`, `start_server.sh:34`).
- **Switch protocol** — `switchBackend(to:)` (`:1777`): stop → confirmed
  process-tree exit (`confirmServerExit()`, `kill(pid,0)` poll then SIGKILL,
  `:1818`) → rewrite OpenCode config → start; on failure revert to previous
  backend and restart it.
- **Start flow** — `start()` (`:1607`): `killAllServers()` sweep → port-conflict
  check → `memorySafetyBlock()` hard block → local `modelIsCached` gate →
  per-backend `Process` launch → `beginHealthPoll()` → `startBridge()`.
- **Stop flow** — `stop()` (`:1747`) SIGTERM process tree, SIGKILL escalation
  after 5 s; `stopSynchronouslyForQuit()` (`:1832`) for quit;
  `processTreePIDs` (`:1864`); `killListeners(on:)` port sweep.
- **Memory guard** — `concurrentRequestsSafe` = `weightGB <= physicalRAMGB/4`
  (`:1128`); `memorySafetyBlock()` blocks models that exceed total RAM (any
  backend) or ~90 % of RAM on MLX.
- **Model list** — `ServerController.availableModels` (`:274`), 84 MLX-format
  models, classified by the fixed tag vocabulary; `ModelProfile` (`:71`)
  carries `maxContext`, `thinking`, `weightGB`, `requiresOptiQ`,
  `requiresQwen4`, `requiresTrustRemoteCode`.
- **GUI** — backend picker: segmented `Picker` in `ContentView.swift:1400-1413`,
  gated by `canSwitchBackend` (`ServerController.swift:1078`); model picker at
  `ContentView.swift:1452`.
- **CLI** — `setup.sh` (`--backend` at `:414`, normalize `:422-427`,
  `install_litellm()` isolated-venv pattern `:508-512`) and `start_server.sh`
  (backend dispatch `:34-38`, oMLX launch `:471-493`).
- **Ports** — MLX server **8080**, oMLX server **8000**, LiteLLM bridge **4001**.
- **Client configs** — `~/.config/opencode/opencode.jsonc` (merged, never
  clobbered, follows `activePort`), `~/.config/mlx-local/claude-code.env`,
  `~/.config/mlx-local/litellm-mlx.yaml`; port-mismatch warnings +
  auto-resync on launch (`autoSyncOpenCodeConfig` / `autoSyncClaudeCodeConfig`).
- **Reasoning contract** — mlx-lm emits reasoning in a separate field; OpenCode
  reads `reasoning`/`reasoning_content` directly and LiteLLM maps `reasoning` →
  `reasoning_content` for Claude Code. **The Kaggle adapter must reproduce
  this exact contract** (see §9.4) or the integrations break.

---

## 3. Where Kaggle fits: `Backend.kaggle` + a local adapter process

The key architectural insight: **the existing health poll, client-config
writers, bridge, and stop machinery all speak to a localhost OpenAI-compatible
HTTP endpoint.** Therefore the Kaggle backend should own a small local
**adapter process** that exposes that same contract on its own localhost port
and internally does all the remote work. Nothing downstream of `activePort`
needs to know where inference actually happens.

```
Agent (Xcode / Claude Code / OpenCode / curl)
   │  OpenAI chat-completions  (unchanged)
LiteLLM bridge :4001 ──► activePort
   │
   ├── MLX   mlx_lm.server            127.0.0.1:8080   (unchanged, default)
   ├── oMLX  omlx serve               127.0.0.1:8000   (unchanged)
   └── Kaggle adapter (NEW)           127.0.0.1:8001   ← local OpenAI-compatible
          │  internal protocol (§8/§9) over verified transport
          ▼
   Kaggle interactive notebook session (PyTorch + Transformers, T4 ×2)
```

### Concrete changes (all additive)

1. **`Backend.kaggle` case** (`ServerController.swift:146`): `serverPort = 8001`
   (next free in the 8xxx family; 8080/8000 are taken), `requiresAPIKey = false`
   (the adapter authenticates to Kaggle itself from the Keychain; local client
   configs stay key-less like MLX).
2. **`resolveBackend`** (`:1115`) unchanged behavior for new case — a stored
   `kaggle` string is valid as-is; nothing downgrades.
3. **`start()`** (`:1607`): a third branch in the launch section. Instead of a
   model-serving command it launches the adapter:
   `<kaggle-venv>/bin/python -m kaggle_adapter --port 8001 --state <state-dir>`.
   The existing `Process` / pipes / `terminationHandler` / `beginHealthPoll()`
   / `startBridge()` lines are untouched.
4. **Gates parameterized by backend** (this is the "minimal refactor"
   contract):
   - `modelIsCached` local-download gate → **skipped** for `.kaggle` (weights
     live remotely); replaced by: adapter installed + authenticated +
     quota not exhausted + remote model present in the Kaggle manifest.
   - `memorySafetyBlock()` → **skipped** for `.kaggle` (no local unified-memory
     risk). A remote equivalent (VRAM preflight via the `hardware` op, §9) is
     performed by the adapter before `load_model`.
5. **`switchBackend(to:)`** (`:1777`): works unchanged for the new case;
   `rewriteOpenCodeConfig()` already follows `activePort`, which now returns
   8001. The rollback path (revert to previous backend on failed start) applies
   as-is.
6. **Model selection**: a second persisted key `Keys.kaggleModel` and a
   separate small remote-model manifest (see §10). The local `selectedModel`
   key must not be reused — remote repo ids (`Qwen/Qwen3-8B`) are not MLX
   models and must never enter `availableModels` or the MLX/oMLX launch paths.
7. **`killAllServers()` sweep** gains one command-line pattern (the adapter
   invocation) so an orphaned adapter is reclaimed on relaunch like any other
   server process.
8. **Termination → remote cleanup**: on SIGTERM the adapter attempts a
   best-effort `cancel_notebook_session` before exiting (session must never
   keep burning GPU quota after the app quits).

### Scalability note (why the adapter shape)

The adapter exposes the existing single contract on a localhost port, so a
future remote provider only needs (a) a new `Backend` case, (b) a transport
implementation behind the same internal protocol, and (c) its own manifest +
quota config. Installation, auth, quota, lifecycle, GUI, and CLI machinery are
all reused. No speculative abstraction is introduced now beyond the adapter's
internal `Transport` protocol (§8.1).

---

## 4. Deduplication analysis (required by repo rules)

**Duplication inventory (current):** none introduced by this feature. One
`ServerController` keeps owning all backends; the adapter is a subprocess, not
a second controller.

**Why the current shape could block sharing:** `start()` hard-wires local
concepts — the model-cache gate, the memory guard, a local model-serving
command. Naively, a Kaggle implementation would fork `start()` into a second
near-identical function and a second health poll.

**Blast radius (all additive or one-line parameterizations, no behavior change
when `backend != .kaggle`):**

| Area | Change |
|---|---|
| `Backend` enum + `serverPort`/`requiresAPIKey` | one case, one computed value |
| `start()` | one branch: adapter launch instead of model server |
| local-only gates | `guard backend.isLocal`-style parameterization |
| `killAllServers()` | one extra command-line pattern |
| health poll / `isServerUp()` | unchanged — polls `activePort` (8001) |
| config writers | unchanged — already read `activePort` |
| `ContentView` picker | one segment + a Kaggle status/install section |
| model selection | second key + second manifest list, additive |
| memory guard | untouched (skipped for remote) |

**Behavior-preservation plan:** the adapter's local HTTP contract is the same
OpenAI shape mlx_lm.server exposes (`GET /v1/models`, `POST /v1/chat/completions`
with the reasoning contract of §9.4), so every consumer written against
`activePort` keeps working. Verification scenarios (§18) prove the MLX and
oMLX paths stay byte-identical in behavior.

---

## 5. Installation, dependencies, and storage

### 5.1 Local (macOS) dependencies — all inside one isolated venv

```
~/Library/Application Support/MLXServer/kaggle/
├── venv/                     # isolated Python (existing managed Python)
├── requirements.lock         # pinned versions
├── runtime/
│   ├── bootstrap.py          # session create + status polling
│   ├── inference.py          # notebook-side runtime (uploaded to Kaggle)
│   ├── protocol.py           # internal request/response envelopes
│   ├── transport.py          # Transport implementations (jupyter / file-poll)
│   ├── quota.py              # QuotaTracker (§11)
│   └── diagnostics.py        # `doctor` checks
├── notebooks/
│   └── inference-template.ipynb   # pushed to the user's private notebook
├── manifests/
│   └── models.json           # remote-compatible model list (§10)
├── state/
│   ├── installation.json     # venv status, versions, last validation
│   ├── session.json          # current remote session (non-sensitive)
│   └── usage.json            # quota ledger (§11) — no credentials
└── logs/
```

Pinned local packages: `kaggle` (official SDK), `httpx`, `jupyter_client`,
`websockets` (only if the Jupyter transport is verified in Phase 1). **No
PyTorch / Transformers / NVIDIA packages locally** — those exist only inside
the Kaggle runtime.

### 5.2 Remote (Kaggle) dependencies — installed by the notebook itself

`torch`, `transformers` (≥ 4.51 for Qwen3), `accelerate`, `bitsandbytes`
(T4 = Turing, compute 7.5 — satisfies the documented LLM.int8() minimum),
`safetensors`, `huggingface_hub`. The notebook reuses Kaggle's preconfigured
GPU image and installs only what is missing/incompatible.

### 5.3 Installation workflow

Reuses the `install_litellm()` isolated-venv pattern from `setup.sh:508-512`:

1. User enables Kaggle (GUI "Install" button or `./kaggle.sh setup`).
2. Check managed Python → create `kaggle/venv` → `pip install -r
   requirements.lock` → import validation (`python -c "import kaggle, httpx"`).
3. Guided authentication (§6).
4. Connection check (`kaggle kernels …` identity probe or MCP token check).
5. Register backend as available (`installation.json` + Keychain presence).

The app and CLI recognize the **same** installation (shared absolute state
dir). A `flock`-based install lock (same primitive `main.swift` already uses
for single-instance) prevents the GUI and CLI from corrupting the venv
concurrently. `./kaggle.sh repair` re-runs pip install + validation;
`./kaggle.sh uninstall` removes the venv and state (never the Keychain entry —
that is `kaggle auth logout` territory).

---

## 6. Authentication

Kaggle documents three methods (verified against the official docs):

| Method | When | v1 verdict |
|---|---|---|
| Kaggle CLI browser login (`kaggle auth login`) | interactive setup | **Primary for v1** — guided, no secret handling in our code |
| Personal API token (`KGAT…` from account settings) | automated / headless | **Supported** — stored in Keychain |
| OAuth 2.0 Authorization Code + PKCE | native app integration | **Deferred** — a public client ID must be requested from the Kaggle team (documented), redirect must be localhost-only |

Deferred OAuth details to preserve for later: discovery via
`https://www.kaggle.com/.well-known/oauth-authorization-server`; token endpoint
`POST https://www.kaggle.com/api/v1/oauth2/token`; access tokens expire after
**3 hours** (refresh-token grant available); introspection per RFC 7662.
Scopes needed for this feature: `kernels.get`, `kernels.update`,
`kernels.execute`.

### Credential storage & hygiene

- **Keychain service `com.mlserver.kaggle`**, accounts `api-token` /
  `oauth-access-token` / `oauth-refresh-token` — never in files, never in
  `usage.json`/`session.json`, never in logs.
- Expiration detection (token introspection or 401 → guided re-auth), token
  injection into the adapter **only via environment of the spawned process**,
  revocation handling (`AUTH_EXPIRED`), and log redaction (a `KGAT_…`/secret
  pattern scrubber in the adapter's log sink).
- External Jupyter connection URLs may embed tokens → treated as credentials
  (Keychain or memory-only, redacted in logs).
- CLI and app share the same Keychain entries.

---

## 7. Session provisioning and lifecycle (Kaggle MCP)

The official Kaggle MCP server (`https://www.kaggle.com/mcp`, token auth via
`Authorization: Bearer <KGAT token>`) exposes the session operations we need.
The adapter calls these **directly over HTTPS** (it is an MCP *client* —
Kaggle's MCP does not replace the existing OpenCode/Claude Code MCP
integrations, which stay untouched).

Documented operations used:

| Operation | Input | Output |
|---|---|---|
| `create_notebook_session` | `slug` (`{username}/mlserver-inference`), `language=python`, `kernel_type=notebook`, `docker_image`, `machine_shape`, `enable_internet=true` | long-running `Operation` (poll it) |
| `get_notebook_session_status` | `user_name`, `kernel_slug` | `QUEUED` / `RUNNING` / `COMPLETE` / `ERROR` / `CANCEL_REQUESTED` / `CANCEL_ACKNOWLEDGED` / `NEW_SCRIPT` + `failure_message` |
| `cancel_notebook_session` | `kernel_session_id` (int32, actual id from Kaggle) | cancellation result |
| `get_notebook_info` | `user_name`, `kernel_slug` | metadata incl. `machine_shape`, `is_private`, `enable_internet` |
| `save_notebook` | slug, `text` (notebook source), `is_private=true`, `machine_shape`, … | pushes/updates the private inference notebook |
| `list_notebook_session_output` / `download_notebook_output_zip` | session ids | session log + output files (used by the file-poll fallback, §8.3) |

### Provisioning sequence

```
create_notebook_session (private notebook, T4×2 shape, internet enabled)
   → poll Operation until RUNNING (exponential backoff, cap ~10 min)
   → get_notebook_session_status → RUNNING
   → obtain connection channel (Phase-1 gate: programmatic connection URL
     vs file-poll fallback)
   → initialize runtime (env probe + dependency check + hardware discovery)
   → load_model (downloads HF weights inside Kaggle — never on the Mac)
   → ready  →  ServerState.running, beginHealthPoll() against :8001
```

### State machine mapping

`ServerState` (existing: stopped / starting / running / stopping / failed) is
reused unchanged. The adapter keeps its own remote-session sub-state in
`state/session.json` (non-sensitive):

```json
{
  "provider": "kaggle",
  "state": "ready",
  "kernel_session_id": 123456,
  "model": "Qwen/Qwen3-8B",
  "gpu_count": 2,
  "owner": "mlserver",
  "active_request_id": null
}
```

The CLI and GUI must never create duplicate sessions: the adapter is the
single owner (one process, one session). GUI and CLI both see it through the
same file + lock.

---

## 8. Transport decision (the make-or-break item)

**This is the highest-risk area of the feature and must be resolved in
Phase 1 before any GUI/CLI work.** Kaggle documents *session management*
(MCP) thoroughly, but does **not** document a public "inference HTTP endpoint"
for notebook sessions. Three options, in order of preference:

### 8.1 Preferred: authenticated Jupyter connection (incremental, interactive)

Kaggle documents connecting external editors (VS Code, Colab) to a running
Kaggle notebook session. If a connection URL can be obtained
programmatically, the adapter speaks Jupyter messaging (shell / iopub /
control / heartbeat channels; `jupyter_client`) to the remote kernel and runs
the runtime of §9 there. This gives real request/response semantics and
possibly genuine incremental output.

**Phase-1 verification checklist (all must pass):**
1. Can an external connection URL be obtained programmatically (MCP / API /
   session output), without opening the Kaggle website?
2. Can an interactive session be started headlessly (MCP create + poll)?
3. Do standard Jupyter REST/WebSocket/ZeroMQ operations work through Kaggle's
   connection endpoint?
4. Can incremental generation output be received (iopub stream)?
5. Can a single in-flight request be cancelled independently (interrupt)?
6. Is sustained, repeated inference over this channel authorized (§17)?

### 8.2 Fallback: file-poll transport (batch only)

If (and only if) the Jupyter connection is not obtainable: the adapter pushes
requests into the notebook (execute a cell that reads a JSON request and writes
a JSON response file), then polls `list_notebook_session_output` /
`download_notebook_output_zip`. This is a **batch** transport.

**Hard consequences of the fallback:**
- **No real streaming.** The repo rule from the spec stands: never simulate
  streaming by chunking a completed response. If the fallback is selected,
  the adapter returns non-streaming completions only.
- **Claude Code compatibility is then blocked** (its Messages API integration
  expects SSE). OpenCode / curl / OpenAI SDK keep working (non-streaming is
  valid). This consequence must be shown to the user, not hidden.
- Polling must be rate-limited (Kaggle applies dynamic rate limits — 429
  handling with backoff is mandatory).

### 8.3 Transport abstraction (internal, in `transport.py`)

```python
class KaggleTransport(Protocol):
    async def connect(self, session) -> None: ...
    async def initialize(self, configuration) -> dict: ...
    async def request(self, payload: dict) -> dict: ...
    def stream(self, payload: dict) -> AsyncIterator[dict]: ...  # real events only
    async def cancel(self, request_id: str) -> None: ...
    async def health(self) -> dict: ...
    async def disconnect(self) -> None: ...
```

Two implementations: `JupyterTransport` (8.1) and `FilePollTransport` (8.2).
The rest of the adapter is written against the protocol, so Phase-1 transport
verification does not invalidate the rest of the work.

---

## 9. Remote inference runtime (lives in the Kaggle notebook)

The notebook (`notebooks/inference-template.ipynb`, pushed private) is a
minimal inference runtime: load the model **once per session**, serve repeated
requests. All app management, API routing, and coding-tool execution stay on
the Mac.

### 9.1 Internal protocol envelopes (adapter ↔ runtime)

Request:

```json
{
  "protocol_version": "1.0",
  "request_id": "req-<uuid>",
  "operation": "generate",
  "payload": {
    "model": "Qwen/Qwen3-8B",
    "messages": [{"role": "user", "content": "…"}],
    "tools": [],
    "parameters": {"temperature": 0.6, "top_p": 0.95,
                   "top_k": 20, "max_new_tokens": 2048},
    "thinking": false,
    "stream": true
  }
}
```

Response events (`event` field): `request.accepted`, `generation.started`,
`generation.text.delta`, `generation.reasoning.delta`,
`generation.tool_call.started`, `generation.tool_call.delta`,
`generation.tool_call.completed`, `generation.completed`,
`generation.cancelled`, `generation.error`. Every event carries `request_id`
and a monotonically increasing `seq`.

### 9.2 Operations

`health` · `hardware` · `initialize` · `load_model` · `unload_model` ·
`generate` · `count_tokens` · `cancel` · `status` · `shutdown`

### 9.3 Hardware discovery (inside Kaggle, no CUDA management by us)

```python
import torch
def discover_hardware():
    devices = []
    for index in range(torch.cuda.device_count()):
        props = torch.cuda.get_device_properties(index)
        free, total = torch.cuda.mem_get_info(index)
        devices.append({
            "index": index, "name": props.name,
            "total_memory_bytes": total, "free_memory_bytes": free,
            "compute_capability": [props.major, props.minor]})
    return {"gpu_available": torch.cuda.is_available(),
            "gpu_count": len(devices), "devices": devices,
            "torch_version": torch.__version__}
```

Also collect system RAM, disk free, package versions, and any
session-imposed limits (the 12-hour notebook execution cap is documented; TPU
is 9 hours). This feeds both the `load_model` fit check and the GUI status
panel.

### 9.4 The reasoning/tool contract — must mirror the local server

This is the single most repo-specific requirement. The runtime must produce
outputs the existing consumers already understand:

- **Qwen3 thinking split**: use `tokenizer.apply_chat_template(…,
  enable_thinking=…)`; parse `<think>…</think>` and return the reasoning in a
  **separate field**, never inline in the text. The adapter then emits an
  OpenAI-style response whose `choices[0].message.reasoning` (and
  `reasoning_content`) carries it — the same shape mlx-lm ≥ 0.32 emits, so
  OpenCode (reads `reasoning`) and the LiteLLM bridge (maps `reasoning` →
  `reasoning_content` for Claude Code) work unchanged.
- **Sampling parity**: honor the repo's defaults (`temp 0.2 / top-p 0.8 /
  top-k 20`) but allow override; Qwen3 thinking mode per model card is
  0.6/0.95/20 — runtime applies the card's guidance when thinking is on, and
  **never uses greedy decoding with thinking on** (documented degradation
  risk).
- **Tool calls**: the adapter translates Anthropic-format tool definitions
  (`input_schema`) to OpenAI `function` format before sending, and translates
  returned `tool_calls` back to Anthropic `tool_use` blocks with stable ids.
  The local code already converts these shapes for the bridge; the adapter
  reuses the same conversion in its process.
- **No fake thinking signatures** (Anthropic stream): thinking is reported
  through the reasoning field only; nothing claims Anthropic thinking-block
  signatures.
- **Streaming honesty**: `generation.text.delta` events are forwarded to SSE
  only when the transport produced them genuinely (§8).

### 9.5 Model loading (reference shape, Qwen 3)

`BitsAndBytesConfig(load_in_4bit=True, bnb_4bit_quant_type="nf4",
bnb_4bit_use_double_quant=True, bnb_4bit_compute_dtype=torch.float16)` with
`device_map="auto"` (Accelerate distributes across the two T4s),
`trust_remote_code=False`. Production requirements on top of this starting
point: VRAM preflight against `discover_hardware()`, pinned dependency
versions, model-specific template args, init timeouts, and an actual
generation health check after load.

---

## 10. Remote model compatibility and manifest

Local MLX weights cannot be loaded by Transformers. The Kaggle path uses the
**upstream Hugging Face repos**, kept in a separate manifest
(`manifests/models.json`) — they never enter `availableModels` and never
touch the MLX/oMLX paths. The manifest reuses the existing tag vocabulary
(`Agent` / `Code` / `Chat` / `Reasoning` / …) and one-sentence summaries so
the CLI picker and GUI render identically to local models.

| Local family | Remote repo | v1 status |
|---|---|---|
| Qwen 3 4B | `Qwen/Qwen3-4B` | initial smoke test |
| Qwen 3 8B | `Qwen/Qwen3-8B` | **recommended baseline** (bf16 ~16 GB; 4-bit ~5 GB + overhead) |
| Qwen 3 14B | `Qwen/Qwen3-14B` | 4-bit on dual T4, stretch goal |
| Qwen 3 30B-A3B / 32B | `Qwen/Qwen3-30B-A3B` / `-32B` | memory-dependent; 4-bit only |
| Qwen 4 35B-A3B | `Qwen/Qwen4-35B-A3B` | **deferred** (see below) |

Weight-only memory estimate (excludes KV cache, embeddings, buffers — the
manifest must state this):

| Model | 4-bit | 8-bit | 16-bit |
|---|---|---|---|
| Qwen3-4B | ~2 GB | ~4 GB | ~8 GB |
| Qwen3-8B | ~4 GB | ~8 GB | ~16 GB |
| Qwen3-14B | ~7 GB | ~14 GB | ~28 GB |
| Qwen3-30B-A3B | ~15 GB | ~30 GB | ~60 GB |
| Qwen3-32B | ~16 GB | ~32 GB | ~64 GB |

Dual T4 = 32 GB combined VRAM → baseline 8B (any precision), 14B comfortable
at 4-bit, 32B 4-bit feasible via `device_map="auto"` but KV-cache-constrained.
The manifest records a `minVRAMGB` + `minGPUs` per entry and the runtime
refuses to load when the live `hardware` result can't satisfy it
(`INSUFFICIENT_MEMORY`).

**Qwen 4 is deliberately deferred**: its 35B designation excludes the 20B
n-gram embedding and 2B MTP module, its tokenizer needs `trust_remote_code`
+ `tiktoken`, its FP8 checkpoint is not natively accelerated on T4 (Turing has
no FP8 tensor cores), and its vision encoder is out of scope anyway (this repo
serves text-only). Validate Qwen 3 end-to-end first.

---

## 11. Usage & quota tracking (first-class feature)

**Requirement:** the user must always see GPU time spent, time remaining in
the free Kaggle quota, per-session usage, and per-request token usage — in
both CLI and GUI, with warnings and an optional hard stop.

### 11.1 Honest constraint

Kaggle's documented MCP/API surface does **not** expose a machine-readable
quota endpoint (the tools list contains no quota/usage tool). Therefore the
tracker is a **local ledger** of observed usage:

- `state/usage.json` — append-only event ledger:
  `{type: session_start|session_end|request, kernel_session_id, ts_utc,
  gpu_seconds, prompt_tokens, completion_tokens, request_id}`.
- GPU time = wall-clock from `session_start` (create succeeded) to
  `session_end` (cancel/expire), recorded by the adapter which owns the
  session. Requests additionally record token usage from the runtime's
  `usage` payload.
- **Rolling 7-day window** matches a weekly quota; the cap is configurable
  (`quota.weekly_gpu_hours`, default **30** — Kaggle's nominal free GPU
  quota; the brief makes it configurable because the actual figure is
  account-dependent and may change).
- **Remaining** = cap − sum(gpu_seconds in window). Projected end-of-window
  usage uses a simple linear projection.
- The user can reconcile with Kaggle's official quota page (a "Verify on
  Kaggle" link in the GUI; the Settings page shows the authoritative number
  after optional manual sync).
- Warnings at 80 % / 95 %; a user-configurable **hard stop** at 100 % refuses
  `create_notebook_session` (`QUOTA_EXHAUSTED`). Session expiry mid-run is
  also recorded as `session_end` (expired) so idle/abandoned time is counted.
- Per-request metrics (tokens, TTFT, throughput) live in the same ledger but
  under `metrics`, never prompt contents (§16/§17).

### 11.2 Surfaces

- **GUI**: a quota ring/bar in the Kaggle section — "GPU this week: 7.2 h /
  30 h · ~22.8 h left · last session 41 min · this request 1,204 tokens".
- **CLI**: `./kaggle.sh status` prints the same numbers; `./start_server.sh
  --backend kaggle` prints remaining time before starting.
- The existing log pane shows quota events via the normal `appendLog` flow.

---

## 12. API compatibility and client wiring

- The adapter serves `GET /v1/models` and `POST /v1/chat/completions` on
  **127.0.0.1:8001**, OpenAI-shaped, so `isServerUp()` (which polls
  `activePort`) and every config writer work with **zero changes** beyond
  `activePort` returning 8001 for `.kaggle`.
- `POST /v1/messages` (Anthropic) continues to be provided by the LiteLLM
  bridge, whose generated config already points at `activePort` — the bridge
  simply proxies 4001 → 8001. Token counting keeps flowing through the
  bridge; the runtime's `count_tokens` op backs the adapter's own accounting.
- No second API server, no new public endpoint, no new incoming Mac ports.
- **Remote/cloud errors are never silently redirected to local models** (and
  vice versa) — the error surfaces through the existing failed-state + API
  error envelope.

---

## 13. CLI specification (adapts to the existing script CLI)

The project's CLI is `setup.sh` + `start_server.sh`; no new command framework
is introduced. A new sibling script `kaggle.sh` (repo-root, `bash -n`-checked,
same style/coloring helpers as `setup.sh`) carries Kaggle-specific commands.

| Command | Behavior |
|---|---|
| `./setup.sh --backend kaggle` | runs local setup for the kaggle backend (venv + adapter + manifest), persists `~/.config/mac-mlx-agent/backend` |
| `./kaggle.sh setup` | same installer, standalone |
| `./kaggle.sh auth` | guided `kaggle auth login` or manual KGAT token → Keychain |
| `./kaggle.sh doctor` | venv, imports, auth, connectivity, quota, last-session status |
| `./kaggle.sh models` | prints the remote manifest (name, repo, size class, tag, summary) |
| `./kaggle.sh status` | session state + quota ledger (§11.2) |
| `./kaggle.sh repair` | re-install venv deps + re-validate |
| `./kaggle.sh uninstall` | remove venv + state (Keychain untouched) |
| `./start_server.sh --backend kaggle "Qwen/Qwen3-8B"` | start adapter → provision session → load model → health-ready (streams status to stdout) |
| `./start_server.sh --backend kaggle` | uses persisted model/default from manifest |

Backend normalization in `start_server.sh:36-38` gains `kaggle` as a valid
value; everything else falls back to `mlx` exactly as today.

---

## 14. macOS GUI specification

All UI reuses existing components; no new patterns are invented.

1. **Backend picker** (`ContentView.swift:1400`): a third segment
   **"Kaggle"** (`Text("Kaggle").tag(Backend.kaggle)`), same
   `.disabled(!server.canSwitchBackend)` gate. Switching triggers the same
   `switchBackend(to:)` path (stop → confirmed exit → start → rollback).
2. **Kaggle section** (mirrors the oMLX requirements section at
   `ContentView.swift:798`): status row (venv installed / auth connected /
   session state / GPU info / model loaded), **Install** button (shows
   progress, retry, repair), **Connect** button (auth flow), quota ring with
   hours-left and a "Verify on Kaggle" link, privacy disclosure (§17).
3. **Model picker**: when `backend == .kaggle`, the picker presents the
   remote manifest instead of `availableModels` (same row layout: name,
   params, tag, summary). Persisted via `Keys.kaggleModel`.
4. **Live runtime info** after provisioning: GPU count/name/VRAM (from
   `hardware`), model-loading progress, connection status, readiness, session
   expiry, quota, and machine-readable errors from §15 — all through the
   existing log + status UI.

---

## 15. Error model

Machine-readable codes consumed by both interfaces, translated into the
existing failed-state messages and the OpenAI-style error envelope
(`{"error": {"type": <code>, "message": …}}`):

| Code | Meaning | Behavior |
|---|---|---|
| `KAGGLE_NOT_INSTALLED` | adapter venv missing/broken | offer install |
| `AUTH_REQUIRED` / `AUTH_EXPIRED` | no/expired credentials | guided auth / re-auth |
| `GPU_UNAVAILABLE` | requested shape unavailable | inform + suggest shape |
| `QUOTA_EXHAUSTED` | weekly cap reached | block provisioning, show ledger |
| `SESSION_EXPIRED` | remote session ended | invalidate connection, offer restart |
| `CONNECTION_FAILED` | transport down | backoff reconnect (bounded) |
| `MODEL_UNSUPPORTED` | architecture not in manifest | reject |
| `INSUFFICIENT_MEMORY` | VRAM preflight failed | suggest smaller/quantized model |
| `MODEL_LOAD_FAILED` | runtime init failed | surface remote log tail (redacted) |
| `CONTEXT_EXCEEDED` / `GENERATION_TIMEOUT` / `REQUEST_CANCELLED` / `FEATURE_UNSUPPORTED` / `USAGE_NOT_AUTHORIZED` | as named | as named |

---

## 16. Performance and monitoring

Metric set (prompt contents never stored): provisioning latency, runtime
initialization, model download time, model load time, time-to-first-token,
tokens/sec, network overhead, per-GPU memory, context utilization,
request-failure rate, tool-call success rate. A local-vs-Kaggle benchmark
table (same Qwen3-8B prompts: short text, code, 8K/16K context, multi-step
tool calling) is filled in during Phase 6/10 — **no claim is made in advance
that dual T4 outperforms the M4 Max.**

---

## 17. Security and compliance (must ship)

- Credentials: macOS Keychain (`com.mlserver.kaggle`) only; subprocess env
  injection; redaction in all logs; no secrets in config/state files.
- Local API: unchanged localhost defaults and auth behavior.
- Remote connection: authenticated TLS; private notebook by default;
  `enable_internet` on only because HF downloads require it.
- Explicit user consent before any remote execution; prompts persistence
  disabled where controllable.
- Pinned model revisions and pinned dependency versions (local + remote).
- `trust_remote_code` off (except the deferred Qwen4 tokenizer case, which
  needs its own approval step).
- **AUP disclosure (mandatory UI copy):** Kaggle's Acceptable Use Policy
  prohibits server farming and activity unrelated to ML data science. The
  user must be shown, before first use, that (a) source code, prompts, tool
  definitions and tool results are processed on external infrastructure, and
  (b) sustained use as a general-purpose remote coding API is subject to
  Kaggle's authorization and account-level enforcement. For confidential
  repositories the user must confirm they are authorized to transmit the
  content. This is a hard gate, not a footnote.

---

## 18. Testing and acceptance checklist

Numbered executable verification scenarios (same style as the oMLX rollout),
run against a fresh clone and a fresh machine where possible:

**Regression (must pass before anything else is accepted)**
1. Fresh install: backend resolves to MLX; start/stop/model switch identical
   to v1.35.1.
2. Upgrade path: existing UserDefaults with `mlxServerBackend = omlx` still
   resolves to oMLX; no new keys break old configs.
3. `switchBackend` MLX ↔ oMLX ↔ M5-gate behaves exactly as before
   (stop-confirm-exit, rollback on failure).
4. OpenCode / LiteLLM config writers unchanged for local backends
   (diff against a v1.35.1 run).
5. `xcodebuild -project MLXServer.xcodeproj -scheme MLXServer -configuration
   Debug build` green after every phase; `bash -n setup.sh start_server.sh
   kaggle.sh` green.

**Kaggle feature**
6. CLI install → `doctor` all-green; GUI install mirrors it; both see the
   same installation; concurrent install attempt is lock-blocked.
7. Auth: browser login and KGAT-token paths; expired-token → `AUTH_EXPIRED`
   flow; secrets absent from state/logs.
8. Session: MCP create → poll → RUNNING → GPU `hardware` result correct →
   cancel; forced quit of the app cancels the remote session (no orphan
   burning quota).
9. Quota ledger: session start/end recorded; rolling-7-day sum, remaining,
   warnings, hard-stop all correct across CLI and GUI; idempotent on crash
   (no double-count).
10. Inference: Qwen3-8B baseline generation; thinking on/off split into
    `reasoning` (OpenCode and bridge both consume it); token counting;
    conversation history; context validation; cancellation.
11. Streaming: real deltas end-to-end if Jupyter transport verified;
    otherwise adapter must return non-streaming and the GUI states Claude
    Code is unavailable — never fake chunks.
12. Tool calls: Anthropic↔OpenAI conversion round-trip, partial-JSON tool
    args accumulate correctly, multi-step coding task via OpenCode.
13. No llama.cpp, no local CUDA/PyTorch, no Docker requirement anywhere.
14. AUP/privacy gate appears before first remote use and is acknowledged.

---

## 19. Implementation phases

Each phase ends with a build gate (`xcodebuild` Debug + `bash -n`) and a
commit on the `feat/kaggle-backend` branch — never on `main`. **No merge to
`main` until** the automated acceptance suite passes **and** the project owner
has completed their own manual end-to-end testing (macOS app, CLI, live
Kaggle sessions, regression) and explicitly approves the merge.

| Phase | Deliverable | Priority |
|---|---|---|
| 0 | Existing-repo inspection record (this brief's §2 anchors, re-verified) | Critical |
| 1 | **Transport verification** (Jupyter connection programmatic? streaming? authorized?) + quota page check → decision recorded in `docs/` | Critical |
| 2 | Shared dependency installer (venv + lock + flock; `kaggle.sh setup/repair/uninstall`) | High |
| 3 | Shared auth (browser + token → Keychain, expiry, redaction) | High |
| 4 | Session provisioning/termination via MCP + state file + adapter skeleton | High |
| 5 | Remote runtime notebook (ops, envelopes, hardware, load/generate) | High |
| 6 | Qwen3-8B baseline end-to-end + benchmark table starts | High |
| 7 | `Backend.kaggle` + adapter launch in `start()` + `activePort` 8001 + gates parameterized | High |
| 8 | QuotaTracker + usage surfaces (CLI + GUI) | High |
| 9 | CLI integration (`--backend kaggle`, `kaggle.sh` commands) | High |
| 10 | GUI integration (picker segment, Kaggle section, manifest picker, quota UI) | High |
| 11 | Claude Code / OpenCode testing (streaming-dependent) | High |
| 12 | Regression suite (§18) + docs (README/CHANGELOG) + release | Critical |
| 13 | Qwen 4 investigation | Secondary |

---

## 20. Open questions and risks

1. **Transport (existential):** can an external Jupyter connection be obtained
   and driven programmatically with real streaming? Until Phase 1 answers
   this, Phases 4+ are scoped to the adapter skeleton.
2. **Quota visibility:** no documented machine-readable quota endpoint — the
   ledger is local estimation reconciled manually. If Kaggle ships a quota
   API, swap the estimator for it.
3. **Authorization:** Kaggle's AUP is the binding constraint; this feature
   must never be positioned as a production API host. Usage patterns that
   look like server farming risk account action.
4. **Session lifetime:** interactive sessions expire on Kaggle's schedule
   (idle timeouts and the documented 12-hour execution cap); the adapter must
   treat expiry as a first-class event (`SESSION_EXPIRED`) and restart
   cleanly.
5. **Claude Code:** only works if (1) passes; otherwise the GUI/CLI must
   state the limitation explicitly.
6. **Rate limits:** dynamic 429 handling and conservative polling cadence for
   the file-poll fallback.

---

## 21. References

- Kaggle MCP server + tool schemas — https://www.kaggle.com/docs/mcp ·
  https://www.kaggle.com/docs/mcp.md (machine-readable)
- Kaggle Public API / auth (CLI login, tokens, OAuth PKCE, discovery
  endpoints, scopes) — https://www.kaggle.com/docs/api
- Official Kaggle CLI / SDK — https://github.com/Kaggle/kaggle-cli
- Kaggle Notebooks (sessions, limits, Jupyter server) —
  https://www.kaggle.com/docs/notebooks
- Kaggle Acceptable Use Policy — https://www.kaggle.com/aup
- Kaggle efficient GPU usage — https://www.kaggle.com/docs/efficient-gpu-usage
- Jupyter messaging protocol —
  https://jupyter-client.readthedocs.io/en/latest/messaging.html
- PyTorch (torch.cuda API) — https://pytorch.org/docs/stable/
- Transformers — https://huggingface.co/docs/transformers
- Accelerate — https://huggingface.co/docs/accelerate
- Bitsandbytes quantization (hardware minimums: LLM.int8() Turing+, NF4
  Pascal+) — https://huggingface.co/docs/transformers/quantization/bitsandbytes
- Qwen3-8B model card (template args, thinking params, context) —
  https://huggingface.co/Qwen/Qwen3-8B
- Qwen4-35B-A3B model card (architectural notes, tokenizer requirements) —
  https://huggingface.co/Qwen/Qwen4-35B-A3B
- Anthropic streaming events —
  https://platform.claude.com/docs/en/build-with-claude/streaming
- In-repo: `CLAUDE.md` (architecture + invariants), `ServerController.swift`
  (lifecycle), `setup.sh` / `start_server.sh` (CLI), `docs/oMLX-Implementation-Research/`
  (house style for backend-rollout briefs).
