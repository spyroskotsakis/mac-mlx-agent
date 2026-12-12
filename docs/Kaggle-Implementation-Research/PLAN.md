# Kaggle Backend — Implementation Plan

Branch: `feat/kaggle-backend` (off `main` @ v1.35.1, `2ecbd37`). Phases A–L,
build after each phase, atomic commit per surface, push as phases complete.
**No merge to `main`** until the automated suite passes AND the operator
completes their own manual end-to-end testing and explicitly approves.

Spec: `docs/kaggle-backend-tech-brief.md`. Mission:
`docs/kaggle-backend-implementation-prompt.md`. House style:
`docs/oMLX-Implementation-Research/PLAN.md`.

## Pre-seeded decisions (brief §20 — adopted, recorded)

| Question | Decision |
|---|---|
| Auth v1 | Kaggle CLI browser login (`kaggle auth login`) + manual `KGAT…` token → Keychain service `com.mlserver.kaggle`, account `api-token`. OAuth PKCE deferred (needs a client ID from Kaggle); nothing implemented for it. |
| Transport | `KaggleTransport` protocol + **FilePollTransport complete**; `JupyterTransport` skeleton behind the same protocol, gated on live verification (L4). Never simulate streaming. |
| Manifest v1 | `Qwen/Qwen3-4B`, `Qwen/Qwen3-8B` (baseline), `Qwen/Qwen3-14B` (4-bit). Existing tag vocabulary. **No Qwen4 code paths.** |
| Adapter port | **8001**, key-less local contract (only oMLX/oMLX-M5 require a key). |
| Quota | 7-day rolling window, UTC, cap **30 h** (configurable), hard stop **ON**, warnings 80 % / 95 %. |
| Session | private notebook `{username}/mlserver-inference`, `enable_internet=true` (HF downloads), T4×2 shape. |

## Deduplication analysis (required before any refactor)

**Duplication inventory (current):** none introduced by this feature. One
`ServerController` keeps owning all backends; the Kaggle adapter is a
**subprocess**, not a second controller. No existing function is forked.

**Why the current shape could block sharing:** `start()` hard-wires local
concepts — the `modelIsCached` gate (`:1607` flow), `memorySafetyBlock()`, and
a local model-serving command. A naive Kaggle implementation would fork
`start()` into a near-identical second function with a second health poll.

**Blast radius (all additive or one-line parameterizations; zero behavior
change when `backend != .kaggle`):**

| Area | Anchor (verified on `2ecbd37`) | Change |
|---|---|---|
| `Backend` enum | `ServerController.swift:146` | + `case kaggle` |
| `serverPort` / `requiresAPIKey` | `:160` / `:163` | per-case switch (kaggle → 8001 / false) |
| `resolveBackend` | `:1115` | accept `"kaggle"` (no downgrade) |
| `Keys` | `:1007` region | + `kaggleModel`, `kaggleAUPAcknowledged` |
| `activePort` | `:1084` | per-backend (mlx → `port`, omlx/omlxM5 → 8000, kaggle → 8001) |
| `start()` | `:1607` | third launch branch (adapter subprocess); local gates skipped for `.kaggle`, replaced by adapter-side gates |
| `stop()` / quit / confirm-exit / process-tree | `:1747` / `:1832` / `:1818` / `:1864` | **reused unchanged** |
| `switchBackend(to:)` | `:1777` | works via `activePort`; rollback applies |
| `killAllServers()` | `:1427` | + one command-line pattern (`kaggle_adapter`) |
| `beginHealthPoll()` / `isServerUp()` | `:1925` / `:3695` | **unchanged** — poll `activePort`; adapter answers `GET /v1/models` |
| config writers / auto-sync / port-mismatch | — | **unchanged** — already read `activePort` |
| health-flag pattern | `mlxLMHealthy` / `optiqHealthy` | mirrored: `kaggleAdapterHealthy` / `kaggleRuntimeAvailable` |
| `ContentView` picker | `:1400-1413` | + one segment; Kaggle section mirrors oMLX requirements section |
| model selection | `:1452` | second key + second manifest list when `.kaggle`; remote repos never enter `availableModels` |
| memory guard | `:1135` | **untouched** for local backends; skipped for `.kaggle` (remote VRAM preflight in adapter) |
| `setup.sh` | `check_status` / `--backend` / state file | + kaggle venv line, `kaggle` accepted, same persist mechanism |
| `start_server.sh` | normalize `:36-38` | + `kaggle`; dispatch starts adapter, polls 8001, persists |

**Behavior-preservation plan:** the adapter's local HTTP contract is the same
OpenAI shape `mlx_lm.server` exposes (`GET /v1/models`,
`POST /v1/chat/completions` with the §9.4 reasoning contract), so every
consumer written against `activePort` keeps working. Regression scenarios
1–5 prove MLX/oMLX stay byte-identical (config-writer diff included).

**No refactor is performed beyond the parameterizations above.** The shared
lifecycle stays implemented once; nothing is copy-pasted into a second
controller.

## Phases

- **A — Foundation (app):** `Backend.kaggle`, per-case port/key,
  `resolveBackend`, `Keys.kaggleModel`/`kaggleAUPAcknowledged`, `activePort`,
  `start()` adapter branch with parameterized gates, `killAllServers()`
  pattern, picker segment (disabled + hint when venv absent), minimal adapter
  serving static `GET /v1/models` from the manifest. Gate: Debug build +
  `bash -n`.
- **B — Installer:** venv + `requirements.lock` + `flock` install lock;
  `kaggle.sh setup|auth|doctor|models|status|repair|uninstall`;
  `installation.json`; shared state dir. Gate: fresh install → `doctor`
  all-green on this Mac.
- **C — Auth:** Keychain read/write, `kaggle auth login` wrapper, KGAT path,
  401 → `AUTH_EXPIRED`, log redaction. Gate: doctor with dummy token; grep
  state/logs/argv → no secret.
- **D — Session (MCP client):** direct HTTPS JSON-RPC to Kaggle MCP
  (create/status/cancel/info/save), Operation polling with backoff,
  `session.json`, state mapping, termination → best-effort cancel. Gate:
  table-driven tests against mock MCP responses.
- **E — Remote runtime:** notebook template, `protocol.py` envelopes/events
  (`request_id`/`seq`), all operations, `discover_hardware()`, Qwen3 NF4
  loader, reasoning contract (§9.4). Testable with a stub model (no local
  torch). Gate: `py_compile` + stub-model unit tests.
- **F — Transport:** `KaggleTransport` protocol, `FilePollTransport` complete
  (429-aware backoff), `JupyterTransport` skeleton + `transport.mode=file_poll`
  flag; streaming honesty. Gate: file-poll round-trip vs mock output files;
  non-streaming + "Claude Code unavailable" assertions.
- **G — Quota:** `QuotaTracker` + `usage.json` ledger, rolling 7-day UTC,
  remaining + projection, 80/95 % warnings, hard stop ON, crash idempotency.
  Gate: simulated-clock tests (create/cancel/expire/double-record).
- **H — CLI:** `setup.sh --backend kaggle`, `start_server.sh` dispatch
  (adapter → health poll 8001 → persist), `kaggle.sh` full wiring incl.
  `status` quota output. Gate: `bash -n` + `kaggle.sh status` vs mock adapter.
- **I — GUI:** Kaggle section (status, Install/Connect, quota ring,
  remaining-hours, Verify-on-Kaggle link), manifest picker on `.kaggle`, AUP
  gate, live runtime info via log/status. Gate: build + UI smoke vs mock
  adapter.
- **J — Integrations:** OpenCode config on 8001 key-less via existing
  writers; Anthropic↔OpenAI tool conversion in adapter; Claude Code only if
  transport genuinely streams (else explicit unavailable state). Gate: curl
  suite vs mock adapter (chat, tools, reasoning, non-streaming, errors).
- **K — Docs:** README Backends subsection (experimental, free quota, AUP),
  CHANGELOG. Model table / installer / Gatekeeper untouched.
- **L — Regression + audit:** full scenario suite on a fresh clone;
  parallelized verification; merged real output.

## Build gates (after A, E, I, and any Swift change)

```bash
cd MLXServer && xcodebuild -project MLXServer.xcodeproj -scheme MLXServer \
  -configuration Debug build        # zero errors
bash -n setup.sh start_server.sh kaggle.sh
python3 -m py_compile <changed adapter/runtime files>
```

## Progress

- [x] A — Foundation (app)
- [x] B — Installer
- [x] C — Auth
- [x] D — Session (MCP client)
- [x] E — Remote runtime
- [x] F — Transport
- [x] G — Quota
- [x] H — CLI
- [x] I — GUI
- [x] J — Integrations
- [x] K — Docs
- [x] L — Regression + audit

## Verification log (real output, this Mac — M4 Max, 36 GB, macOS 26.7)

- **Build gates:** `xcodebuild … Debug build` → BUILD SUCCEEDED after A/E/I/J;
  `bash -n setup.sh start_server.sh kaggle.sh` clean; `py_compile` clean.
- **Scenario 1 (fresh install → MLX):** Swift harness 22/22 PASS —
  resolveBackend(nil/""/invalid)→mlx, default model unchanged; live MLX
  start/stop on a cached Qwen3.5-2B: health 200, chat "MLX REGRESSION OK",
  clean SIGTERM, port 8080 freed.
- **Scenario 2 (upgrade paths):** harness — omlx stays omlx; omlxM5 downgrades
  to omlx on this non-M5 Mac; "omlx-m5" CLI spelling → mlx exactly as v1.35.1
  (verified against the tag's source); kaggle accepted with no downgrade.
- **Scenario 3 (switch protocol):** stop/confirmServerExit/start/rollback code
  reused unchanged; only an additive availability guard for .kaggle.
- **Scenario 4 (byte-identical local configs):** OpenCode + LiteLLM writer
  output compiled from v1.35.1 vs branch → `diff` EMPTY (byte-identical).
- **Scenario 6 (installer):** fresh install → doctor all-green; held flock
  blocks a concurrent setup with a clean InstallLocked error; uninstall removes
  venv+state (Keychain kept); reinstall → doctor green.
- **Scenario 7 (auth):** dummy-token doctor green; expiry → AUTH_EXPIRED;
  absent → AUTH_REQUIRED; logout clean; grep proves no secret in state/logs;
  Keychain via ctypes (no argv exposure). Browser login live = gate L1.
- **Scenario 8 (session):** scripted MCP create→QUEUED→RUNNING→cancel tests
  green; best-effort cancel on quit; orphan sweep pattern matches the adapter.
- **Scenario 9 (adapter contract):** curl vs mock adapter — /v1/models 200,
  chat 200 + usage, reasoning split + tool round-trip over HTTP, stream=true →
  FEATURE_UNSUPPORTED (no fake chunks), MODEL_UNSUPPORTED envelope, status
  mock=true / claude_code_available=false.
- **Scenario 10 (file-poll):** round-trip vs mock session output files green;
  non-streaming asserted; timeout/cancel/seq-validation tests green.
- **Scenario 11 (quota):** 16 simulated-clock tests green (start/end/expire,
  rolling window, 80/95 warnings, hard stop, crash idempotency); CLI status and
  GUI read the same QuotaTracker.summary.
- **Scenario 12 (error model):** every KAGGLE_* code → envelope + HTTP status
  table test green.
- **Scenario 13 (AUP):** start() hard-blocks unacknowledged; disclosure text
  asserted (names AUP + external processing); acknowledgment persisted.
- **Scenario 14 (fresh-clone audit):** parallelized subagents on a fresh clone
  of feat/kaggle-backend (commit 26af397):
  - Swift audit: Debug BUILD SUCCEEDED; bash -n exit 0; harness 22/22 PASS;
    scenario-4 config diff exit 0 (byte-identical). All gates PASS.
  - Adapter audit: py_compile exit 0; 79 unit tests OK; scenario-9 HTTP contract
    vs mock all green (/v1/models 200, chat 200 + usage, stream=true → 400
    FEATURE_UNSUPPORTED with no fake chunks, off-manifest → 400 MODEL_UNSUPPORTED,
    status mock=true / claude_code_available=false); scenario-11 CLI status quota
    identical to /kaggle/status. All steps PASS, zero failures.
- **Unit suite:** 79 tests green (`python3 -m unittest discover -s tests/kaggle`).

## Live-Kaggle gates (operator's account — spyroskotsakis)

- **L1 — VERIFIED LIVE.** `save_notebook` created the private notebook
  (`kernel_id 151542442`); `create_notebook_session` → polled `UNKNOWN → RUNNING`
  (session `381718622`, T4x2); `session.json` state=ready, gpu_count=2;
  `cancel_notebook_session` works. Real MCP schemas mapped (request-wrapped
  camelCase + hasX flags; session id in `metadata.kernelSessionId`; status field
  `status`).
- **L3 — VERIFIED LIVE.** `get_accelerator_quota` returns the authoritative
  quota: GPU `total_time_allowed 108000s` (= 30 h), `time_used 0s`, weekly
  refresh `2026-12-19`. `./kaggle.sh status --live` shows local ledger vs
  Kaggle official side by side.
- **L2 — BLOCKED (interactive generation).** The remote runtime materializes
  inside the notebook, but interactive request/response needs a push channel
  (see L4). Output retrieval (`list_notebook_session_output` /
  `download_notebook_output`) returned `Permission 'kernels.get' was denied`
  for the current token scope.
- **L4 — BLOCKED (existential transport gate).** Kaggle's MCP `tools/list`
  exposes session management (create/status/cancel/save/info/output) but **no
  execute-cell / send-input tool and no programmatic Jupyter connection URL**
  (`get_notebook_info` returns metadata + source blob, no connection endpoint).
  Therefore the adapter cannot yet push interactive generate requests into a
  running session via the documented MCP surface. File-poll remains the
  mock-verified transport; live interactive inference awaits a verified push
  channel (Jupyter connection URL, or a dataset-poll bridge). Until then the
  adapter provisions sessions + tracks quota live, and surfaces inference as
  unavailable rather than faking it.

### Candidate push channels to investigate (L4 follow-up)

1. Jupyter connection URL via a non-MCP Kaggle endpoint (VS Code/Colab external
   connection flow) — needs reverse-engineering the connection handshake.
2. Dataset-poll bridge: adapter writes request JSON via `upload_dataset_file`;
   notebook loop downloads the dataset each poll (internet on); responses read
   back via output download (needs `kernels.get` scope granted).
