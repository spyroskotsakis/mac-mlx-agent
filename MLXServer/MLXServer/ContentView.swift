import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var server: ServerController
    @State private var showManualConfig = false
    @State private var kaggleTokenInput = ""
    @State private var kaggleConnectResult = ""
    @State private var showManualClaudeCode = false
    @State private var showManualLitellm = false
    @State private var fieldInfo: FieldInfo?
    @State private var maxTokensText = ""
    @FocusState private var maxTokensFocused: Bool
    @State private var contextText = ""
    @FocusState private var contextFocused: Bool

    /// A one-click install/config action awaiting confirmation. Auto-install and
    /// auto-config buttons modify the Python environment or overwrite a config
    /// file, so the user confirms each one before it runs.
    private enum PendingConfirm: String, Identifiable {
        case installMLX, installOptiQ, installTiktoken, installHF, installLitellm, installOMLX
        case writeOpenCode, writeClaudeCode, writeLitellm
        case deleteModel, deleteAllModels

        var id: String { rawValue }

        var title: String {
            switch self {
            case .installMLX: return "Install mlx-lm?"
            case .installOptiQ: return "Install mlx-optiq?"
            case .installTiktoken: return "Install tiktoken?"
            case .installHF: return "Install the Hugging Face CLI?"
            case .installLitellm: return "Install LiteLLM?"
            case .installOMLX: return "Install oMLX?"
            case .writeOpenCode: return "Write the OpenCode config?"
            case .writeClaudeCode: return "Write the Claude Code profile?"
            case .writeLitellm: return "Write the LiteLLM config?"
            case .deleteModel: return "Delete model?"
            case .deleteAllModels: return "Delete all models?"
            }
        }

        var message: String {
            switch self {
            case .installMLX:
                return "This runs pip install into your Python environment (mlx-lm, uvicorn, fastapi, tiktoken, huggingface_hub, brotli>=1.2.0) and may upgrade existing packages. You can run the same command yourself from “How to install mlx-lm manually”."
            case .installOptiQ:
                return "This runs pip install mlx-optiq into your Python environment — the second runtime that loads OptiQ-quantized models (mixed 4/8-bit with an MTP sidecar). Only needed for the OptiQ models in the picker."
            case .installTiktoken:
                return "This runs pip install tiktoken into your Python environment — the tokenizer library the Qwen4 oQ-e/affine8 remote-code tokenizers need. Only needed for those models."
            case .installHF:
                return "This runs pip install huggingface_hub (and pins brotli>=1.2.0, which model downloads need) into your Python environment. No Hugging Face account or token is needed."
            case .installLitellm:
                return "This creates an isolated .venv-litellm and installs litellm[proxy] there — it does not touch your mlx-lm environment."
            case .installOMLX:
                return "This runs `brew tap jundot/omlx && brew install jundot/omlx/omlx` (installs oMLX via Homebrew). You can also install the DMG from github.com/jundot/omlx/releases — see \"How to install oMLX manually\"."
            case .writeOpenCode:
                return "This overwrites ~/.config/opencode/opencode.jsonc (your existing file is backed up first). You can instead copy it by hand from “Manual”."
            case .writeClaudeCode:
                return "This overwrites ~/.config/mlx-local/claude-code.env (your existing file is backed up first). You can instead copy it by hand from “Manual”."
            case .writeLitellm:
                return "This overwrites ~/.config/mlx-local/litellm-mlx.yaml (your existing file is backed up first)."
            case .deleteModel:
                return ""
            case .deleteAllModels:
                return ""
            }
        }

        var actionLabel: String {
            switch self {
            case .installMLX: return "Install mlx-lm"
            case .installOptiQ: return "Install mlx-optiq"
            case .installTiktoken: return "Install tiktoken"
            case .installHF: return "Install hf"
            case .installLitellm: return "Install LiteLLM"
            case .installOMLX: return "Install oMLX"
            case .writeOpenCode: return "Write config"
            case .writeClaudeCode: return "Write profile"
            case .writeLitellm: return "Write config"
            case .deleteModel: return "Delete"
            case .deleteAllModels: return "Delete all"
            }
        }

        /// Overwriting a user's existing config is treated as destructive; a pip
        /// install into a Python env is a normal (but still confirmed) action.
        var destructive: Bool {
            switch self {
            case .installMLX, .installOptiQ, .installTiktoken, .installHF, .installLitellm, .installOMLX: return false
            case .writeOpenCode, .writeClaudeCode, .writeLitellm: return true
            case .deleteModel, .deleteAllModels: return true
            }
        }
    }

    var body: some View {
        TabView {
            ScrollView {
                serverTab
            }
            .tabItem { Label("Server", systemImage: "cpu") }

            ScrollView {
                connectTab
            }
            .tabItem { Label("Connect", systemImage: "link") }
        }
        .frame(minWidth: 880, minHeight: 600)
        .onAppear {
            server.onAppear()
            server.checkModelCached()
            server.checkOpenCodeConfig()
            server.checkOpenCode()
            // The installer fold-outs tell users to reopen the panel to re-detect
            // Claude Code / LiteLLM after installing them, so re-run those checks
            // here alongside the OpenCode ones.
            server.checkClaudeCode()
            server.checkLitellm()
            // Re-sync the written client configs to the current settings on every
            // launch, so an app upgrade (e.g. the new RAM-aware context default)
            // applies to existing configs without the user re-running setup.
            server.autoSyncOpenCodeConfig()
            server.autoSyncClaudeCodeConfig()
            maxTokensText = String(server.maxTokens)
            contextText = String(server.contextLength)
        }
        .onChange(of: server.selectedModel) { _, _ in
            server.checkModelCached()
            server.autoSyncOpenCodeConfig()
            server.autoSyncClaudeCodeConfig()
        }
        .onChange(of: server.port) { _, _ in
            server.checkOpenCodeConfig()
            server.checkLitellmConfigPort()
            server.checkPortConflicts()
        }
        .onChange(of: server.bridgePort) { _, _ in
            server.checkClaudeCodeProfilePort()
            server.checkPortConflicts()
        }
        .onChange(of: server.maxTokens) { _, newValue in
            maxTokensText = String(newValue)
            server.autoSyncOpenCodeConfig()
            server.autoSyncClaudeCodeConfig()
        }
        .onChange(of: server.contextLength) { _, newValue in
            contextText = String(newValue)
            server.autoSyncOpenCodeConfig()
            server.autoSyncClaudeCodeConfig()
        }
    }

    /// Dispatches a confirmed action. Every entry point here is also available
    /// as a manual terminal command or a "Manual" view, so a cautious user can
    /// do the same thing by hand instead of one-click.
    private func run(_ confirm: PendingConfirm) {
        switch confirm {
        case .installMLX: server.installMLX()
        case .installOptiQ: server.installOptiQ()
        case .installTiktoken: server.installTiktoken()
        case .installHF: server.installHF()
        case .installLitellm: server.installLitellm()
        case .installOMLX: server.installOMLX()
        case .writeOpenCode: server.writeOpenCodeConfig()
        case .writeClaudeCode: server.writeClaudeCodeConfig()
        case .writeLitellm: server.writeLitellmConfig()
        case .deleteModel: server.deleteModel()
        case .deleteAllModels: server.deleteAllModels()
        }
    }

    private func confirmTitle(_ confirm: PendingConfirm) -> String {
        confirm == .deleteModel ? "Delete \(server.selectedModel.displayName)?" : confirm.title
    }

    private func confirmMessage(_ confirm: PendingConfirm) -> String {
        switch confirm {
        case .deleteModel:
            return "This removes the model from the local HuggingFace cache and frees \(selectedModelSizeText) of disk space. You can download it again later."
        case .deleteAllModels:
            return "This removes every cached model from the local HuggingFace cache and frees \(allModelsSizeText) of disk space. You can download them again later."
        default:
            return confirm.message
        }
    }

    /// SwiftUI's `.alert` is unreliable inside a `MenuBarExtra(.window)` — the
    /// alert is a separate window, so clicking it steals focus, the menu-bar
    /// popover closes, and the alert (and often its action) is torn down with it.
    /// We present the confirmation as an `NSAlert` instead, which stays on screen
    /// independently of the popover and keeps the action running.
    private func confirm(_ action: PendingConfirm) {
        let alert = NSAlert()
        alert.messageText = confirmTitle(action)
        alert.informativeText = confirmMessage(action)
        if action == .deleteModel || action == .deleteAllModels {
            alert.alertStyle = .critical
        } else if action.destructive {
            alert.alertStyle = .warning
        }
        alert.addButton(withTitle: action.actionLabel)
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            run(action)
        }
    }

    private var serverTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            statusCard
            memorySection
            if !server.isReady {
                missingPrerequisitesBanner
            }
            if server.updateAvailable {
                updateBanner
            }
            if server.mlxOutOfMemory {
                outOfMemoryWarning
            }
            controls
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 14) {
                    requirementsSection
                    integrationsSection
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 14) {
                    modelSection
                    modelSettingsSection
                    advancedSection
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            logSection
            footer
        }
        .padding(16)
    }

    private var connectTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Connect to the local model")
                .font(.title3.bold())
            Text("The server speaks the OpenAI chat-completions API. Point any OpenAI-compatible client at the base URL below.")
                .font(.caption)
                .foregroundStyle(.secondary)

            copyRow(title: "Base URL", value: server.baseURL)
            copyRow(title: "Model", value: server.apiModelID)
            copyRow(title: "API key", value: "not-needed")
            copyRow(title: "Loaded model (HF id)", value: server.selectedModel.repoID)

            HStack(spacing: 16) {
                Text("Context window: \(server.effectiveContextLength) tokens")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text("Max output: \(server.maxTokens) tokens")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Endpoints").font(.subheadline).foregroundStyle(.secondary)
                endpointRow(method: "POST", path: "/v1/chat/completions", note: "chat + tool calling")
                endpointRow(method: "GET", path: "/v1/models", note: "list cached models")
            }

            codeBlock(title: "curl", code: server.curlExample)
            codeBlock(title: "Python — OpenAI SDK", code: server.pythonExample)

            Text("The API key is not checked — any non-empty value works.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func copyRow(title: String, value: String) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.caption2).foregroundStyle(.secondary)
                Text(value)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Button {
                copy(value)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help("Copy")
        }
    }

    private func endpointRow(method: String, path: String, note: String) -> some View {
        HStack(spacing: 8) {
            Text(method)
                .font(.caption2.monospaced().bold())
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.accentColor.opacity(0.15)))
                .foregroundStyle(Color.accentColor)
            Text(path)
                .font(.callout.monospaced())
                .textSelection(.enabled)
            Text(note)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer()
        }
    }

    private func codeBlock(title: String, code: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button("Copy") { copy(code) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            Text(code)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .windowBackgroundColor)))
        }
    }

    private func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    /// Parses the Max tokens text field and clamps it to the valid range.
    private func commitMaxTokens() {
        let parsed = Int(maxTokensText.trimmingCharacters(in: .whitespacesAndNewlines))
        let value = min(max(256, parsed ?? server.maxTokens), ModelDefaults.maxOutputTokens)
        server.maxTokens = value
        maxTokensText = String(value)
    }

    /// Parses the Context window text field and clamps it to the valid range.
    private func commitContext() {
        let parsed = Int(contextText.trimmingCharacters(in: .whitespacesAndNewlines))
        let cap = server.selectedModel.profile.maxContext
        let value = min(max(ModelDefaults.minContextLength, parsed ?? server.contextLength), cap)
        server.contextLength = value
        contextText = String(value)
    }

    /// Which setting the user tapped the "i" badge on — drives the inline popover.
    private enum FieldInfo: String, Identifiable {
        case context, temperature, topP, topK, kvBits
        var id: String { rawValue }

        var title: String {
            switch self {
            case .context: return "Context window"
            case .temperature: return "Temperature"
            case .topP: return "Top-p"
            case .topK: return "Top-k"
            case .kvBits: return "KV-cache bits"
            }
        }

        var detail: String {
            switch self {
            case .context:
                return "Every token of context grows the KV cache, so context is the single biggest memory lever.\n\n• Long task / big codebase → raise context, but watch the estimated footprint.\n• OOM / \"Insufficient Memory\" / crash → lower context first — halving it saves about the same memory as 4-bit→2-bit KV, with no quality loss.\n• Small model, huge native context → you can push it high, but the footprint warning tells you when you're near the limit.\n\nThe default is auto-sized to this Mac's RAM; raise it only if the Mac has RAM to spare."
            case .temperature:
                return "Controls how random the output is. Lower (near 0) = focused and deterministic; higher (near 2) = creative and varied. Too high makes the model ramble or wander off-topic."
            case .topP:
                return "Nucleus sampling: at each step the model only picks from the smallest set of most-likely tokens whose combined probability reaches p. Lower = safer and more predictable; higher = more diverse. Works together with Top-k."
            case .topK:
                return "Caps each step to the K most-likely next tokens. Lower = more conservative and coherent; higher = more variety but riskier. 0 disables the filter."
            case .kvBits:
                return "Quantizes the key/value cache (the model's memory of what it's read) to save RAM.\n\nDecision guide:\n• Works fine → leave at 4-bit (the default).\n• Output repetitive / quality off → raise to 8-bit.\n• OOM / \"Insufficient Memory\" / long-task crash → drop to 2-bit and/or lower context.\n• Big model + max context (e.g. 262K) → 2-bit is how it fits.\n• Small model (≤9B), short context → 8-bit or Off for max quality.\n\nContext is usually the bigger lever than bits. Rotating-KV models (Gemma 4, Ministral 3, Llama 3.2, GPT-OSS, Frost-Cyber-Mini) can't use bits — always full precision."
            }
        }
    }

    /// A small blue "i" badge that toggles an inline explanation below the control.
    /// Built from text (not an SF Symbol) so it always renders, including in the
    /// menu-bar popover.
    private func infoIcon(for field: FieldInfo) -> some View {
        Button {
            fieldInfo = (fieldInfo == field) ? nil : field
        } label: {
            Text("i")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 16, height: 16)
                .background(Circle().fill(fieldInfo == field ? Color.accentColor.opacity(0.5) : Color.accentColor))
        }
        .buttonStyle(.plain)
    }

    /// Inline explanation shown under a sampling control when its "(i)" is open.
    private func infoDetail(_ field: FieldInfo) -> some View {
        Text(field.detail)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .windowBackgroundColor)))
    }

    /// Opens `path` in Finder, falling back to the nearest existing ancestor so
    /// the click always lands somewhere sensible (a not-yet-created folder opens
    /// its parent instead).
    private func openInFinder(_ path: String) {
        var p = path
        while !FileManager.default.fileExists(atPath: p) {
            let parent = (p as NSString).deletingLastPathComponent
            if parent == p { break }
            p = parent
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: p))
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "cpu")
                .font(.title2)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text("MLX Server").font(.title3.bold())
                Text("Local model server for Xcode & coding agents")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text("v\(appVersion)")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color(nsColor: .controlBackgroundColor)))
                .overlay(Capsule().stroke(.quaternary))
        }
    }

    private var statusCard: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(server.state.color)
                .frame(width: 12, height: 12)
            Text(server.state.title)
                .font(.headline)
                .lineLimit(1)
            if server.state.isTransitioning {
                ProgressView().controlSize(.small)
            }
            Spacer()
            Text(verbatim: "port \(server.port)")
                .font(.callout.monospaced())
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.quaternary))
    }

    private var memorySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Memory", systemImage: "memorychip")
                    .font(.headline)
                Spacer()
                if let snap = server.memorySnapshot {
                    Text(pressureLabel(snap.pressure))
                        .font(.caption.bold())
                        .foregroundStyle(pressureColor(snap.pressure))
                }
            }

            if let snap = server.memorySnapshot {
                memoryBar(snap)

                Text(verbatim: String(format: "Used %.1f GB · Free %.1f GB · Total %.0f GB",
                                      snap.usedGB, snap.availableGB, snap.totalGB))
                    .font(.caption.monospaced())

                HStack(spacing: 0) {
                    Text(verbatim: String(format: "Model %.1f GB", snap.modelWeightGB))
                    Text(verbatim: snap.serverFootprintGB.map { String(format: " · Server %.1f GB", $0) } ?? " · Server —")
                }
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            } else {
                Text("Sampling…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.quaternary))
    }

    private func memoryBar(_ snap: MemorySnapshot) -> some View {
        GeometryReader { geo in
            let total = max(snap.totalGB, 0.001)
            let w = geo.size.width
            let server = snap.serverFootprintGB ?? 0
            let model = snap.serverFootprintGB != nil ? min(snap.modelWeightGB, server) : 0
            let runtime = snap.serverFootprintGB != nil ? max(0, server - snap.modelWeightGB) : 0
            let other = max(0, snap.usedGB - server)
            HStack(spacing: 1) {
                barSegment(w * model / total, .blue)
                barSegment(w * runtime / total, .purple)
                barSegment(w * other / total, .gray)
                barSegment(w * snap.availableGB / total, .green)
            }
        }
        .frame(height: 12)
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }

    private func barSegment(_ width: CGFloat, _ color: Color) -> some View {
        Rectangle().fill(color).frame(width: max(0, width))
    }

    private func pressureLabel(_ p: MemorySnapshot.Pressure) -> String {
        switch p {
        case .normal: return "Pressure: Normal"
        case .warning: return "Pressure: Warning"
        case .critical: return "Pressure: Critical"
        }
    }

    private func pressureColor(_ p: MemorySnapshot.Pressure) -> Color {
        switch p {
        case .normal: return .green
        case .warning: return .orange
        case .critical: return .red
        }
    }

    private var outOfMemoryWarning: some View {
        Label("The model ran out of memory (Metal OOM) — the server is no longer answering. Stop and restart, then avoid running two agents at once (a 35B model can't fit two large contexts on this much RAM). For concurrent agents, switch to Qwen3-14B.", systemImage: "exclamationmark.triangle.fill")
            .font(.callout)
            .foregroundStyle(.orange)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(.orange.opacity(0.4)))
    }

    /// Prominent, guided setup checklist shown at the top of the panel while
    /// anything needed to start is missing. Each item carries a one-line fix and
    /// points at the one-click buttons / install instructions in the sections below.
    private var missingPrerequisitesBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Missing prerequisites — \(server.setupGuide.count) left",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.orange)
                Spacer()
                Button("Check status") { server.checkAllPrerequisites() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(server.setupGuide) { step in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: step.optional ? "circle" : "exclamationmark.circle.fill")
                                .foregroundStyle(step.optional ? Color.secondary : Color.orange)
                                .font(.caption)
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 4) {
                                    Text(step.title).font(.callout.weight(.medium))
                                    if step.optional {
                                        Text("optional")
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                            .padding(.horizontal, 4)
                                            .padding(.vertical, 1)
                                            .background(Capsule().fill(Color(nsColor: .controlBackgroundColor)))
                                    }
                                }
                                Text(step.hint)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 190)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.orange.opacity(0.4)))
    }

    private var updateBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.down.circle.fill")
                .foregroundStyle(.green)
            Text("Update available — v\(server.latestVersion ?? "newer")")
                .font(.callout.weight(.medium))
            Spacer()
            Button("View release") {
                if let url = server.releaseURL { NSWorkspace.shared.open(url) }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.green.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.green.opacity(0.4)))
    }

    private var requirementsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Requirements").font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Button("Check status") { server.checkAllPrerequisites() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }

            readinessLine

            requirementRow(
                ok: server.pythonPath != nil,
                showAction: false,
                title: "Python 3",
                detail: pythonDetail,
                buttonTitle: "",
                action: {}
            )

            if server.pythonPath == nil {
                DisclosureGroup("How to install Python") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Everything here runs on Python — mlx-lm, the `hf` download tool, and the server itself. Install it with one of:")
                            .font(.caption)
                        codeBlock(title: "bash", code: "xcode-select --install  # provides /usr/bin/python3 (or install the Command Line Tools)")
                        Text("Homebrew (recommended):")
                            .font(.caption)
                        codeBlock(title: "bash", code: "brew install python@3.12")
                        Link("Or download from python.org/downloads →",
                             destination: URL(string: "https://www.python.org/downloads/")!)
                            .font(.caption)
                        Text("Then click \"Check status\" (or reopen the panel) so it re-detects Python.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 4)
                }
            }

            requirementRow(
                ok: server.resolvedExecutable != nil && server.mlxLMHealthy,
                showAction: server.resolvedExecutable == nil || !server.mlxLMHealthy,
                title: "mlx-lm (mlx_lm.server)",
                detail: mlxLMDetail,
                buttonTitle: server.resolvedExecutable == nil ? "Install" : "Repair",
                action: { confirm(.installMLX) }
            )

            if server.resolvedExecutable != nil && !server.mlxLMHealthy {
                Text("mlx_lm.server won't import — usually a conflicting transformers / huggingface_hub. Click Repair, and make sure LiteLLM uses its own venv (see Integrations).")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }

            if server.resolvedExecutable == nil {
                DisclosureGroup("How to install mlx-lm manually") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Run this in the terminal (the same Python the rest uses):")
                            .font(.caption)
                        codeBlock(title: "bash", code: "python3 -m pip install --upgrade mlx-lm uvicorn fastapi tiktoken huggingface_hub 'brotli>=1.2.0'")
                        Text("Then click \"Check status\" (or reopen the panel) so it re-detects mlx-lm.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 4)
                }
            }

            if server.selectedModel.profile.requiresOptiQ {
                requirementRow(
                    ok: server.optiqHealthy,
                    showAction: !server.optiqHealthy,
                    title: "mlx-optiq (OptiQ runtime)",
                    detail: optiqDetail,
                    buttonTitle: "Install",
                    action: { confirm(.installOptiQ) }
                )

                if !server.optiqHealthy {
                    DisclosureGroup("How to install mlx-optiq") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("OptiQ-quantized models (mixed 4/8-bit with an MTP sidecar) won't load on stock mlx_lm.server — the mlx-optiq runtime registers the extra architecture. This installs the runtime package only, not the model (the model downloads separately when you click Start).")
                                .font(.caption)
                            Text("1. Install it into the same Python environment that runs mlx-lm:")
                                .font(.caption)
                            codeBlock(title: "bash", code: "python3 -m pip install --upgrade mlx-optiq")
                            Text("2. Confirm it imports cleanly:")
                                .font(.caption)
                            codeBlock(title: "bash", code: "python3 -c \"import optiq; print('mlx-optiq OK')\"")
                            Text("3. Back in the app, click \"Check status\" (or reopen the panel) — this row turns green once mlx-optiq is detected. You can also just click Install above and the app runs step 1 for you.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.top, 4)
                    }
                }
            }

            if server.selectedModel.profile.requiresTrustRemoteCode {
                requirementRow(
                    ok: server.tiktokenHealthy,
                    showAction: !server.tiktokenHealthy,
                    title: "tiktoken (remote-code tokenizer)",
                    detail: tiktokenDetail,
                    buttonTitle: "Install",
                    action: { confirm(.installTiktoken) }
                )

                if !server.tiktokenHealthy {
                    DisclosureGroup("How to install tiktoken") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("This model ships Qwen's reference tokenizer as Python code (trust remote code), and that code imports tiktoken. The app passes --trust-remote-code for it automatically; only the tiktoken package needs installing.")
                                .font(.caption)
                            Text("1. Install it into the same Python environment that runs mlx-lm:")
                                .font(.caption)
                            codeBlock(title: "bash", code: "python3 -m pip install --upgrade tiktoken")
                            Text("2. Confirm it imports cleanly:")
                                .font(.caption)
                            codeBlock(title: "bash", code: "python3 -c \"import tiktoken; print('tiktoken OK')\"")
                            Text("3. Back in the app, click \"Check status\" (or reopen the panel) — this row turns green once tiktoken is detected. You can also just click Install above and the app runs step 1 for you.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.top, 4)
                    }
                }
            }

            requirementRow(
                ok: server.hfPath != nil,
                showAction: server.hfPath == nil,
                title: "Hugging Face CLI (hf)",
                detail: hfDetail,
                buttonTitle: "Install",
                action: { confirm(.installHF) }
            )

            if server.hfPath == nil {
                DisclosureGroup("How to install the Hugging Face CLI") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("The `hf` tool ships with `huggingface_hub`. Install it into the same Python environment as mlx-lm:")
                            .font(.caption)
                        codeBlock(title: "bash", code: "python3 -m pip install --upgrade huggingface_hub 'brotli>=1.2.0'")
                        Text("Then click \"Check status\" (or reopen the panel) so it re-detects `hf`.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 4)
                }
            }

            requirementRow(
                ok: server.omlxRuntimeAvailable,
                showAction: !server.omlxRuntimeAvailable,
                title: "oMLX (optional backend)",
                detail: omlxDetail,
                buttonTitle: "Install",
                action: { confirm(.installOMLX) }
            )

            if !server.omlxRuntimeAvailable {
                DisclosureGroup("How to install oMLX") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("oMLX is the optional second inference backend (port 8000). You only need it if you pick \"oMLX\" in the Backend picker — MLX (the default) doesn't need it.")
                            .font(.caption)
                        Text("Option 1 — Homebrew (recommended):")
                            .font(.caption)
                        codeBlock(title: "bash", code: "brew tap jundot/omlx https://github.com/jundot/omlx\nbrew install jundot/omlx/omlx")
                        Text("Option 2 — DMG:")
                            .font(.caption)
                        Link("Download the oMLX DMG →", destination: URL(string: "https://github.com/jundot/omlx/releases")!)
                            .font(.caption)
                        Text("Then click \"Check status\" (or reopen the panel) so it re-detects oMLX.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 4)
                }
            }

            requirementRow(
                ok: server.modelCached == true,
                showAction: server.modelCached == false,
                title: "Model files",
                detail: modelDetail,
                buttonTitle: server.modelPartialDownload ? "Retry download" : "Download",
                action: server.downloadModel,
                deleteAction: server.modelCached == true ? { confirm(.deleteModel) } : nil,
                folderAction: { openInFinder(server.modelFolderPath) }
            )

            if !server.modelMessage.isEmpty {
                Text(server.modelMessage)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            if server.isInstalling {
                if let progress = server.downloadProgress {
                    ProgressView(value: progress)
                        .controlSize(.small)
                    Text(downloadProgressLabel)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                    Text("Working…").font(.caption).foregroundStyle(.secondary)
                }
                if server.downloadRetrySecondsRemaining > 0 {
                    HStack(spacing: 8) {
                        Label("Retrying in \(server.downloadRetrySecondsRemaining)s…",
                              systemImage: "arrow.clockwise")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Button("Retry now") { server.retryNow() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        Button("Stop") { server.cancelDownload() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                } else {
                    Button("Stop download") { server.cancelDownload() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                ScrollView {
                    Text(server.installOutput.isEmpty ? "Waiting…" : server.installOutput)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(height: 90)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .windowBackgroundColor)))
            }
        }
    }

    /// A single "ready to go / N things left" line, so after installing a missing
    /// piece the user can click "Check status" and see whether they're done.
    @ViewBuilder
    private var readinessLine: some View {
        if server.isReady {
            Label("Ready to go — all prerequisites met.", systemImage: "checkmark.seal.fill")
                .font(.caption)
                .foregroundStyle(.green)
        } else {
            Label("Not ready — \(server.missingPrerequisites.joined(separator: ", ")) still needed.",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }

    private var pythonDetail: String {
        if server.pythonPath == nil { return "not installed — needed for mlx-lm, hf, and the server" }
        return server.pythonPath ?? ""
    }

    private var mlxLMDetail: String {
        if server.resolvedExecutable == nil { return "not installed" }
        if !server.mlxLMHealthy { return "installed but broken — dependency conflict" }
        return server.resolvedExecutable ?? ""
    }

    private var hfDetail: String {
        if server.hfPath == nil { return "not installed — needed to download models" }
        return server.hfPath ?? ""
    }

    private var optiqDetail: String {
        if server.optiqHealthy { return "installed — loads OptiQ (4/8-bit + MTP) models" }
        return "not installed — needed to run OptiQ models"
    }

    private var tiktokenDetail: String {
        if server.tiktokenHealthy { return "installed — needed by this model's remote-code tokenizer" }
        return "not installed — needed by this model's remote-code tokenizer"
    }

    private var omlxDetail: String {
        if server.omlxRuntimeAvailable { return "installed — optional oMLX backend (port 8000)" }
        return "not installed — optional, only for the oMLX backend"
    }

    private var modelDetail: String {
        if let cached = server.modelCached {
            if cached { return "downloaded" }
            return server.modelPartialDownload
                ? "download interrupted — incomplete (Retry resumes it)"
                : "not downloaded — required before first start"
        }
        return "checking…"
    }

    private var selectedModelSizeText: String {
        ByteCountFormatter.string(fromByteCount: server.selectedModelDiskBytes, countStyle: .file)
    }

    private var allModelsSizeText: String {
        ByteCountFormatter.string(fromByteCount: server.allModelsDiskBytes, countStyle: .file)
    }

    private var downloadProgressLabel: String {
        let pct = Int((server.downloadProgress ?? 0) * 100)
        if let total = server.downloadTotalBytes, total > 0 {
            let done = ByteCountFormatter.string(fromByteCount: server.downloadBytes, countStyle: .file)
            let all = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
            return "\(pct)% — \(done) of \(all)"
        }
        return "\(pct)% downloaded"
    }

    private func requirementRow(ok: Bool,
                                showAction: Bool,
                                title: String,
                                detail: String,
                                buttonTitle: String,
                                action: @escaping () -> Void,
                                deleteAction: (() -> Void)? = nil,
                                folderAction: (() -> Void)? = nil) -> some View {
        HStack(spacing: 8) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ok ? Color.green : Color.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout)
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            if let deleteAction {
                Button("Delete") { deleteAction() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!server.canSwitchModel || server.isInstalling)
            }
            if let folderAction {
                Button { folderAction() } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.borderless)
                .help("Show in Finder")
            }
            if showAction {
                Button(buttonTitle, action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(server.isInstalling)
            }
        }
    }

    private var integrationsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Integrations").font(.subheadline).foregroundStyle(.secondary)

            // OpenCode binary: detect whether the CLI is installed.
            HStack(spacing: 8) {
                Image(systemName: server.openCodePath != nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(server.openCodePath != nil ? Color.green : Color.orange)
                VStack(alignment: .leading, spacing: 1) {
                    Text("OpenCode").font(.callout)
                    Text(server.openCodePath ?? "not installed")
                        .font(.caption2)
                        .foregroundStyle(server.openCodePath == nil ? .orange : .secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
            }

            if server.openCodePath == nil {
                DisclosureGroup("How to install OpenCode") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("1. Install the CLI (official installer):")
                            .font(.caption)
                        codeBlock(title: "bash", code: "curl -fsSL https://opencode.ai/install | bash")
                        Text("Or with Homebrew:")
                            .font(.caption)
                        codeBlock(title: "bash", code: "brew install sst/tap/opencode")
                        Text("2. Reopen this panel (or restart the app) so it re-detects OpenCode.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 4)
                }
                .font(.caption2)
            }

            // Config: automatic or manual. The config is port-specific, so the
            // status re-checks the current port and flags a stale one.
            HStack(spacing: 8) {
                Image(systemName: configSymbol)
                    .foregroundStyle(configColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Config").font(.callout)
                    Text(configDetail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer()
                if showsAutoSetup {
                    Button(configButtonTitle) { confirm(.writeOpenCode) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(server.openCodePath == nil)
                }
                Button(showManualConfig ? "Hide" : "Manual") { showManualConfig.toggle() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button { openInFinder(server.configFolderPath) } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.borderless)
                .help("Show config folder in Finder")
            }

            if showManualConfig {
                manualConfigView
            }

            if !server.setupMessage.isEmpty {
                Text(server.setupMessage)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }

            claudeCodeSection
        }
    }

    /// Claude Code integration. Like OpenCode it's an agent front-end, but it
    /// speaks the Anthropic API, so it needs the LiteLLM bridge and its own env
    /// profile (sourced by the `claude-local` shell alias) instead of the OpenCode
    /// config file.
    private var claudeCodeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            // CLI: detect whether `claude` is installed and actually runs.
            HStack(spacing: 8) {
                Image(systemName: claudeCodeIcon)
                    .foregroundStyle(claudeCodeColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Claude Code").font(.callout)
                    Text(claudeCodeDetail)
                        .font(.caption2)
                        .foregroundStyle(server.claudeCodeVersion == nil ? .orange : .secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
            }

            Label("Claude Code is problematic with local models: it is slow and can stall or return empty replies. On Macs with limited RAM or compute it performs especially poorly — OpenCode is recommended for local agent work.", systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)

            if server.claudeCodePath == nil {
                DisclosureGroup("How to install Claude Code") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("1. Install the CLI:")
                            .font(.caption)
                        codeBlock(title: "bash", code: "curl -fsSL https://claude.ai/install.sh | bash")
                        Text("2. Reopen this panel (or click Check status) so it re-detects Claude Code.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 4)
                }
                .font(.caption2)
            } else if server.claudeCodeVersion == nil {
                // Installed but the binary doesn't run — a broken install.
                VStack(alignment: .leading, spacing: 6) {
                    Text("Claude Code is installed but not runnable — usually a broken install (a shim without its native binary).")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    codeBlock(title: "bash", code: "curl -fsSL https://claude.ai/install.sh | bash")
                    Text("Then reopen this panel (or click Check status) to re-verify.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 4)
            }

            // LiteLLM bridge: Claude Code's Anthropic → OpenAI translator proxy.
            HStack(spacing: 8) {
                Image(systemName: server.litellmConfigPortMismatch ? "exclamationmark.triangle.fill" : (litellmOk ? "checkmark.circle.fill" : "circle"))
                    .foregroundStyle(server.litellmConfigPortMismatch ? Color.orange : (litellmOk ? Color.green : Color.secondary))
                VStack(alignment: .leading, spacing: 1) {
                    Text("LiteLLM bridge").font(.callout)
                    Text(litellmDetail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Button(server.litellmConfigPortMismatch ? "Update config" : "Set up config") { confirm(.writeLitellm) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(server.litellmPath == nil)
                Button(showManualLitellm ? "Hide" : "Manual") { showManualLitellm.toggle() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                if server.litellmPath == nil || server.litellmVersion == nil {
                    Button(server.litellmPath == nil ? "Install" : "Repair") { confirm(.installLitellm) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                Button { openInFinder(server.litellmConfigFolderPath) } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.borderless)
                .help("Show bridge config folder in Finder")
            }

            if server.litellmConfigPortMismatch {
                Label("The bridge config points at a different MLX port — click \"Update config\" so Claude Code still reaches the server.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if showManualLitellm {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Write this to \(server.litellmConfigPath())")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    ScrollView {
                        Text(server.litellmConfigText)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(height: 140)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .windowBackgroundColor)))
                    HStack(spacing: 8) {
                        Button("Copy config") { copy(server.litellmConfigText) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        Button("Verify") { server.checkLitellm() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
            }

            if server.litellmPath != nil && server.litellmVersion == nil {
                VStack(alignment: .leading, spacing: 6) {
                    Text("litellm is installed but its proxy extras are missing (e.g. boto3).")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    codeBlock(title: "bash", code: "pip install 'litellm[proxy]'")
                    Text("Then reopen this panel (or click Check status) to re-verify.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 4)
            } else if server.litellmPath == nil {
                DisclosureGroup("How to install LiteLLM") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("1. Install LiteLLM with its proxy extras:")
                            .font(.caption)
                        codeBlock(title: "bash", code: "pip install 'litellm[proxy]'")
                        Text("2. Reopen this panel (or click Check status) so it re-detects LiteLLM.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 4)
                }
                .font(.caption2)
            }

            // Profile: a separate env file pointing Claude Code at the LiteLLM bridge.
            HStack(spacing: 8) {
                Image(systemName: server.claudeCodeProfilePortMismatch ? "exclamationmark.triangle.fill" : (server.claudeCodeProfileWritten ? "checkmark.circle.fill" : "circle"))
                    .foregroundStyle(server.claudeCodeProfilePortMismatch ? Color.orange : (server.claudeCodeProfileWritten ? Color.green : Color.secondary))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Profile").font(.callout)
                    Text(claudeCodeProfileDetail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Button(server.claudeCodeProfilePortMismatch ? "Update" : "Set up") { confirm(.writeClaudeCode) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(server.claudeCodePath == nil)
                Button(showManualClaudeCode ? "Hide" : "Manual") { showManualClaudeCode.toggle() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button { openInFinder(server.claudeCodeEnvFolderPath) } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.borderless)
                .help("Show profile folder in Finder")
            }

            if server.claudeCodeProfilePortMismatch {
                Label("The profile points at a different bridge port — click \"Update\" so Claude Code reaches the bridge.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if showManualClaudeCode {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Write this to \(server.claudeCodeEnvPath()) — or source it before running `claude`.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    ScrollView {
                        Text(server.claudeCodeConfigText)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(height: 150)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .windowBackgroundColor)))
                    HStack(spacing: 8) {
                        Button("Copy profile") { copy(server.claudeCodeConfigText) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        Button("Verify") { server.checkClaudeCode() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
            }

            // How to launch it — self-contained, no repo required.
            DisclosureGroup("How to start Claude Code") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("1. Click Start Server at the top — it launches the MLX server and the LiteLLM bridge together, so there's no separate bridge step.")
                        .font(.caption)
                    Text("2. Launch Claude Code pointed at the bridge:")
                        .font(.caption)
                    codeBlock(title: "bash", code: "source ~/.config/mlx-local/claude-code.env && claude")
                    Text("If you've set up the `claude-local` shell alias, `claude-local` does the same thing.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 4)
            }
            .font(.caption2)
        }
    }

    private var claudeCodeColor: Color {
        server.claudeCodeVersion != nil ? .green : .orange
    }

    private var claudeCodeIcon: String {
        server.claudeCodeVersion != nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
    }

    private var claudeCodeDetail: String {
        if let path = server.claudeCodePath {
            if let version = server.claudeCodeVersion {
                return "\(version) — \(path)"
            }
            return "installed but not runnable — \(path)"
        }
        return "not installed"
    }

    private var claudeCodeProfileDetail: String {
        if !server.claudeCodeProfileWritten { return "no env profile yet" }
        if server.claudeCodeProfilePortMismatch { return "profile points at a different bridge port — update it" }
        return "env profile written"
    }

    private var litellmOk: Bool {
        server.litellmPath != nil && server.litellmVersion != nil && server.litellmConfigWritten
    }

    private var litellmDetail: String {
        if server.bridgeRunning { return "running on 127.0.0.1:\(server.bridgePort)" }
        if server.litellmPath == nil { return "not installed — click Install" }
        if server.litellmVersion == nil { return "installed but missing proxy extras — see below" }
        if !server.litellmConfigWritten { return "installed — no bridge config yet" }
        if server.litellmConfigPortMismatch { return "config points at a different MLX port — update it" }
        return server.litellmVersion ?? server.litellmPath ?? ""
    }

    private var configSymbol: String {
        switch server.openCodeConfigStatus {
        case .configured: return "checkmark.circle.fill"
        case .checking: return "hourglass"
        case .notConfigured, .portMismatch: return "exclamationmark.triangle.fill"
        }
    }

    private var configColor: Color {
        switch server.openCodeConfigStatus {
        case .configured: return .green
        case .checking: return .gray
        case .notConfigured, .portMismatch: return .orange
        }
    }

    private var configDetail: String {
        switch server.openCodeConfigStatus {
        case .checking: return "checking…"
        case .notConfigured: return "no config yet — set it up automatically or manually"
        case .portMismatch(let foundPort): return "points at port \(foundPort), not \(server.port)"
        case .configured: return "configured for port \(server.port)"
        }
    }

    /// Show the auto "Set up"/"Update" button only when the config is missing or
    /// stale. Once it's correctly configured we hide it, so a manual setup can't
    /// be overwritten by an accidental click.
    private var showsAutoSetup: Bool {
        switch server.openCodeConfigStatus {
        case .notConfigured, .portMismatch: return true
        case .checking, .configured: return false
        }
    }

    private var configButtonTitle: String {
        if case .portMismatch = server.openCodeConfigStatus { return "Update" }
        return "Set up"
    }

    private var manualConfigView: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Write this to \(server.openCodeConfigPath())")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            ScrollView {
                Text(server.openCodeConfigText)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(height: 170)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .windowBackgroundColor)))
            HStack(spacing: 8) {
                Button("Copy config") { copy(server.openCodeConfigText) }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Button("Verify") { server.checkOpenCodeConfig() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
    }

    private var modelSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Backend").font(.subheadline).foregroundStyle(.secondary)
            Picker("Backend", selection: Binding(
                get: { server.backend },
                set: { server.switchBackend(to: $0) }
            )) {
                Text("MLX (default)").tag(Backend.mlx)
                Text("oMLX").tag(Backend.omlx)
                if ServerController.isM5Chip && ServerController.isMacOS26_2OrLater {
                    Text("oMLX (M5 optimized)").tag(Backend.omlxM5)
                }
                Text("Kaggle").tag(Backend.kaggle)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .disabled(!server.canSwitchBackend)

            if server.backend == .kaggle && !server.kaggleRuntimeAvailable {
                Label("Kaggle runtime isn't installed — click Install in the Kaggle section, or run ./kaggle.sh setup.", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !server.omlxRuntimeAvailable {
                Label("oMLX isn't installed — run ./setup.sh --backend omlx, or set its Python path in Advanced.", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let warning = server.omlxMemoryWarning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if let warning = server.omlxQwen4Warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if let warning = server.mlxMemoryWarning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if server.backend == .kaggle {
                kaggleSection
            }

            Divider()

            Text("Model").font(.subheadline).foregroundStyle(.secondary)
            if server.backend == .kaggle {
                Picker("Model", selection: $server.kaggleModel) {
                    ForEach(server.kaggleModels) { model in
                        Text("\(model.displayName) — \(model.params)").tag(model.repoID)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .disabled(!server.canSwitchModel || server.isInstalling)
                .onChange(of: server.kaggleModel) { _, _ in
                    server.writeKaggleConfig()
                    server.refreshKaggleStatus()
                }

                if let entry = server.selectedKaggleEntry {
                    Text("Parameters: \(entry.params) · needs \(Int(entry.minVRAMGB)) GB VRAM / \(entry.minGPUs) GPU(s)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(entry.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    FlowLayout(spacing: 6) {
                        ForEach([entry.tag, "Remote GPU", "\(entry.maxContext / 1000)K ctx"], id: \.self) { tag in
                            Text("#\(tag)")
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                                .foregroundStyle(.tint)
                        }
                    }
                    Link(destination: entry.hfURL) {
                        Label("View on Hugging Face", systemImage: "arrow.up.right.square")
                            .font(.caption)
                    }
                }
            } else {
                Picker("Model", selection: $server.selectedModel) {
                    ForEach(ServerController.availableModels) { model in
                        HStack(spacing: 4) {
                            Text("\(model.displayName) — \(model.params)")
                            if server.isModelDownloaded(model.repoID) {
                                Image(systemName: "arrow.down.circle.fill")
                                    .foregroundStyle(.green)
                                    .font(.caption)
                            }
                        }
                        .tag(model)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .disabled(!server.canSwitchModel || server.isInstalling)
            }

            if server.backend != .kaggle {
                Text("Parameters: \(server.selectedModel.params)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)

                Text(server.selectedModel.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                FlowLayout(spacing: 6) {
                    ForEach(server.selectedModel.highlights, id: \.self) { tag in
                        Text("#\(tag)")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                            .foregroundStyle(.tint)
                    }
                }

                Link(destination: server.selectedModel.hfURL) {
                    Label("View on Hugging Face", systemImage: "arrow.up.right.square")
                        .font(.caption)
                }
            }

            Text("Stop the server before switching models.")
                .font(.caption2)
                .foregroundStyle(.secondary)

            Divider()

            Button {
                confirm(.deleteAllModels)
            } label: {
                Label("Delete all models", systemImage: "trash")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(.red)
            .disabled(server.isInstalling || !server.canSwitchModel)
        }
    }

    /// Kaggle backend section — mirrors the oMLX requirements pattern: status
    /// rows, Install/Connect, quota ring, AUP gate, Verify-on-Kaggle link.
    private var kaggleSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Kaggle (remote GPU)").font(.subheadline).foregroundStyle(.secondary)

            requirementRow(
                ok: server.kaggleRuntimeAvailable,
                showAction: !server.kaggleRuntimeAvailable,
                title: "Kaggle adapter runtime",
                detail: server.kaggleRuntimeAvailable
                    ? "installed — venv + adapter in the shared state dir"
                    : "not installed — isolated venv with the pinned adapter deps",
                buttonTitle: "Install",
                action: { server.installKaggle() }
            )
            if server.isKaggleInstalling || !server.kaggleInstallOutput.isEmpty {
                ScrollView {
                    Text(server.kaggleInstallOutput)
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(height: 90)
            }

            requirementRow(
                ok: server.kaggleStatus?.authConnected ?? false,
                showAction: false,
                title: "Kaggle account",
                detail: kaggleAuthDetail,
                buttonTitle: "Connect",
                action: {}
            )
            HStack(spacing: 8) {
                SecureField("Paste KGAT… token", text: $kaggleTokenInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                Button("Save to Keychain") {
                    let token = kaggleTokenInput
                    kaggleTokenInput = ""
                    DispatchQueue.global(qos: .userInitiated).async {
                        let ok = server.connectKaggle(token: token)
                        DispatchQueue.main.async {
                            kaggleConnectResult = ok ? "Token stored in Keychain." : "Token rejected — paste the full KGAT… token."
                        }
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(kaggleTokenInput.isEmpty)
            }
            HStack(spacing: 8) {
                Button("Browser login") { server.kaggleBrowserLogin() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!server.kaggleRuntimeAvailable)
                Link("Get a token", destination: URL(string: "https://www.kaggle.com/settings/api")!)
                    .font(.caption)
            }
            if !kaggleConnectResult.isEmpty {
                Text(kaggleConnectResult).font(.caption).foregroundStyle(.secondary)
            }

            if let st = server.kaggleStatus {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("GPU this week").font(.callout)
                        Spacer()
                        Text(String(format: "%.1f h / %.0f h", st.usedHours, st.capHours))
                            .font(.callout.monospacedDigit())
                    }
                    ProgressView(value: min(st.percentUsed, 100), total: 100)
                        .tint(st.exhausted ? .red : (st.warnings.isEmpty ? Color.accentColor : .orange))
                    Text(String(format: "~%.1f h left · %.0f%% used", st.remainingHours, st.percentUsed))
                        .font(.caption).foregroundStyle(.secondary)
                    if !st.warnings.isEmpty {
                        Label("Quota warnings crossed: " + st.warnings.map { "\($0)%" }.joined(separator: ", "),
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    if st.exhausted && st.hardStop {
                        Label("Hard stop active — new sessions refused until the rolling window frees up.",
                              systemImage: "nosign")
                            .font(.caption).foregroundStyle(.red)
                    }
                    if let mins = st.lastSessionMinutes {
                        Text(String(format: "Last session %.0f min", mins)).font(.caption).foregroundStyle(.secondary)
                    }
                    if let tok = st.lastRequestTokens {
                        Text("Last request \(tok) completion tokens").font(.caption).foregroundStyle(.secondary)
                    }
                    Link("Verify on Kaggle (authoritative quota)", destination: URL(string: "https://www.kaggle.com/settings")!)
                        .font(.caption)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Session: \(st.sessionState ?? "none")" + (st.sessionModel.map { " · \($0)" } ?? ""))
                        .font(.caption)
                    if let gpus = st.gpuCount {
                        Text("GPUs: \(gpus) · session id \(st.kernelSessionID.map(String.init) ?? "—")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !st.claudeCodeAvailable {
                        Label("Claude Code unavailable on this transport (batch file-poll, no genuine SSE). OpenCode / curl / OpenAI SDK work.",
                              systemImage: "info.circle")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            if !server.kaggleAUPAcknowledged {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Privacy / AUP disclosure — required before first use", systemImage: "hand.raised.fill")
                        .font(.caption.weight(.semibold))
                    Text(ServerController.kaggleAUPDisclosure)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("I Acknowledge") { server.kaggleAUPAcknowledged = true }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.orange.opacity(0.08)))
            } else {
                Text("AUP/privacy disclosure acknowledged.").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private var kaggleAuthDetail: String {
        guard let st = server.kaggleStatus else {
            return server.kaggleRuntimeAvailable ? "checking credentials…" : "install the runtime first"
        }
        if st.authConnected {
            let session = st.sessionState.map { " · session \($0)" } ?? " · no active session"
            return "connected (\(st.authSource ?? "Keychain"))" + session
        }
        return "not connected — paste a KGAT token or use Browser login"
    }

    private var modelSettingsSection: some View {
        DisclosureGroup("Model settings") {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Context window").font(.callout)
                        infoIcon(for: .context)
                        Spacer()
                        TextField("Context", text: $contextText)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 90)
                            .textFieldStyle(.roundedBorder)
                            .focused($contextFocused)
                            .onSubmit { commitContext() }
                            .onChange(of: contextFocused) { _, focused in
                                if !focused { commitContext() }
                            }
                            .disabled(!server.canSwitchModel)
                    }
                    Stepper(value: $server.contextLength,
                            in: ModelDefaults.minContextLength...server.selectedModel.profile.maxContext,
                            step: 4096) {
                        Text(verbatim: "\(server.contextLength) of \(server.selectedModel.profile.maxContext) tokens")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .disabled(!server.canSwitchModel)
                    Text("How much context the agent may send the model (a client-side cap — mlx_lm.server has no server-side limit). Every token grows the KV cache; the default is auto-sized to this Mac's RAM (32768 for a large model on 36 GB). Raise it only if the Mac has RAM to spare.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    if let warning = server.contextWarning {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    if fieldInfo == .context {
                        infoDetail(.context)
                    }
                }

                Toggle(isOn: $server.enableThinking) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Thinking mode")
                        Text(server.thinkingSubtitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                .disabled(!server.canSwitchModel || server.selectedModel.profile.thinking != .toggleable)

                if let warning = server.thinkingWarning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Temperature").font(.callout)
                        infoIcon(for: .temperature)
                        Spacer()
                        Text(String(format: "%.2f", server.temperature))
                            .font(.callout.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $server.temperature, in: 0...2, step: 0.05)
                        .disabled(!server.canSwitchModel)
                    if fieldInfo == .temperature {
                        infoDetail(.temperature)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Top-p").font(.callout)
                        infoIcon(for: .topP)
                        Spacer()
                        Text(String(format: "%.2f", server.topP))
                            .font(.callout.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $server.topP, in: 0...1, step: 0.05)
                        .disabled(!server.canSwitchModel)
                    if fieldInfo == .topP {
                        infoDetail(.topP)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Stepper(value: $server.topK, in: 0...200) {
                        HStack(spacing: 4) {
                            Text(verbatim: "Top-k: \(server.topK)").font(.callout)
                            infoIcon(for: .topK)
                        }
                    }
                    .disabled(!server.canSwitchModel)
                    if fieldInfo == .topK {
                        infoDetail(.topK)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Max tokens").font(.callout)
                        Spacer()
                        TextField("Max tokens", text: $maxTokensText)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 90)
                            .textFieldStyle(.roundedBorder)
                            .focused($maxTokensFocused)
                            .onSubmit { commitMaxTokens() }
                            .onChange(of: maxTokensFocused) { _, focused in
                                if !focused { commitMaxTokens() }
                            }
                            .disabled(!server.canSwitchModel)
                    }
                    Text(verbatim: "Up to \(ModelDefaults.maxOutputTokens) output tokens per response. 8192 is right for coding agents. Claude Code ignores this server cap and sends max_tokens=32000; its profile caps output client-side.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    if let warning = server.maxTokensWarning {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("KV-cache bits").font(.callout)
                        infoIcon(for: .kvBits)
                        Spacer()
                        Picker("KV-cache bits", selection: $server.kvBits) {
                            Text("4-bit (default)").tag(4)
                            Text("8-bit (higher quality)").tag(8)
                            Text("6-bit").tag(6)
                            Text("2-bit (save RAM)").tag(2)
                            Text("Off — full precision").tag(0)
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .fixedSize()
                        .disabled(!server.canSwitchModel || !server.kvBitsSupported || server.allowConcurrentRequests)
                    }
                    Text("Quantizes the key/value cache (--kv-bits) so a large model's KV cache fits in unified memory. 4-bit is the memory-safe default; 8-bit trades RAM for quality; 2-bit saves the most RAM; Off is full precision (16-bit) — only for small models on Macs with RAM to spare. Lower bits also shrink the prompt cache per token.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    if let warning = server.kvBitsWarning {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    if fieldInfo == .kvBits {
                        infoDetail(.kvBits)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Stepper(value: $server.promptCacheBytesGB, in: 1...32) {
                        Text(verbatim: "Prompt cache: \(server.promptCacheBytesGB) GB").font(.callout)
                    }
                    .disabled(!server.canSwitchModel)
                    Text("Cap on cached prompt/KV memory (--prompt-cache-bytes). It must hold your system prompt's KV cache twice. Claude Code's ~85k-token system prompt needs ~6 GB, so the 6 GB default barely caches it — trim MCP servers/skills, or raise this if the Mac has spare RAM. OpenCode's small prompt caches fine at the default.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Stepper(value: $server.promptCacheSequences, in: 1...64) {
                        Text(verbatim: "Prompt cache sequences: \(server.promptCacheSequences)").font(.callout)
                    }
                    .disabled(!server.canSwitchModel)
                    Text("How many distinct prompt/KV sequences the cache keeps (--prompt-cache-size). Bounded by the byte cap above — raising this only helps cache more conversation prefixes if the bytes allow them to fit. Default 10.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Spacer()
                    Button("Reset to defaults") { server.resetModelSettings() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(!server.canSwitchModel)
                }

                Text("Estimated footprint: ~\(Int(server.estimatedServerMemoryGB)) GB (weights + KV cache + prompt cache) on this \(Int(ServerController.physicalRAMGB)) GB Mac.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                Text("Settings apply on the next Start.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 6)
        }
    }

    private var controls: some View {
        Button(action: server.primaryAction) {
            Text(server.primaryLabel)
                .fontWeight(.semibold)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(server.state == .running ? .red : .accentColor)
        .disabled(server.primaryDisabled)
        .help(server.primaryDisabledReason ?? "Start the MLX server and LiteLLM bridge")
    }

    private var advancedSection: some View {
        DisclosureGroup("Advanced") {
            VStack(alignment: .leading, spacing: 10) {
                Text("mlx_lm.server path (blank = auto-detect)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("auto-detect", text: $server.executablePath)
                    .textFieldStyle(.roundedBorder)
                    .font(.callout.monospaced())
                HStack(spacing: 6) {
                    Text("Resolved:").font(.caption2).foregroundStyle(.secondary)
                    Text(server.resolvedExecutable ?? "not found")
                        .font(.caption2.monospaced())
                        .foregroundStyle(server.resolvedExecutable == nil ? .red : .secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                }
                Stepper(value: $server.port, in: 1024...65535) {
                    Text(verbatim: "MLX server port: \(server.port)")
                }
                .disabled(!server.canSwitchModel)

                Stepper(value: $server.bridgePort, in: 1024...65535) {
                    Text(verbatim: "LiteLLM bridge port: \(server.bridgePort)")
                }
                .disabled(!server.canSwitchModel)

                if let conflict = server.portConflictMessage {
                    Label(conflict, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                if server.backend != .mlx {
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("oMLX memory guard").font(.callout)
                        Picker("oMLX memory guard", selection: $server.omlxMemoryGuard) {
                            ForEach(MemoryGuardTier.allCases, id: \.self) { tier in
                                Text(tier.displayName).tag(tier)
                            }
                        }
                        .disabled(!server.canSwitchModel)
                        Text("How much RAM the oMLX server keeps free for macOS and other apps before it refuses to load a model (--memory-guard). Balanced keeps ~8% free; Aggressive keeps ~2% and compresses half of other apps' memory to squeeze in a bigger model; Off disables the guard — risky, it can take the whole machine down. For a \"507 … does not fit\" error, a smaller model is the safest fix.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Divider()

                Toggle(isOn: $server.allowConcurrentRequests) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Allow concurrent requests")
                        Text("Uses full-precision KV cache and lets the server batch requests in parallel. Needs a small model on a machine with plenty of RAM — the app blocks this when it would run out of memory.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                .disabled(!server.canSwitchModel || !server.concurrentRequestsSafe)

                if !server.concurrentRequestsSafe {
                    Label("Concurrent requests is unavailable for \(server.selectedModel.displayName) on this Mac (\(Int(ServerController.physicalRAMGB)) GB RAM) — full-precision KV cache could take the whole machine down. Switch to Qwen3-14B to enable it.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else if server.allowConcurrentRequests {
                    Label("Concurrent requests are ON — a large Claude Code prompt can still run out of memory. Turn this off to restore quantized KV cache (--kv-bits 4) and safe serialization.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            .padding(.top, 6)
        }
    }

    private var logSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Server log").font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Button("Copy") { copyLog() }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .disabled(server.log.isEmpty)
                Button("Download") { downloadLog() }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .disabled(server.log.isEmpty)
                Button("Clear") { server.clearLog() }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(server.log.isEmpty ? "No output yet." : server.log)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(server.log.isEmpty ? Color.gray : Color.white)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                        Color.clear.frame(height: 1).id("log-bottom")
                    }
                }
                .frame(height: 130)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.black))
                .onChange(of: server.log) { _, _ in
                    withAnimation {
                        proxy.scrollTo("log-bottom", anchor: .bottom)
                    }
                }
            }
        }
    }

    private func copyLog() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(server.log, forType: .string)
    }

    private func downloadLog() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "mlx-server.log"
        panel.allowedContentTypes = [UTType(filenameExtension: "log") ?? .plainText]
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            try? server.log.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("⌘Q to quit").font(.caption2).foregroundStyle(.tertiary)
                Spacer()
                Button("Quit MLX Server") {
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Text("v\(appVersion) (\(appBuild))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Button("Check for updates") {
                    server.checkForUpdates()
                }
                .buttonStyle(.borderless)
                .font(.caption2)
                .foregroundStyle(.secondary)
                if server.isCheckingForUpdates {
                    ProgressView().controlSize(.mini)
                }
                Spacer()
            }
        }
    }

    /// The marketing version (CFBundleShortVersionString) and build number
    /// (CFBundleVersion) from the app's Info.plist, shown in the footer so you
    /// can tell which release you're running.
    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    private var appBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    }
}

private extension ServerController.ServerState {
    var title: String {
        switch self {
        case .stopped: return "Stopped"
        case .starting: return "Starting…"
        case .running: return "Running"
        case .stopping: return "Stopping…"
        case .failed(let message): return "Failed — \(message)"
        }
    }

    var color: Color {
        switch self {
        case .stopped: return .gray
        case .starting, .stopping: return .orange
        case .running: return .green
        case .failed: return .red
        }
    }
}

/// Simple left-to-right wrapping layout for the hashtag pills under the model
/// picker. Not a full flow layout — just enough to wrap short tags.
private struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > maxWidth, x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        let width = maxWidth == .infinity ? x : maxWidth
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y),
                          proposal: ProposedViewSize(width: size.width, height: size.height))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
