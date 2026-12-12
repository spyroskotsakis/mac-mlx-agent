# Kaggle Backend — Agent Execution Prompt

Hand this file to the implementing agent (Claude Code / Hermes worker). It is
self-contained, but the agent MUST first read `CLAUDE.md` and `AGENTS.md` in the
repo root and treat every invariant there as binding, then read the feature
spec it sequences: **`docs/kaggle-backend-tech-brief.md`** (the "brief"; section
numbers below refer to it).

This file does **not** restate the brief. It sequences its phases, adds
guardrails the brief doesn't state, pre-seeds every open question so the agent
never stalls, and defines the verification bar. At each step the agent re-reads
the quoted brief section.

---

## Mission

Add **Google Kaggle** as a third, opt-in inference backend in the existing
`Backend` picker (macOS app) and the `--backend` flag (CLI), next to MLX
(default) and oMLX — reusing the existing shared lifecycle controller, with
**GPU usage/quota tracking** (time spent, time left, per-request tokens) in
both surfaces. The default local path must stay byte-identical in behavior.

Success criteria: MLX remains the default everywhere; switching to Kaggle and
back uses the same switch protocol as oMLX; the Kaggle path is an adapter
subprocess on **127.0.0.1:8001**, never a second controller; quota tracking
works in CLI and GUI; no fake streaming; no local PyTorch/CUDA/llama.cpp.

**Working mode:** fully autonomous development — the operator expects a
**production-ready delivery**, not a demo. Do not pause for approvals,
sign-offs, or check-ins between phases: proceed through A–L, build, test,
commit, and push to the feature branch as you go. Ship real builds, real
tests, and real verification output; leave no stubs or placeholders behind.
The only hard stops are the live-Kaggle steps that physically need the
operator's account (§8 L1–L4) and the merge to `main` (§7), which the
operator performs after completing their own manual testing.

## 1. Read first (context loading)

- `CLAUDE.md` — architecture, model/classification system, critical invariants:
  memory guard, ports 8080/8000/4001, KV-cache/sampling defaults, LiteLLM venv
  pinning, OpenCode `limit.output`, release rules, **no AI attribution
  anywhere**. `AGENTS.md` — the hard rules.
- `docs/kaggle-backend-tech-brief.md` — the spec. Re-read per phase:
  §2 (current architecture + exact hooks), §3 (Backend.kaggle + adapter),
  §4 (dedup analysis), §5 (install/storage), §6 (auth), §7 (session
  lifecycle), §8 (transport), §9 (runtime + reasoning contract §9.4),
  §10 (model manifest), §11 (quota), §12 (client wiring), §13–§14 (CLI/GUI),
  §15 (errors), §17 (security/AUP), §18 (acceptance), §19 (phases), §20
  (open questions).
- `docs/oMLX-Implementation-Research/backend_selection_implementation_prompt.md`
  and `PLAN.md` — house style for backend rollouts (execution protocol,
  phases, DoD scenarios). Match it.
- `docs/oMLX-Implementation-Research/omlx_backend_integration_example.py` —
  process-controller reference (lifecycle shape the adapter process follows).

## 2. Code map (exact hooks — touch only these)

`MLXServer/MLXServer/ServerController.swift`
- `enum Backend` (`:146`) — add `case kaggle`; `serverPort` (`:160`) and
  `requiresAPIKey` (`:163`) become per-case (kaggle → 8001 / **no key** —
  local client configs stay key-less; only oMLX/oMLX-M5 require a key).
- `resolveBackend(_:)` (`:1115`) — accept `"kaggle"` as valid; no downgrade.
- `Keys` (`:1002`) — add `kaggleModel` (`"mlxServerKaggleModel"`) and
  `kaggleAUPAcknowledged`.
- `activePort` (`:1084`) — per-backend: mlx → `port`, omlx/omlxM5 → 8000,
  kaggle → 8001.
- `start()` (`:1607`) — a third launch branch: spawn
  `<kaggle-venv>/bin/python -m kaggle_adapter --port 8001 --state <state-dir>`.
  **No secrets in argv** — the adapter reads the Keychain itself. The local
  gates (`modelIsCached` `:1625`, `memorySafetyBlock()` `:1616`) are skipped
  for `.kaggle` and replaced by adapter-side gates (venv installed, auth OK,
  quota not exhausted, remote model in manifest).
- `stop()` (`:1747`) / `stopSynchronouslyForQuit()` (`:1832`) /
  `confirmServerExit()` (`:1818`) / `processTreePIDs` (`:1864`) — reused
  unchanged for the adapter process.
- `switchBackend(to:)` (`:1777`) — works for `.kaggle` via `activePort`;
  rollback path applies.
- `killAllServers()` — add the adapter's command-line pattern so an orphaned
  adapter is reclaimed on relaunch.
- `beginHealthPoll()` / `isServerUp()` — unchanged; they poll `activePort`
  (the adapter must answer `GET /v1/models`).
- Config writers / `autoSyncOpenCodeConfig` / port-mismatch checks — unchanged;
  they already read `activePort`.
- Health-flag pattern (`mlxLMHealthy`, `optiqHealthy`) — mirror as
  `kaggleAdapterHealthy` / `kaggleRuntimeAvailable`.

`MLXServer/MLXServer/ContentView.swift`
- Backend picker (`:1400-1413`) — third segment `Text("Kaggle").tag(Backend.kaggle)`,
  same `.disabled(!server.canSwitchBackend)` gate.
- Kaggle section (mirror the oMLX requirements section `:798`): venv status,
  Install/Connect buttons, quota ring, AUP disclosure.
- Model picker (`:1452`) — when `backend == .kaggle`, present the remote
  manifest (`manifests/models.json`) instead of `availableModels`.

`setup.sh` — `check_status()` (`:453`) gains the kaggle venv line;
`install_litellm()` (`:508-512`) is the venv pattern to mirror;
`--backend` handling (`:414-431`) accepts `kaggle`; state file write
(`:919-922`) unchanged mechanism.

`start_server.sh` — backend normalize (`:36-38`) accepts `kaggle`; dispatch
starts the adapter, polls `http://127.0.0.1:8001/v1/models` once healthy, then
persists the backend.

New files: repo-root `kaggle.sh`; adapter source under
`~/Library/Application Support/MLXServer/kaggle/runtime/` (shipped from the
repo at `kaggle_adapter/`, copied into the state dir at install — keep the
repo copy the source of truth).

## 3. Hard constraints (non-negotiable)

1. **Additive only.** No unrelated refactors, renames, reformatting. With
   Kaggle not selected, every existing behavior stays exactly as today.
2. **One controller, no duplicated code** (repo hard rule). The adapter is a
   subprocess owned by the existing `ServerController`; shared lifecycle logic
   (process-tree stop/exit-confirmation, health polling, config writing, port
   checks) stays implemented once, parameterized per backend. Any refactor to
   enable sharing requires the written dedup analysis first (duplication
   inventory, why the current shape blocks sharing, blast radius, what stays
   byte-identical) — recorded in the PLAN file, never for style.
3. **MLX is the default.** Missing/invalid preference → `.mlx`, silently, on
   both surfaces, fresh installs and upgrades.
4. **Ports.** 8080 (MLX), 8000 (oMLX), 4001 (bridge) untouched; Kaggle adapter
   = **8001**. Never bind anything else.
5. **Remote models never enter `availableModels`.** The Kaggle manifest is a
   separate list; Transformers/PyTorch repos must never reach the MLX/oMLX
   launch paths.
6. **No local PyTorch / Transformers / CUDA / llama.cpp / Docker.** The Mac
   installs only the adapter's light venv (`kaggle`, `httpx`, `jupyter_client`
   as verified). Remote inference deps live only inside the Kaggle notebook.
7. **No fake streaming** (brief §8). If the active transport cannot produce
   genuine incremental events, the adapter returns non-streaming responses and
   the GUI/CLI state the consequence (Claude Code unavailable on that path).
8. **No silent cloud↔local fallback.** Failed Kaggle requests surface errors;
   they never reroute to MLX or vice versa.
9. **Quota hard stop defaults ON** (brief §11): refuse `create_notebook_session`
   at the cap; cap default 30 h/week, user-configurable; warnings at 80 %/95 %.
10. **AUP/privacy gate is mandatory** (brief §17): before the first remote
    request the user must acknowledge the disclosure; persist the
    acknowledgment (`Keys.kaggleAUPAcknowledged`), show it again only if
    revoked/reset.
11. **No AI attribution anywhere** — files, docs, CHANGELOG, release notes,
    commit messages.
12. **Repo invariants intact**: memory guard behavior for local backends
    unchanged; KV/sampling defaults unchanged; LiteLLM venv pinning unchanged;
    OpenCode `limit.output` unchanged; Gatekeeper/installer rules untouched.
13. **No approval prompts during development.** Work autonomously through all
    phases and commit/push to the feature branch without asking. Deliver
    production-ready code — the merge to `main` is the operator's gate, not
    yours (§7).

## 4. Pre-seeded decisions (record them; do not stop to ask)

From brief §20 (open questions) — adopt these defaults unless the operator
overrides:

- **Auth v1**: Kaggle CLI browser login (`kaggle auth login`) + manual
  `KGAT…` token, stored in Keychain service `com.mlserver.kaggle`
  (`api-token` account). OAuth 2.0 PKCE is deferred (needs a client ID from
  the Kaggle team) — implement nothing for it now.
- **Transport**: implement the `KaggleTransport` protocol + **FilePollTransport
  fully** (verifiable without live Kaggle). `JupyterTransport` ships as a
  skeleton behind the same protocol, gated on live verification (Phase 1
  item). Never simulate streaming.
- **Manifest v1**: `Qwen/Qwen3-4B`, `Qwen/Qwen3-8B` (baseline),
  `Qwen/Qwen3-14B` (4-bit) — classified with the existing tag vocabulary.
  Qwen 4: no code paths at all.
- **Adapter port**: 8001, key-less local contract.
- **Quota**: 7-day rolling window, UTC, cap 30 h, hard stop on, 80/95 %
  warnings.
- **Session**: private notebook `{username}/mlserver-inference`,
  `enable_internet=true` (HF downloads), T4×2 shape.

## 5. Execution protocol (plan-first)

1. **Plan first.** Write `docs/Kaggle-Implementation-Research/PLAN.md`
   (mirroring the oMLX PLAN.md: dedup analysis up front, phases, progress
   checkboxes) and track work with TodoWrite using the phases below.
2. **grep before edit.** `rg` each symbol, read the surrounding region, patch
   minimally. Never trust remembered line numbers.
3. **Dedup analysis before any refactor** (constraint 2). Copy it into PLAN.md.
4. **Implement in phases; build after each phase; commit per phase** (see §7).
5. **Build gates (run after A, E, I, and any Swift change):**
   ```bash
   cd MLXServer && xcodebuild -project MLXServer.xcodeproj -scheme MLXServer \
     -configuration Debug build   # zero errors
   bash -n setup.sh start_server.sh kaggle.sh
   python3 -m py_compile <changed adapter/runtime files>
   ```
6. **No fabricated output.** Every verification result in the final report
   comes from real command output, pasted. Anything that needs live Kaggle
   access is reported as **blocked-on-user**, with the exact command to run —
   never claimed as passing.

## 6. Phases (A–L)

- **A — Foundation (app):** `Backend.kaggle` + `serverPort`/`requiresAPIKey`
  per-case, `resolveBackend`, `Keys.kaggleModel` + `Keys.kaggleAUPAcknowledged`,
  `activePort` per-backend, `start()` adapter branch with local gates
  parameterized for `.kaggle`, `killAllServers()` pattern, picker segment
  (stub: disabled with "not installed" hint when the venv is absent), a
  minimal adapter that serves a static `GET /v1/models` (manifest) so health
  polling works. Gate: build + `bash -n`.
- **B — Installer:** venv + `requirements.lock` + `flock` install lock;
  `kaggle.sh setup | auth | doctor | models | status | repair | uninstall`;
  `installation.json`; shared state dir recognized by app and CLI. Gate:
  fresh install → `kaggle.sh doctor` all-green on this Mac.
- **C — Auth:** Keychain read/write (`com.mlserver.kaggle`), `kaggle auth
  login` wrapper, KGAT token path, expiry detection (401 →
  `AUTH_EXPIRED`), log redaction scrubber. Gate: `doctor` with a dummy token;
  grep the state dir + logs → no secret present.
- **D — Session (MCP client):** direct HTTPS calls to Kaggle's MCP
  (`create_notebook_session`, `get_notebook_session_status`,
  `cancel_notebook_session`, `get_notebook_info`, `save_notebook`) with
  Bearer token; Operation polling with backoff; `session.json`; state-machine
  mapping onto `ServerState`; termination handler → best-effort cancel. Gate:
  table-driven unit tests against recorded/mock MCP responses (no live
  credentials required).
- **E — Remote runtime:** notebook template (`inference-template.ipynb`),
  `protocol.py` envelopes + events with `request_id`/`seq`, operations
  (health/hardware/initialize/load_model/unload_model/generate/count_tokens/
  cancel/status/shutdown), `discover_hardware()`, Qwen3 loader (4-bit NF4,
  `device_map="auto"`, `trust_remote_code=False`), **the reasoning contract
  (brief §9.4)**: `apply_chat_template(enable_thinking=…)`, `<think>` split
  into a separate `reasoning` field, OpenAI-shaped output. Runtime is written
  testable with a stub model (unit tests for template/envelope/parsing — no
  local torch). Gate: `py_compile` + stub-model unit tests green.
- **F — Transport:** `KaggleTransport` protocol, `FilePollTransport` complete
  (request cell → execute → output-file polling with backoff, 429-aware),
  `JupyterTransport` skeleton + feature flag `transport.mode=file_poll`.
  Streaming honesty enforced in the adapter. Gate: file-poll round-trip
  against mock session output files; assert non-streaming responses + GUI
  "Claude Code unavailable" state when file-poll is active.
- **G — Quota:** `QuotaTracker` + `usage.json` ledger (session_start/end,
  expire, per-request tokens), rolling 7-day window, remaining + projection,
  80/95 % warnings, hard stop default ON, crash idempotency. Gate: simulated-
  clock tests covering create/cancel/expire/double-record prevention.
- **H — CLI:** `setup.sh --backend kaggle` (installer branch + state file),
  `start_server.sh` dispatch (adapter start → health poll on 8001 → persist),
  `kaggle.sh` full wiring incl. `status` quota output. Gate: `bash -n` +
  `./kaggle.sh status` against the local mock adapter.
- **I — GUI:** Kaggle section (status row, Install/Connect, quota ring,
  remaining-hours, "Verify on Kaggle" link), manifest model picker on
  `.kaggle`, AUP acknowledgment gate, live runtime info (GPU/model/load
  progress/session expiry) via the log + status UI. Gate: build + manual
  UI smoke against the mock adapter.
- **J — Integrations:** OpenCode config on 8001 (key-less) via existing
  writers; Anthropic↔OpenAI tool-call conversion in the adapter; Claude Code
  path only if transport streams genuinely (else explicit "unavailable"
  state). Gate: `curl` suite against the mock adapter — chat, tools,
  reasoning field, non-streaming, error envelope.
- **K — Docs:** README "Backends" subsection gains Kaggle (experimental,
  free-quota, AUP disclosure), CHANGELOG entry. Do **not** touch the model
  table, one-line installer, or Gatekeeper instructions.
- **L — Regression + audit:** full §8 scenarios on a fresh clone.

## 7. Commit & release hygiene

- Branch `feat/kaggle-backend` off `main`; atomic commits per surface
  (`feat(app): …`, `feat(cli): …`, `feat(adapter): …`, `docs: …`).
- **Re-check git before every commit** (`git branch -av`, `git log --all
  --oneline`, `git status`): the operator edits this repo in parallel during
  sessions; feature branches may merge or vanish mid-task, and WIP files may
  appear. Never clobber them; include them only if they belong to the change.
- Push to `feat/kaggle-backend` autonomously as phases complete — no approval
  prompts. **Never merge to `main`.** Merging happens only after the automated
  suite passes **and the operator has completed their own manual end-to-end
  testing** (app, CLI, live Kaggle, regression) and explicitly approves it.
  Until then the feature branch is the single integration point; keep it
  buildable and testable at every commit.
- **No AI attribution, no `Co-Authored-By`** — repo hard rule, applies to
  commits and all docs written.
- New files land in the repo (`kaggle.sh`, `kaggle_adapter/`, manifest,
  notebook template, PLAN.md) so a fresh clone reproduces the feature.

## 8. Definition of Done — verification scenarios (all must pass)

Real command output pasted into the report for each.

**Regression (must pass before anything else is accepted)**
1. Fresh install: backend resolves to MLX; start/stop/model-switch identical
   to v1.35.1 behavior.
2. Upgrade path: stored `mlxServerBackend = omlx` / `omlx-m5` (incl. M5
   downgrade guards) resolves exactly as today; no new defaults key breaks
   old configs.
3. `switchBackend` MLX ↔ oMLX protocol unchanged (stop → confirmed exit →
   start → rollback on failure).
4. OpenCode / LiteLLM config writers byte-identical for local backends
   (diff a config written pre-change vs post-change).
5. Build gates green after every phase.

**Kaggle feature**
6. Installer: app and CLI see the same installation; a concurrent second
   install is lock-blocked; `repair` and `uninstall` work.
7. Auth: browser-login wrapper and KGAT-token path both complete; an expired
   token triggers `AUTH_EXPIRED`; `grep` proves no secret in state, logs, or
   process argv.
8. Session: MCP client (mock) create → poll → RUNNING → `hardware` → cancel;
   app quit triggers best-effort cancel; `killAllServers()` reclaims an
   orphaned adapter.
9. Adapter contract (mock runtime, no live Kaggle): `GET /v1/models` + `POST
   /v1/chat/completions` incl. thinking split into `reasoning`, tool-call
   round-trip, and correct error envelope; OpenCode config points at 8001
   while Kaggle is active and back at 8080 after switching to MLX.
10. File-poll transport: full request/response round-trip against mock
    session output files; assert non-streaming responses and the GUI states
    Claude Code is unavailable — no fake chunking.
11. Quota (simulated clock): session start/end/expire events ledgered;
    rolling-7-day sum, remaining, 80/95 % warnings, hard stop at cap, crash
    idempotency (no double-count); identical numbers in CLI and GUI.
12. Error model: every `KAGGLE_*` code maps to a failed state and the API
    error envelope (table-driven test).
13. AUP gate: appears before the first remote request; acknowledgment
    persisted and honored.
14. Fresh-clone audit: clone the branch into `/tmp`, build, run scenarios 1,
    3, 9, 11 end-to-end with no assumptions; parallelize across headless
    `claude -p` subagents, each returning its own real command output; merge
    the results.

**Live-Kaggle (requires the operator's Kaggle account — report as
blocked-on-user, never claim without real output)**
L1. Real session create/poll/cancel + `hardware` discovery (dual T4).
L2. Qwen3-8B real download + load + generation incl. thinking split.
L3. Quota reconciliation against Kaggle's settings page.
L4. Jupyter-transport verification (the Phase-1 gate: programmatic connection
    URL? real incremental output? independent cancel?). Until L4 passes,
    file-poll is the active transport.

## 9. Final report format

1. Phases completed with build-gate outputs.
2. Verification results (scenarios 1–14) with real output.
3. Live-Kaggle items as blocked-on-user with exact commands for the operator.
4. Decisions recorded (pre-seeded defaults kept or overridden, and why).
5. Open risks (brief §20 leftovers).

---

Run it with:

```bash
claude -p "$(cat docs/kaggle-backend-implementation-prompt.md)"   # print mode
claude "$(cat docs/kaggle-backend-implementation-prompt.md)"      # interactive, resumable
```
