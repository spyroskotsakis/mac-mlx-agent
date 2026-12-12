import Foundation
import SwiftUI
import AppKit
import UserNotifications
import Darwin

// MARK: - Memory snapshot

/// A live snapshot of memory use at three levels: the whole Mac, the model's
/// server process, and the model's weights. Rendered in the Memory card.
struct MemorySnapshot: Equatable {
    enum Pressure: Equatable { case normal, warning, critical }

    let totalGB: Double
    let availableGB: Double
    let serverFootprintGB: Double?
    let modelWeightGB: Double
    let pressure: Pressure

    var usedGB: Double { totalGB - availableGB }
    /// Server memory beyond the weights — KV cache + prompt cache + activations.
    var serverRuntimeGB: Double? {
        guard let server = serverFootprintGB else { return nil }
        return max(0, server - modelWeightGB)
    }
    /// Everything else on the Mac (macOS + other apps).
    var otherGB: Double? {
        guard let server = serverFootprintGB else { return nil }
        return max(0, usedGB - server)
    }
}

private let RUSAGE_INFO_V3: Int32 = 3

@_silgen_name("proc_pid_rusage")
private func proc_pid_rusage(_ pid: pid_t, _ flavor: Int32, _ buffer: UnsafeMutableRawPointer) -> Int32

/// One selectable model. `repoID` is the HuggingFace `mlx-community/…` id passed
/// to `mlx_lm.server --model`; `displayName` is what the picker shows.
/// Per-model capabilities. `maxContext` is the model's maximum context length
/// (from its config's `max_position_embeddings`); `thinking` classifies how the
/// model handles thinking mode (see `ThinkingMode`).

/// How a model handles thinking mode. This is a first-class per-model capability
/// rather than a raw boolean, because the behaviour genuinely differs: some
/// models take an `enable_thinking` chat-template argument (Qwen3-style, emitting
/// `<think>`/`</think>` markers that mlx-lm splits into a `reasoning` field),
/// some always reason with no off switch, and some have no thinking channel at
/// all.
///
/// Keep the classification in sync with the model's `chat_template.jinja` /
/// `tokenizer_config.json`, and — on the bash side — with `THINKING_MODELS`
/// (`start_server.sh`) and `MODELS_THINK` (`setup.sh`): only `.toggleable`
/// models belong in those lists.
enum ThinkingMode: Hashable {
    /// Chat template accepts `enable_thinking` and mlx-lm extracts the reasoning
    /// cleanly (Qwen3-family, GLM-4.7, Ornith, Frost-Cyber-Mini, …). The app
    /// shows the toggle and passes `--chat-template-args '{"enable_thinking":…}'`.
    case toggleable
    /// No thinking channel — the template has no `enable_thinking` hook
    /// (Mistral, non-thinking Gemma, Llama, Qwen2.5-Coder, …).
    case none
    /// Always reasons with no off switch (DeepSeek-R1, GPT-OSS). The toggle
    /// doesn't apply; mlx-lm still keeps the reasoning in a separate field.
    case alwaysOn

    /// Whether the app passes the `enable_thinking` chat-template argument.
    var passesThinkingFlag: Bool { self == .toggleable }
}

struct ModelProfile: Hashable {
    let maxContext: Int
    /// How the model handles thinking mode — see `ThinkingMode`.
    let thinking: ThinkingMode
    /// Approximate RAM (GiB) the quantized weights occupy once loaded. Used by the
    /// memory-safety guard to decide whether concurrent requests (full-precision
    /// KV cache, no byte cap) can fit alongside the model on this machine.
    let weightGB: Double
    /// True when the model uses mlx_lm's `RotatingKVCache` (Gemma 4, Ministral 3,
    /// Llama 3.2's sliding-window layers). That cache type has no quantized form
    /// yet, so passing `--kv-bits 4` raises "RotatingKVCache Quantization NYI"
    /// on the first request — these models are served with a full-precision KV
    /// cache instead.
    let rotatingKVCache: Bool
    /// True when the model's weights are OptiQ-quantized (mixed 4/8-bit per layer)
    /// and carry an MTP sidecar (`mtp_file` in config). These don't load on stock
    /// `mlx_lm.server` — the `optiq` package registers the architecture + MTP
    /// sidecar, so they must be launched via
    /// `python -c "import optiq; from mlx_lm.server import main; main()"` instead
    /// of the `mlx_lm.server` console script directly.
    let requiresOptiQ: Bool
    /// True for Qwen4 (`model_type: qwen4_moe`) checkpoints. No released mlx-lm
    /// ships that architecture (upstream PR #2140 is still open), so these are
    /// launched via `python -c "…mlx_qwen4.register(); from mlx_lm.server import
    /// main; main()"` — the same registration hand-off as OptiQ, using the
    /// vendored `mlx_qwen4/` package bundled as an app resource. oMLX (≥ 0.8.5)
    /// runs them natively and ignores this flag.
    let requiresQwen4: Bool
    /// True when the repo ships a custom remote-code tokenizer (`auto_map` in
    /// tokenizer_config.json — the Qwen4 oQ-e builds and some third-party
    /// converts). `mlx_lm.server` refuses to load it without `--trust-remote-code`.
    let requiresTrustRemoteCode: Bool

    init(maxContext: Int,
         thinking: ThinkingMode,
         weightGB: Double,
         rotatingKVCache: Bool = false,
         requiresOptiQ: Bool = false,
         requiresQwen4: Bool = false,
         requiresTrustRemoteCode: Bool = false) {
        self.maxContext = maxContext
        self.thinking = thinking
        self.weightGB = weightGB
        self.rotatingKVCache = rotatingKVCache
        self.requiresOptiQ = requiresOptiQ
        self.requiresQwen4 = requiresQwen4
        self.requiresTrustRemoteCode = requiresTrustRemoteCode
    }
}

/// One selectable model. `repoID` is the HuggingFace `mlx-community/…` id passed
/// to `mlx_lm.server --model`; `displayName` is what the picker shows. `summary`
/// and `highlights` are the one-line description and hashtag-style tags shown
/// under the picker once a model is selected.
struct ModelOption: Identifiable, Hashable {
    let repoID: String
    let displayName: String
    let profile: ModelProfile
    /// Total parameters, with active-per-token for MoE models — e.g. "35B (3B active)",
    /// "27B", or "4.5B effective". Shown in the picker and under the selected model.
    let params: String
    /// What the model is and what it's good for (one short sentence).
    let summary: String
    /// Short hashtag-style highlights (rendered with a leading `#`).
    let highlights: [String]
    var id: String { repoID }
    /// Link to the model's Hugging Face page.
    var hfURL: URL { URL(string: "https://huggingface.co/\(repoID)")! }
}

/// Defaults for the model settings exposed in the app. These are the values
/// `start_server.sh` shipped with; "Reset to defaults" restores them.
/// Which inference backend runs the server. MLX is the default; oMLX is an
/// opt-in second runtime (own port 8000, own API key). `omlxM5` is the M5
/// Neural-Accelerator-optimized launch profile of oMLX.
enum Backend: String, CaseIterable {
    case mlx
    case omlx
    case omlxM5
    case kaggle

    var displayName: String {
        switch self {
        case .mlx: return "MLX (default)"
        case .omlx: return "oMLX"
        case .omlxM5: return "oMLX (M5 optimized)"
        case .kaggle: return "Kaggle (remote GPU)"
        }
    }

    /// The port this backend's server listens on.
    var serverPort: Int {
        switch self {
        case .mlx: return 8080
        case .omlx, .omlxM5: return 8000
        case .kaggle: return 8001
        }
    }

    /// Whether client configs must carry an API key for this backend. The
    /// Kaggle adapter authenticates to Kaggle itself from the Keychain; local
    /// client configs stay key-less like MLX.
    var requiresAPIKey: Bool { self == .omlx || self == .omlxM5 }

    /// Local backends run inference on this Mac (unified-memory guards apply).
    /// Kaggle runs remotely — the adapter does its own VRAM/quota preflight.
    var isLocal: Bool { self != .kaggle }
}

/// oMLX memory-guard tier, passed as `--memory-guard`. It decides how much RAM the
/// oMLX server keeps free for macOS and other apps before refusing to load a model.
/// `balanced` is oMLX's own default and what the app has always used. `aggressive`
/// squeezes in a bigger model by compressing more of other apps' memory (at the cost
/// of a sluggish machine); `off` disables the guard entirely — a model that doesn't
/// fit can then take the whole machine down, which is exactly what the guard exists
/// to prevent.
enum MemoryGuardTier: String, CaseIterable {
    case off, safe, balanced, aggressive

    var displayName: String {
        switch self {
        case .off: return "Off (no guard)"
        case .safe: return "Safe (keeps ~20% free)"
        case .balanced: return "Balanced (keeps ~8% free)"
        case .aggressive: return "Aggressive (keeps ~2% free)"
        }
    }
}

enum ModelDefaults {
    static let enableThinking = false
    /// Default oMLX memory-guard tier (oMLX's own default — keeps ~8% of RAM free).
    static let omlxMemoryGuard: MemoryGuardTier = .balanced
    static let temperature = 0.2
    static let topP = 0.8
    static let topK = 20
    static let maxTokens = 8192
    /// Hard cap for the output-tokens setting; Qwen3-family models generate at
    /// most this many tokens in a single response (same for every model, so it
    /// lives here rather than in each model's profile).
    static let maxOutputTokens = 32768
    /// Default KV-cache quantization bits, passed as `--kv-bits`. 4 is the
    /// memory-safe default that keeps the 35B model inside Metal memory alongside
    /// its KV cache. Raise to 8 for higher quality (~2× the KV memory), lower to
    /// 2 to save RAM, or set 0 to run a full-precision (16-bit) KV cache — the
    /// most memory-hungry option, reserved for small models on Macs with RAM to
    /// spare.
    static let kvBits = 4
    /// Default prompt-cache cap in GB, passed as `--prompt-cache-bytes`. The cache
    /// must hold the system prompt's quantized KV cache TWICE (the stored entry
    /// plus the in-flight copy), so size this to ~2× your largest system prompt.
    /// Claude Code's ~85k-token system prompt quantizes to ~6 GB, which fills a
    /// 6 GB cache and defeats caching — trim MCP servers/skills (or raise this) to
    /// make caching effective. OpenCode's far smaller prompt caches comfortably.
    static let promptCacheBytesGB = 6
    /// Default number of distinct prompt/KV sequences the cache retains, passed as
    /// `--prompt-cache-size`. 10 matches mlx-lm's own default and is plenty under
    /// the byte cap above; raise it (with more bytes) to cache more conversation
    /// prefixes at once.
    static let promptCacheSequences = 10
    /// Default context window (tokens) the agent may send the model. 32768 keeps
    /// the KV cache small enough to coexist with a large model on 36 GB of unified
    /// memory. `mlx_lm.server` has no server-side context cap, so this client-side
    /// cap is the only lever that bounds the KV cache; raise it only on a Mac with
    /// RAM to spare.
    static let contextLength = 32768
    /// Smallest context window the UI will set.
    static let minContextLength = 4096
}

/// One missing prerequisite in the startup guide, with a one-line fix hint.
/// `optional` marks the Claude Code / LiteLLM items that only the optional
/// Claude Code path needs (OpenCode alone is enough to start).
struct SetupStep: Identifiable {
    let id = UUID()
    let title: String
    let hint: String
    let optional: Bool
}

/// Owns the `mlx_lm.server` subprocess: starts/stops it, streams its output into
/// a log, and reports readiness by polling the server's own `/v1/models` endpoint.
final class ServerController: ObservableObject {

    enum ServerState: Equatable {
        case stopped
        case starting
        case running
        case stopping
        case failed(String)

        var isRunning: Bool {
            if case .running = self { return true }
            return false
        }

        var isTransitioning: Bool {
            if case .starting = self { return true }
            if case .stopping = self { return true }
            return false
        }
    }

    enum OpenCodeConfigStatus: Equatable {
        case checking
        case notConfigured
        case portMismatch(foundPort: Int)
        case configured
    }

    /// Single shared instance used by both the SwiftUI app and the AppDelegate
    /// (which needs to stop the server before the app exits).
    static let shared = ServerController()

    /// Models offered by the picker. Add more entries here as you download them
    /// (the server auto-downloads on first launch if they aren't cached). The
    /// first entry is the default selection.
    static let availableModels: [ModelOption] = [
        ModelOption(repoID: "mlx-community/Qwen3.5-35B-A3B-4bit",
                    displayName: "Qwen3.5-35B-A3B (4-bit)",
                    profile: ModelProfile(maxContext: 262_144, thinking: .toggleable, weightGB: 18),
                    params: "35B (3B active)",
                    summary: "Flagship Qwen MoE (35B total, 3B active) — the strongest agentic coding and reasoning here.",
                    highlights: ["Agent", "MoE 3B active", "262K ctx"]),
        ModelOption(repoID: "mlx-community/Qwen3.6-35B-A3B-4bit",
                    displayName: "Qwen3.6-35B-A3B (4-bit)",
                    profile: ModelProfile(maxContext: 262_144, thinking: .toggleable, weightGB: 18),
                    params: "35B (3B active)",
                    summary: "Newest Qwen MoE (35B total, 3B active) — refined reasoning and tool use for long agent sessions.",
                    highlights: ["Agent", "MoE 3B active", "262K ctx"]),
        ModelOption(repoID: "ornith-ai/Ornith-1.5-35B-A3B-MLX-4bit",
                    displayName: "Ornith-1.5-35B-A3B (MLX 4-bit)",
                    profile: ModelProfile(maxContext: 262_144, thinking: .toggleable, weightGB: 19.51),
                    params: "35B (3B active)",
                    summary: "Ornith's 35B-A3B self-improving coding MoE (Qwen3.5-based) — strong coding and agentic scores.",
                    highlights: ["Code", "MoE 3B active", "262K ctx"]),
        ModelOption(repoID: "mlx-community/Qwen3.8-27B-4bit",
                    displayName: "Qwen3.8-27B (4-bit)",
                    profile: ModelProfile(maxContext: 262_144, thinking: .toggleable, weightGB: 14),
                    params: "27B",
                    summary: "Dense 27B — consistent coding and multi-turn agent work.",
                    highlights: ["Agent", "Dense 27B", "262K ctx"]),
        ModelOption(repoID: "mlx-community/Qwen3-14B-4bit",
                    displayName: "Qwen3-14B (4-bit)",
                    profile: ModelProfile(maxContext: 40_960, thinking: .toggleable, weightGB: 7),
                    params: "14B",
                    summary: "Balanced 14B — fast tool calling and solid reasoning; the memory-safe default for most Macs.",
                    highlights: ["Agent", "Fast", "40K ctx"]),
        ModelOption(repoID: "mlx-community/Qwen3.5-9B-4bit",
                    displayName: "Qwen3.5-9B (4-bit)",
                    profile: ModelProfile(maxContext: 262_144, thinking: .toggleable, weightGB: 6),
                    params: "9B",
                    summary: "Compact 9B with huge context — quick daily coding and chat that still fits smaller-RAM Macs.",
                    highlights: ["Agent", "Compact", "262K ctx"]),
        ModelOption(repoID: "mlx-community/Qwen2.5-Coder-7B-Instruct-4bit",
                    displayName: "Qwen2.5-Coder-7B-Instruct (4-bit)",
                    profile: ModelProfile(maxContext: 32_768, thinking: .none, weightGB: 4.28),
                    params: "7B",
                    summary: "Dedicated code model — strong at snippets, edits, and refactors; no thinking mode, no agent tool calling.",
                    highlights: ["Code", "Fast", "No thinking", "32K ctx"]),
        ModelOption(repoID: "mlx-community/Qwen3.5-4B-4bit",
                    displayName: "Qwen3.5-4B (4-bit)",
                    profile: ModelProfile(maxContext: 262_144, thinking: .toggleable, weightGB: 3.03),
                    params: "4B",
                    summary: "Tiny 4B — snappy replies and full 262K context for light tasks.",
                    highlights: ["Agent", "Tiny", "262K ctx"]),
        ModelOption(repoID: "mlx-community/Qwen3.5-2B-4bit",
                    displayName: "Qwen3.5-2B (4-bit)",
                    profile: ModelProfile(maxContext: 262_144, thinking: .toggleable, weightGB: 1.72),
                    params: "2B",
                    summary: "Smallest Qwen — near-instant on any Mac; fine for quick Q&A.",
                    highlights: ["Agent", "Smallest", "262K ctx"]),
        ModelOption(repoID: "RolanDorisTech/Qwen3.8-4B-Distill-MLX-4bit",
                    displayName: "Qwen3.8-4B Distill (4-bit)",
                    profile: ModelProfile(maxContext: 262_144, thinking: .toggleable, weightGB: 2.49),
                    params: "4B",
                    summary: "Community Qwen3.8-4B distill (oQe 4-bit) — compact reasoning/chat; agent tool calling not validated.",
                    highlights: ["Chat", "Distill", "262K ctx"]),
        ModelOption(repoID: "RolanDorisTech/Qwen3.8-2B-Distill-MLX-4bit",
                    displayName: "Qwen3.8-2B Distill (4-bit)",
                    profile: ModelProfile(maxContext: 262_144, thinking: .toggleable, weightGB: 1.11),
                    params: "2B",
                    summary: "Community Qwen3.8-2B distill (oQe 4-bit) — tiny reasoning/chat; agent tool calling not validated.",
                    highlights: ["Chat", "Distill", "Tiny", "262K ctx"]),
        // --- Qwen4 (qwen4_moe) — needs the vendored mlx_qwen4 registration on the
        // MLX backend (no released mlx-lm ships it yet); oMLX ≥ 0.8.5 runs it
        // natively. All are 35B MoE (3B active) + 20B n-gram embedding, native 1M
        // context, toggleable thinking (defaults ON — the app passes
        // enable_thinking=false). The oQ-e/affine8 builds ship a remote-code
        // tokenizer and additionally need --trust-remote-code.
        ModelOption(repoID: "mlx-community/Qwen4-35B-A3B-4bit",
                    displayName: "Qwen4-35B-A3B (4-bit)",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 32.15, requiresQwen4: true),
                    params: "35B (3B active)",
                    summary: "Qwen4 flagship MoE (35B total, 3B active + 20B n-gram) — long-horizon agentic coding and reasoning with native 1M context.",
                    highlights: ["Agent", "MoE 3B active", "1M ctx"]),
        ModelOption(repoID: "mlx-community/Qwen4-35B-A3B-4bit-text",
                    displayName: "Qwen4-35B-A3B (4-bit, text-only)",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 31.26, requiresQwen4: true),
                    params: "35B (3B active)",
                    summary: "Text-only Qwen4 conversion (vision weights stripped) — the same agentic flagship, slightly smaller on disk and in RAM.",
                    highlights: ["Agent", "Text-only", "MoE 3B active", "1M ctx"]),
        ModelOption(repoID: "mlx-community/Qwen4-35B-A3B-8bit",
                    displayName: "Qwen4-35B-A3B (8-bit)",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 59.88, requiresQwen4: true),
                    params: "35B (3B active)",
                    summary: "Qwen4 flagship MoE in 8-bit — the highest-quality standard quant; needs a large-RAM Mac (~60 GB weights).",
                    highlights: ["Agent", "8-bit", "MoE 3B active", "1M ctx"]),
        ModelOption(repoID: "mlx-community/Qwen4-35B-A3B-6bit",
                    displayName: "Qwen4-35B-A3B (6-bit)",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 46.03, requiresQwen4: true),
                    params: "35B (3B active)",
                    summary: "Qwen4 flagship MoE in 6-bit — quality/RAM middle ground between the 4-bit and 8-bit builds.",
                    highlights: ["Agent", "6-bit", "MoE 3B active", "1M ctx"]),
        ModelOption(repoID: "mlx-community/Qwen4-35B-A3B-6bit-text",
                    displayName: "Qwen4-35B-A3B (6-bit, text-only)",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 45.14, requiresQwen4: true),
                    params: "35B (3B active)",
                    summary: "Text-only Qwen4 in 6-bit (vision weights stripped) — quality/RAM middle ground.",
                    highlights: ["Agent", "Text-only", "6-bit", "1M ctx"]),
        ModelOption(repoID: "mlx-community/Qwen4-35B-A3B-3bit",
                    displayName: "Qwen4-35B-A3B (3-bit)",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 25.22, requiresQwen4: true),
                    params: "35B (3B active)",
                    summary: "Qwen4 flagship MoE in 3-bit — the smallest standard quant; fits more Macs at some quality cost.",
                    highlights: ["Agent", "3-bit", "MoE 3B active", "1M ctx"]),
        ModelOption(repoID: "mlx-community/Qwen4-35B-A3B-3bit-text",
                    displayName: "Qwen4-35B-A3B (3-bit, text-only)",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 24.32, requiresQwen4: true),
                    params: "35B (3B active)",
                    summary: "Text-only Qwen4 in 3-bit — the smallest Qwen4 build; fits more Macs at some quality cost.",
                    highlights: ["Agent", "Text-only", "3-bit", "1M ctx"]),
        ModelOption(repoID: "mlx-community/Qwen4-35B-A3B-oQ4e-mtp",
                    displayName: "Qwen4-35B-A3B oQ4e MTP",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 35.22, requiresQwen4: true, requiresTrustRemoteCode: true),
                    params: "35B (3B active)",
                    summary: "oMLX oQ4e mixed-precision Qwen4 with MTP head — the flagship oMLX build; needs --trust-remote-code (custom tokenizer).",
                    highlights: ["Agent", "oQ4e", "MTP", "1M ctx"]),
        ModelOption(repoID: "mlx-community/Qwen4-35B-A3B-oQ6e-mtp",
                    displayName: "Qwen4-35B-A3B oQ6e MTP",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 48.72, requiresQwen4: true, requiresTrustRemoteCode: true),
                    params: "35B (3B active)",
                    summary: "oMLX oQ6e mixed-precision Qwen4 with MTP head — higher quality than oQ4e; needs --trust-remote-code.",
                    highlights: ["Agent", "oQ6e", "MTP", "1M ctx"]),
        ModelOption(repoID: "mlx-community/Qwen4-35B-A3B-oQ8e-mtp",
                    displayName: "Qwen4-35B-A3B oQ8e MTP",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 62.05, requiresQwen4: true, requiresTrustRemoteCode: true),
                    params: "35B (3B active)",
                    summary: "oMLX oQ8e mixed-precision Qwen4 with MTP head — near-8-bit quality; needs --trust-remote-code.",
                    highlights: ["Agent", "oQ8e", "MTP", "1M ctx"]),
        ModelOption(repoID: "mlx-community/Qwen4-35B-A3B-oQ3e-mtp",
                    displayName: "Qwen4-35B-A3B oQ3e MTP",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 30.86, requiresQwen4: true, requiresTrustRemoteCode: true),
                    params: "35B (3B active)",
                    summary: "oMLX oQ3e mixed-precision Qwen4 with MTP head — compact oQ build; needs --trust-remote-code.",
                    highlights: ["Agent", "oQ3e", "MTP", "1M ctx"]),
        ModelOption(repoID: "mlx-community/Qwen4-35B-A3B-oQ5e-mtp",
                    displayName: "Qwen4-35B-A3B oQ5e MTP",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 41.86, requiresQwen4: true, requiresTrustRemoteCode: true),
                    params: "35B (3B active)",
                    summary: "oMLX oQ5e mixed-precision Qwen4 with MTP head — mid-tier oQ build; needs --trust-remote-code.",
                    highlights: ["Agent", "oQ5e", "MTP", "1M ctx"]),
        ModelOption(repoID: "mlx-community/Qwen4-35B-A3B-oQ2.5e-mtp",
                    displayName: "Qwen4-35B-A3B oQ2.5e MTP",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 27.83, requiresQwen4: true),
                    params: "35B (3B active)",
                    summary: "oMLX oQ2.5e mixed-precision Qwen4 with MTP head — the smallest oQ build, with the plain (no remote code) tokenizer.",
                    highlights: ["Agent", "oQ2.5e", "MTP", "1M ctx"]),
        ModelOption(repoID: "mlx-community/Qwen4-35B-A3B-oQ4h",
                    displayName: "Qwen4-35B-A3B oQ4h",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 34.67, requiresQwen4: true),
                    params: "35B (3B active)",
                    summary: "oMLX oQ4h Qwen4 — 8-bit hyper-connection projections for the fused kernel; plain tokenizer, no MTP head.",
                    highlights: ["Agent", "oQ4h", "1M ctx"]),
        ModelOption(repoID: "mlx-community/Qwen4-35B-A3B-oQ4h-mtp",
                    displayName: "Qwen4-35B-A3B oQ4h MTP",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 35.18, requiresQwen4: true),
                    params: "35B (3B active)",
                    summary: "oMLX oQ4h Qwen4 with MTP head — 8-bit hyper-connection projections for the fused kernel; plain tokenizer.",
                    highlights: ["Agent", "oQ4h", "MTP", "1M ctx"]),
        ModelOption(repoID: "mlx-community/Qwen4-35B-A3B-oQ8h",
                    displayName: "Qwen4-35B-A3B oQ8h",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 60.14, requiresQwen4: true),
                    params: "35B (3B active)",
                    summary: "oMLX oQ8h Qwen4 — high-quality oQ build with 8-bit hyper-connection projections; plain tokenizer.",
                    highlights: ["Agent", "oQ8h", "1M ctx"]),
        ModelOption(repoID: "mlx-community/Qwen4-35B-A3B-oQ8h-mtp",
                    displayName: "Qwen4-35B-A3B oQ8h MTP",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 61.05, requiresQwen4: true),
                    params: "35B (3B active)",
                    summary: "oMLX oQ8h Qwen4 with MTP head — high-quality oQ build; plain tokenizer.",
                    highlights: ["Agent", "oQ8h", "MTP", "1M ctx"]),
        ModelOption(repoID: "mlx-community/Qwen4-35B-A3B-affine8-mtp",
                    displayName: "Qwen4-35B-A3B affine8 MTP",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 60.8, requiresQwen4: true, requiresTrustRemoteCode: true),
                    params: "35B (3B active)",
                    summary: "Uniform affine 8-bit Qwen4 with MTP head (full text + vision + MTP payload) — needs --trust-remote-code.",
                    highlights: ["Agent", "Affine 8-bit", "MTP", "1M ctx"]),
        ModelOption(repoID: "mlx-community/Devstral-Small-2-24B-Instruct-2512-4bit",
                    displayName: "Devstral Small 2 24B Instruct (4-bit)",
                    profile: ModelProfile(maxContext: 393_216, thinking: .none, weightGB: 15.10),
                    params: "24B",
                    summary: "Mistral's 24B coding specialist — strong instruction following; agent tool calling not validated in this app.",
                    highlights: ["Code", "393K ctx"]),
        ModelOption(repoID: "mlx-community/gemma-4-12B-it-qat-4bit",
                    displayName: "Gemma 4 12B IT QAT (4-bit)",
                    profile: ModelProfile(maxContext: 262_144, thinking: .none, weightGB: 10.99, rotatingKVCache: true),
                    params: "12B",
                    summary: "Google's 12B with quantized-aware training — capable multilingual general assistant with long context.",
                    highlights: ["Chat", "QAT", "262K ctx"]),
        ModelOption(repoID: "mlx-community/Ministral-3-8B-Instruct-2512-4bit",
                    displayName: "Ministral 3 8B Instruct (4-bit)",
                    profile: ModelProfile(maxContext: 262_144, thinking: .none, weightGB: 5.60, rotatingKVCache: true),
                    params: "8B",
                    summary: "Mistral 8B built for edge/on-device — efficient multilingual chat and light coding.",
                    highlights: ["Chat", "Efficient", "262K ctx"]),
        ModelOption(repoID: "mlx-community/gemma-4-e4b-it-4bit",
                    displayName: "Gemma 4 E4B Instruct (4-bit)",
                    profile: ModelProfile(maxContext: 131_072, thinking: .none, weightGB: 5.15, rotatingKVCache: true),
                    params: "4.5B effective",
                    summary: "Google's efficient 4B-class assistant — long context at low memory cost.",
                    highlights: ["Chat", "Efficient", "131K ctx"]),
        ModelOption(repoID: "mlx-community/gemma-4-e2b-it-4bit",
                    displayName: "Gemma 4 E2B Instruct (4-bit)",
                    profile: ModelProfile(maxContext: 131_072, thinking: .none, weightGB: 3.55, rotatingKVCache: true),
                    params: "2.3B effective",
                    summary: "Google's smallest Gemma 4 — fast general chat.",
                    highlights: ["Chat", "Small", "131K ctx"]),
        ModelOption(repoID: "mlx-community/Ministral-3-3B-Instruct-2512-4bit",
                    displayName: "Ministral 3 3B Instruct (4-bit)",
                    profile: ModelProfile(maxContext: 262_144, thinking: .none, weightGB: 2.75, rotatingKVCache: true),
                    params: "3B",
                    summary: "Mistral 3B for edge devices — tiny multilingual assistant.",
                    highlights: ["Chat", "Tiny", "262K ctx"]),
        ModelOption(repoID: "mlx-community/Llama-3.2-3B-Instruct-4bit",
                    displayName: "Llama 3.2 3B Instruct (4-bit)",
                    profile: ModelProfile(maxContext: 131_072, thinking: .none, weightGB: 1.81, rotatingKVCache: true),
                    params: "3B",
                    summary: "Meta's on-device 3B — small, fast, multilingual general assistant.",
                    highlights: ["Chat", "Multilingual", "131K ctx"]),
        ModelOption(repoID: "mlx-community/Qwen3-Coder-Next-4bit",
                    displayName: "Qwen3-Coder-Next (4-bit)",
                    profile: ModelProfile(maxContext: 262_144, thinking: .none, weightGB: 44.84),
                    params: "80B (3B active)",
                    summary: "Qwen's next-gen coding MoE (512 experts, 10 active) — very large; agent tool calling isn't validated in this app.",
                    highlights: ["Code", "MoE 10 active", "262K ctx"]),
        ModelOption(repoID: "mlx-community/Qwen3-Coder-30B-A3B-Instruct-4bit",
                    displayName: "Qwen3-Coder-30B-A3B-Instruct (4-bit)",
                    profile: ModelProfile(maxContext: 262_144, thinking: .none, weightGB: 17.18),
                    params: "30B (3B active)",
                    summary: "Qwen's 30B-A3B coder MoE — strong coding, but it drops the <tool_call> wrapper this app's parser needs.",
                    highlights: ["Code", "MoE 3B active", "262K ctx"]),
        ModelOption(repoID: "mlx-community/DeepSeek-R1-Distill-Qwen-32B-4bit",
                    displayName: "DeepSeek-R1-Distill-Qwen-32B (4-bit)",
                    profile: ModelProfile(maxContext: 131_072, thinking: .alwaysOn, weightGB: 18.43),
                    params: "32B",
                    summary: "DeepSeek-R1 reasoning distilled into Qwen 32B — strong reasoning; agent tool calling isn't validated in this app.",
                    highlights: ["Reasoning", "Dense 32B", "131K ctx"]),
        ModelOption(repoID: "mlx-community/gpt-oss-120b-MXFP4-Q8",
                    displayName: "GPT-OSS 120B (MXFP4-Q8)",
                    profile: ModelProfile(maxContext: 131_072, thinking: .alwaysOn, weightGB: 63.39, rotatingKVCache: true),
                    params: "117B (5.1B active)",
                    summary: "OpenAI's largest open MoE (120B, 4 active) in mixed MXFP4/Q8 — a thinking model (analysis/final channels).",
                    highlights: ["Chat", "MoE 120B", "MXFP4/Q8", "131K ctx"]),
        ModelOption(repoID: "mlx-community/gpt-oss-20b-MXFP4-Q8",
                    displayName: "GPT-OSS 20B (MXFP4-Q8)",
                    profile: ModelProfile(maxContext: 131_072, thinking: .alwaysOn, weightGB: 12.08, rotatingKVCache: true),
                    params: "21B (3.6B active)",
                    summary: "OpenAI's open 20B MoE (4 active) in mixed MXFP4/Q8 — a thinking model (analysis/final channels).",
                    highlights: ["Chat", "MoE 21B", "MXFP4/Q8", "131K ctx"]),
        ModelOption(repoID: "mlx-community/gemma-4-26B-A4B-it-qat-4bit",
                    displayName: "Gemma 4 26B A4B IT QAT (4-bit)",
                    profile: ModelProfile(maxContext: 262_144, thinking: .none, weightGB: 15.61, rotatingKVCache: true),
                    params: "26B (4B active)",
                    summary: "Google's 26B-A4B MoE with quantization-aware training (QAT) — the higher-quality 4-bit build, strong multilingual assistant with long context.",
                    highlights: ["Chat", "QAT", "MoE 4B active", "262K ctx"]),
        ModelOption(repoID: "mlx-community/gemma-4-26b-a4b-it-4bit",
                    displayName: "Gemma 4 26B A4B IT (4-bit)",
                    profile: ModelProfile(maxContext: 262_144, thinking: .none, weightGB: 15.34, rotatingKVCache: true),
                    params: "26B (4B active)",
                    summary: "Google's 26B-A4B MoE in standard 4-bit (post-training quant, no QAT) — the same multilingual assistant, slightly smaller than the QAT build with a small quality tradeoff.",
                    highlights: ["Chat", "PTQ", "MoE 4B active", "262K ctx"]),
        ModelOption(repoID: "mlx-community/GLM-4.7-Flash-4bit",
                    displayName: "GLM-4.7-Flash (4-bit)",
                    profile: ModelProfile(maxContext: 202_752, thinking: .toggleable, weightGB: 16.85),
                    params: "30B (3B active)",
                    summary: "Zhipu's GLM-4.7-Flash MoE — fast general assistant with large context.",
                    highlights: ["Chat", "MoE", "202K ctx"]),
        ModelOption(repoID: "mlx-community/LFM2-24B-A2B-4bit",
                    displayName: "LFM2 24B A2B (4-bit)",
                    profile: ModelProfile(maxContext: 128_000, thinking: .none, weightGB: 12.49),
                    params: "24B (2B active)",
                    summary: "Liquid AI's 24B-A2B MoE — efficient; agent integration isn't validated.",
                    highlights: ["Chat", "MoE 2B active", "128K ctx"]),
        ModelOption(repoID: "mlx-community/LFM2.5-1.2B-Instruct-4bit",
                    displayName: "LFM2.5 1.2B Instruct (4-bit)",
                    profile: ModelProfile(maxContext: 128_000, thinking: .none, weightGB: 0.66),
                    params: "1.2B",
                    summary: "Liquid AI's tiny 1.2B — near-instant; agent integration isn't validated.",
                    highlights: ["Chat", "Tiny", "128K ctx"]),
        ModelOption(repoID: "mlx-community/Apertus-8B-Instruct-2509-bf16",
                    displayName: "Apertus 8B Instruct (BF16)",
                    profile: ModelProfile(maxContext: 65_536, thinking: .toggleable, weightGB: 16.11),
                    params: "8B",
                    summary: "Swiss AI Apertus 8B Instruct — general assistant with tool calling and thinking, in BF16.",
                    highlights: ["Chat", "BF16", "64K ctx"]),
        // --- Security / pentesting (8-bit) ---
        ModelOption(repoID: "tthoman79/WhiteRabbitNeo-V3-7B-mlx-8bit",
                    displayName: "WhiteRabbitNeo V3 7B (8-bit)",
                    profile: ModelProfile(maxContext: 32_768, thinking: .none, weightGB: 7.62),
                    params: "7B",
                    summary: "Security-focused Qwen2.5-Coder fine-tune for code review, vulnerability discussion, and DevSecOps.",
                    highlights: ["Pentesting", "DevSecOps", "32K ctx"]),
        ModelOption(repoID: "tthoman79/Foundation-Sec-8B-Reasoning-mlx-8bit",
                    displayName: "Foundation-Sec 8B Reasoning (8-bit)",
                    profile: ModelProfile(maxContext: 131_072, thinking: .none, weightGB: 8.03),
                    params: "8B",
                    summary: "Security reasoning model for findings analysis, vulnerability prioritization, and threat modeling.",
                    highlights: ["Pentesting", "Threat modeling", "128K ctx"]),
        ModelOption(repoID: "ahmedandaloes/CyberStrike-OffSec-35B-MLX-6bit",
                    displayName: "CyberStrike-OffSec 35B (6-bit)",
                    profile: ModelProfile(maxContext: 262_144, thinking: .none, weightGB: 28.17),
                    params: "35B (3B active)",
                    summary: "Offensive-security Qwen3.6-35B-A3B MoE (red-team, pen-testing, CTF) in 6-bit.",
                    highlights: ["Pentesting", "6-bit", "262K ctx"]),
        ModelOption(repoID: "MK4-Research/LOREA-cyber-v5.5",
                    displayName: "LOREA Cyber v5.5 (4-bit)",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 5.04),
                    params: "9B",
                    summary: "Guarded cybersecurity Qwen3.5 (Qwythos 9B) — security analysis, CTFs, reverse engineering.",
                    highlights: ["Pentesting", "4-bit", "1M ctx"]),
        ModelOption(repoID: "sahilchachra/Qwensploit-V2-9B-MXFP4",
                    displayName: "Qwensploit V2 9B (MXFP4)",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 5.67),
                    params: "9B",
                    summary: "Red-team Qwensploit V2 9B (Qwen3.5) in MXFP4 — cybersecurity and red-team work.",
                    highlights: ["Pentesting", "MXFP4", "1M ctx"]),
        ModelOption(repoID: "mlx-community/Apriel-1.5-15b-Thinker-CYBERSEC-MERGED-4bit",
                    displayName: "Apriel 1.5 15B Cybersec (4-bit)",
                    profile: ModelProfile(maxContext: 262_400, thinking: .none, weightGB: 8.12),
                    params: "15B",
                    summary: "Cybersecurity Apriel-1.5-15B (LlaVA) in 4-bit — vision latent, text-only.",
                    highlights: ["Pentesting", "4-bit", "262K ctx"]),
        ModelOption(repoID: "peculiar-ragdoll/Cyber-Tiel-Coder-35B-A3B-MLX-oQ4e",
                    displayName: "Cyber-Tiel Coder 35B-A3B (4-bit)",
                    profile: ModelProfile(maxContext: 262_144, thinking: .toggleable, weightGB: 21.63),
                    params: "35B (3B active)",
                    summary: "Coding + cybersecurity Qwen3.6-35B-A3B MoE (agentic tool-use) in oQe 4-bit.",
                    highlights: ["Pentesting", "Cyber", "262K ctx"]),
        ModelOption(repoID: "Soaperloafidksum/LOREA-cyber-coder-30B-A3B-v5.1",
                    displayName: "LOREA Cyber Coder 30B-A3B (4-bit)",
                    profile: ModelProfile(maxContext: 262_144, thinking: .none, weightGB: 17.18),
                    params: "30B (3B active)",
                    summary: "Qwen3-MoE security + reverse-engineering coder fine-tune in 4-bit — agent tool use.",
                    highlights: ["Pentesting", "4-bit", "262K ctx"]),
        ModelOption(repoID: "sahilchachra/Qwensploit-V2-9B-MXFP8",
                    displayName: "Qwensploit V2 9B (MXFP8)",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 10.15),
                    params: "9B",
                    summary: "Red-team Qwensploit V2 9B (Qwen3.5) in MXFP8 — cybersecurity and red-team work.",
                    highlights: ["Pentesting", "MXFP8", "1M ctx"]),
        ModelOption(repoID: "UraionLabs/Uraion-Cyber-V1.0-MLX-oQ4e",
                    displayName: "Uraion Cyber V1.0 (4-bit)",
                    profile: ModelProfile(maxContext: 262_144, thinking: .toggleable, weightGB: 22.13),
                    params: "35B (3B active)",
                    summary: "Defensive-security Qwen3.5-35B-A3B MoE (agent work) in oQe 4-bit.",
                    highlights: ["Pentesting", "4-bit", "262K ctx"]),
        // --- Reduced-refusal / Uncensored — Experimental ---
        ModelOption(repoID: "mlx-community/glm-4.7-flash-abliterated-8bit",
                    displayName: "GLM-4.7-Flash Abliterated (8-bit)",
                    profile: ModelProfile(maxContext: 202_752, thinking: .toggleable, weightGB: 29.94),
                    params: "30B (3B active)",
                    summary: "Reduced-refusal GLM-4.7-Flash (huihui-ai abliterated) — experimental.",
                    highlights: ["Uncensored", "Abliterated", "Experimental"]),
        ModelOption(repoID: "mlx-community/GLM-4.7-Flash-Derestricted-8bit-gs32",
                    displayName: "GLM-4.7-Flash Derestricted (8-bit)",
                    profile: ModelProfile(maxContext: 202_752, thinking: .toggleable, weightGB: 29.94),
                    params: "30B (3B active)",
                    summary: "Reduced-refusal GLM-4.7-Flash (koute derestricted) — experimental.",
                    highlights: ["Uncensored", "Derestricted", "Experimental"]),
        ModelOption(repoID: "Foresee/Qwen3.8-9B-heretic-uncensored-5bit-MLX",
                    displayName: "Qwen3.8-9B Heretic Uncensored (5-bit)",
                    profile: ModelProfile(maxContext: 262_144, thinking: .toggleable, weightGB: 6.9),
                    params: "9B",
                    summary: "Reduced-refusal Qwen3.8-9B (Heretic Uncensored) in 5-bit — experimental.",
                    highlights: ["Uncensored", "5-bit", "262K ctx"]),
        ModelOption(repoID: "avan-ag/Qwen3.5-4B-Uncensored-MLX-4bit",
                    displayName: "Qwen3.5-4B Uncensored (4-bit)",
                    profile: ModelProfile(maxContext: 262_144, thinking: .toggleable, weightGB: 2.37),
                    params: "4B",
                    summary: "Reduced-refusal Qwen3.5-4B (Heretic-based Uncensored) — experimental.",
                    highlights: ["Uncensored", "Tiny", "262K ctx"]),
        ModelOption(repoID: "froggeric/Qwen3.6-35B-A3B-Uncensored-Heretic-MLX-4bit",
                    displayName: "Qwen3.6-35B-A3B Heretic Uncensored (4-bit)",
                    profile: ModelProfile(maxContext: 262_144, thinking: .toggleable, weightGB: 20.40),
                    params: "35B (3B active)",
                    summary: "Reduced-refusal Qwen3.6-35B-A3B (Heretic Uncensored) in 4-bit — experimental.",
                    highlights: ["Uncensored", "MoE 3B active", "262K ctx"]),
        ModelOption(repoID: "FrostWolfAI/Frost-Cyber-Mini-Uncensored-v1.1-MLX-8bit",
                    displayName: "Frost-Cyber-Mini Uncensored (8-bit)",
                    profile: ModelProfile(maxContext: 131_072, thinking: .toggleable, weightGB: 4.37, rotatingKVCache: true),
                    params: "4B",
                    summary: "Abliterated cybersecurity agentic tool-use Spark2.5 fine-tune — enable thinking.",
                    highlights: ["Uncensored", "Cyber", "131K ctx"]),
        ModelOption(repoID: "FrostWolfAI/Frost-Cyber-Mini-Uncensored-v1.1-MLX",
                    displayName: "Frost-Cyber-Mini Uncensored (4-bit)",
                    profile: ModelProfile(maxContext: 131_072, thinking: .toggleable, weightGB: 2.32, rotatingKVCache: true),
                    params: "4B",
                    summary: "Abliterated cybersecurity agentic tool-use Spark2.5 fine-tune — enable thinking.",
                    highlights: ["Uncensored", "Cyber", "131K ctx"]),
        ModelOption(repoID: "cmdhawk/Cyber-Ornith-1.5-9B-OBLITERATED-MLX-6bit",
                    displayName: "Cyber-Ornith 9B Obliterated (6-bit)",
                    profile: ModelProfile(maxContext: 262_144, thinking: .toggleable, weightGB: 7.28),
                    params: "9B",
                    summary: "Obliterated Cyber-Ornith 9B — cybersecurity, terminal interaction, Hermes-style tool calls.",
                    highlights: ["Uncensored", "6-bit", "262K ctx"]),
        ModelOption(repoID: "TheCluster/Qwen3.5-2B-Uncensored-HauhauCS-Aggressive-MLX-bf16",
                    displayName: "Qwen3.5-2B Uncensored Aggressive (BF16)",
                    profile: ModelProfile(maxContext: 262_144, thinking: .toggleable, weightGB: 4.43),
                    params: "2B",
                    summary: "Strongly uncensored Qwen3.5-2B (aggressive) in BF16.",
                    highlights: ["Uncensored", "BF16", "262K ctx"]),
        ModelOption(repoID: "AITRADER/Jackrong-Qwen3.5-2B-Claude-Reasoning-abliterated-fp16-MLX",
                    displayName: "Qwen3.5-2B Claude Reasoning Abliterated (FP16)",
                    profile: ModelProfile(maxContext: 262_144, thinking: .none, weightGB: 4.43),
                    params: "2B",
                    summary: "Reasoning-distilled, abliterated Qwen3.5-2B in FP16.",
                    highlights: ["Uncensored", "Reasoning", "262K ctx"]),
        ModelOption(repoID: "mlx-community/SmolLM3-3B-abliterated-bf16",
                    displayName: "SmolLM3-3B Abliterated (BF16)",
                    profile: ModelProfile(maxContext: 65_536, thinking: .toggleable, weightGB: 6.15),
                    params: "3B",
                    summary: "General-purpose abliterated SmolLM3-3B in BF16.",
                    highlights: ["Uncensored", "BF16", "64K ctx"]),
        // --- Qwen4 — Reduced-refusal / Uncensored — Experimental ---
        ModelOption(repoID: "mlx-community/Qwen4-35B-A3B-Uncensored-v2-MLX-8bit",
                    displayName: "Qwen4-35B-A3B Uncensored v2 (8-bit)",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 61.6, requiresQwen4: true),
                    params: "35B (3B active)",
                    summary: "Reduced-refusal Qwen4-35B-A3B (Uncensored v2) in 8-bit with MTP head — experimental.",
                    highlights: ["Uncensored", "8-bit", "MTP", "1M ctx"]),
        ModelOption(repoID: "mlx-community/Huihui-Qwen4-35B-A3B-abliterated-oQ3e-mtp",
                    displayName: "Huihui Qwen4-35B-A3B Abliterated oQ3e MTP",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 30.86, requiresQwen4: true),
                    params: "35B (3B active)",
                    summary: "Reduced-refusal Qwen4-35B-A3B (huihui-ai abliterated) in oQ3e with MTP head — experimental.",
                    highlights: ["Uncensored", "Abliterated", "oQ3e", "1M ctx"]),
        ModelOption(repoID: "mlx-community/Huihui-Qwen4-35B-A3B-abliterated-oQ6e-mtp",
                    displayName: "Huihui Qwen4-35B-A3B Abliterated oQ6e MTP",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 48.72, requiresQwen4: true),
                    params: "35B (3B active)",
                    summary: "Reduced-refusal Qwen4-35B-A3B (huihui-ai abliterated) in oQ6e with MTP head — experimental.",
                    highlights: ["Uncensored", "Abliterated", "oQ6e", "1M ctx"]),
        ModelOption(repoID: "mlx-community/Huihui-Qwen4-35B-A3B-abliterated-oQ8e-mtp",
                    displayName: "Huihui Qwen4-35B-A3B Abliterated oQ8e MTP",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 62.05, requiresQwen4: true),
                    params: "35B (3B active)",
                    summary: "Reduced-refusal Qwen4-35B-A3B (huihui-ai abliterated) in oQ8e with MTP head — experimental.",
                    highlights: ["Uncensored", "Abliterated", "oQ8e", "1M ctx"]),
        ModelOption(repoID: "AtomicChat/Qwen4-35B-A3B-Uncensored-MLX-AD-4bit",
                    displayName: "Qwen4-35B-A3B Uncensored AD (4-bit)",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 35.55, requiresQwen4: true),
                    params: "35B (3B active)",
                    summary: "Reduced-refusal Qwen4-35B-A3B (AtomicChat abliterated) in 4-bit — experimental.",
                    highlights: ["Uncensored", "Abliterated", "4-bit", "1M ctx"]),
        ModelOption(repoID: "AtomicChat/Qwen4-35B-A3B-Uncensored-MLX-AD-3bit",
                    displayName: "Qwen4-35B-A3B Uncensored AD (3-bit)",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 26.95, requiresQwen4: true),
                    params: "35B (3B active)",
                    summary: "Reduced-refusal Qwen4-35B-A3B (AtomicChat abliterated) in 3-bit — experimental; higher quality than 2-bit, tight on 36 GB Macs.",
                    highlights: ["Uncensored", "Abliterated", "3-bit", "1M ctx"]),
        ModelOption(repoID: "AtomicChat/Qwen4-35B-A3B-Uncensored-MLX-AD-2bit",
                    displayName: "Qwen4-35B-A3B Uncensored AD (2-bit)",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 20.36, requiresQwen4: true),
                    params: "35B (3B active)",
                    summary: "Reduced-refusal Qwen4-35B-A3B (AtomicChat abliterated) in 2-bit — experimental; the AD build that fits 36 GB Macs.",
                    highlights: ["Uncensored", "Abliterated", "2-bit", "1M ctx"]),
        ModelOption(repoID: "nokeepai/Qwen4-35B-A3B-Unbound-MLX-4bit",
                    displayName: "Qwen4-35B-A3B Unbound (4-bit)",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 32.65, requiresQwen4: true),
                    params: "35B (3B active)",
                    summary: "Reduced-refusal Qwen4-35B-A3B (nokeepai Unbound) in 4-bit — experimental.",
                    highlights: ["Uncensored", "Abliterated", "4-bit", "1M ctx"]),
        ModelOption(repoID: "hletrd/Qwen4-35B-A3B-Uncensored-MLX-8bit",
                    displayName: "Qwen4-35B-A3B Uncensored (8-bit)",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 60.26, requiresQwen4: true),
                    params: "35B (3B active)",
                    summary: "Reduced-refusal Qwen4-35B-A3B (hletrd abliterated) in 8-bit — experimental.",
                    highlights: ["Uncensored", "Abliterated", "8-bit", "1M ctx"]),
        ModelOption(repoID: "alexcovo/Qwen4-35B-A3B-OBLITERATED-MLX-4bit-text",
                    displayName: "Qwen4-35B-A3B OBLITERATED (4-bit, text-only)",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 31.26, requiresQwen4: true),
                    params: "35B (3B active)",
                    summary: "Reduced-refusal Qwen4-35B-A3B (OBLITERATUS, text-only conversion) in 4-bit — experimental.",
                    highlights: ["Uncensored", "Obliterated", "Text-only", "1M ctx"]),
        ModelOption(repoID: "Studio-Research-M1/Qwen4-35B-A3B-Abliterated-oQ4e-FP16-MTP-MLX",
                    displayName: "Qwen4-35B-A3B Abliterated oQ4e MTP",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 36.11, requiresQwen4: true),
                    params: "35B (3B active)",
                    summary: "Reduced-refusal Qwen4-35B-A3B (abliterated) in oQ4e with MTP head — experimental.",
                    highlights: ["Uncensored", "Abliterated", "oQ4e", "1M ctx"]),
        ModelOption(repoID: "Chungulus/Qwen4-35B-A3B-Uncensored-MLX-4bit",
                    displayName: "Qwen4-35B-A3B Uncensored (Chungulus, 4-bit)",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 33.85, requiresQwen4: true, requiresTrustRemoteCode: true),
                    params: "35B (3B active)",
                    summary: "Reduced-refusal Qwen4-35B-A3B (OpenUncensored) in 4-bit — experimental; needs --trust-remote-code.",
                    highlights: ["Uncensored", "4-bit", "1M ctx"]),
        ModelOption(repoID: "Shiftedx/Qwen4-35B-A3B-MLX-4bit-Abliterated",
                    displayName: "Qwen4-35B-A3B Abliterated (Shiftedx, 4-bit)",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 32.14, requiresQwen4: true, requiresTrustRemoteCode: true),
                    params: "35B (3B active)",
                    summary: "Reduced-refusal Qwen4-35B-A3B (Shiftedx abliterated) in 4-bit — experimental; needs --trust-remote-code.",
                    highlights: ["Uncensored", "Abliterated", "4-bit", "1M ctx"]),
        ModelOption(repoID: "benthecarman/Qwen4-35B-A3B-uncensored-MLX-4bit",
                    displayName: "Qwen4-35B-A3B Uncensored (benthecarman, 4-bit)",
                    profile: ModelProfile(maxContext: 1_048_576, thinking: .toggleable, weightGB: 32.14, requiresQwen4: true, requiresTrustRemoteCode: true),
                    params: "35B (3B active)",
                    summary: "Reduced-refusal Qwen4-35B-A3B (benthecarman abliterated) in 4-bit — experimental; needs --trust-remote-code.",
                    highlights: ["Uncensored", "Abliterated", "4-bit", "1M ctx"]),
        // --- OptiQ (mlx-optiq runtime) — reduced-refusal, experimental ---
        // Mixed 4/8-bit per-layer quants with an MTP sidecar. They only load via
        // `import optiq`, which is why these carry `requiresOptiQ: true` and are
        // launched through `python -c "import optiq; …"` rather than the
        // `mlx_lm.server` console script.
        ModelOption(repoID: "mlx-community/Qwen3.8-27B-Uncensored-OptiQ-4bit",
                    displayName: "Qwen3.8-27B Uncensored OptiQ (4-bit)",
                    profile: ModelProfile(maxContext: 262_144, thinking: .toggleable, weightGB: 19.8, requiresOptiQ: true),
                    params: "27B",
                    summary: "Reduced-refusal Qwen3.8-27B (Uncensored) in OptiQ mixed 4/8-bit — experimental, served via the mlx-optiq runtime.",
                    highlights: ["Uncensored", "OptiQ", "Experimental"]),
        ModelOption(repoID: "mlx-community/Qwen3.8-27B-OBLITERATED-OptiQ-4bit",
                    displayName: "Qwen3.8-27B OBLITERATED OptiQ (4-bit)",
                    profile: ModelProfile(maxContext: 262_144, thinking: .toggleable, weightGB: 20.7, requiresOptiQ: true),
                    params: "27B",
                    summary: "Reduced-refusal Qwen3.8-27B (OBLITERATED) in OptiQ mixed 4/8-bit — experimental, served via the mlx-optiq runtime.",
                    highlights: ["Uncensored", "OptiQ", "Experimental"])
    ]

    /// Guards the CLI-detection probes so opening the panel in quick succession
    /// (or an `onAppear` racing a "Check status") never stacks duplicate
    /// `--version` subprocesses. Read/written on the main thread only.
    private static var openCodeProbeInFlight = false
    private static var claudeCodeProbeInFlight = false
    private static var litellmProbeInFlight = false
    private static var omlxProbeInFlight = false

    @Published private(set) var state: ServerState = .stopped
    @Published private(set) var log: String = ""
    /// Latest memory snapshot, refreshed by the memory sampler (~3 s).
    @Published private(set) var memorySnapshot: MemorySnapshot?
    @Published private(set) var resolvedExecutable: String?

    @Published private(set) var modelCached: Bool?
    @Published private(set) var modelPartialDownload: Bool = false
    @Published private(set) var installOutput: String = ""
    @Published private(set) var isInstalling: Bool = false
    @Published private(set) var downloadProgress: Double?
    @Published private(set) var downloadTotalBytes: Int64?
    @Published private(set) var downloadBytes: Int64 = 0
    @Published private(set) var downloadRetryCount = 0
    @Published private(set) var downloadRetrySecondsRemaining = 0
    @Published private(set) var modelMessage: String = ""
    @Published private(set) var openCodeConfigStatus: OpenCodeConfigStatus = .checking
    @Published private(set) var setupMessage: String = ""
    @Published private(set) var openCodePath: String?
    @Published private(set) var openCodeMajor: Int?
    @Published private(set) var claudeCodePath: String?
    @Published private(set) var claudeCodeVersion: String?
    @Published private(set) var claudeCodeProfileWritten: Bool = false
    @Published private(set) var claudeCodeProfilePortMismatch: Bool = false
    @Published private(set) var litellmPath: String?
    @Published private(set) var hfPath: String?
    @Published private(set) var pythonPath: String?
    @Published private(set) var litellmVersion: String?
    @Published private(set) var litellmConfigWritten: Bool = false
    @Published private(set) var litellmConfigPortMismatch: Bool = false
    @Published private(set) var bridgeRunning: Bool = false
    @Published private(set) var portConflictMessage: String?
    @Published private(set) var mlxLMHealthy: Bool = true
    @Published private(set) var optiqHealthy: Bool = false
    /// Whether `tiktoken` imports in the discovered Python — needed by the
    /// Qwen4 oQ-e/affine8 remote-code tokenizers (`requiresTrustRemoteCode`).
    @Published private(set) var tiktokenHealthy: Bool = false
    @Published private(set) var mlxOutOfMemory: Bool = false

    // MARK: - Update checking

    /// The GitHub release feed polled to detect newer versions. This is the
    /// project's own public repo; change it if the project ever relocates.
    private static let updateFeedURL = URL(string: "https://api.github.com/repos/spyroskotsakis/mac-mlx-agent/releases/latest")!

    /// True when the feed reports a release newer than this build.
    @Published private(set) var updateAvailable = false
    /// The latest release's semantic version (tag without the leading "v").
    @Published private(set) var latestVersion: String?
    /// The latest release's page, opened when the user taps the notification/banner.
    @Published private(set) var releaseURL: URL?
    /// True while a feed request is in flight (drives the Check spinner).
    @Published private(set) var isCheckingForUpdates = false

    private var updateCheckTimer: Timer?
    private var memoryTimer: Timer?

    /// This build's marketing version (CFBundleShortVersionString), e.g. "1.6.0".
    static var currentAppVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    @Published var selectedModel: ModelOption {
        didSet {
            UserDefaults.standard.set(selectedModel.repoID, forKey: Keys.model)
            // Reflect this model's own thinking preference in the UI. A model
            // whose chat template has no `enable_thinking` is forced off, and the
            // user is alerted when a previous model had it on.
            let hadThinkingOn = enableThinking
            let toggleable = selectedModel.profile.thinking == .toggleable
            enableThinking = toggleable ? Self.loadThinking(for: selectedModel.repoID) : false
            // A large model must never stay in concurrent-requests mode.
            clampConcurrentRequestsForSelectedModel()
            // A model with a smaller native window must clamp the context cap too.
            clampContextForSelectedModel()
            if hadThinkingOn && !toggleable {
                notifyThinkingUnsupported()
            }
        }
    }

    @Published var port: Int {
        didSet { UserDefaults.standard.set(port, forKey: Keys.port) }
    }

    /// Which inference backend runs the server (MLX default). Missing/invalid
    /// values resolve to `.mlx`; a persisted M5 profile downgrades to `.omlx`
    /// on non-M5 hardware or macOS < 26.2.
    @Published var backend: Backend {
        didSet { UserDefaults.standard.set(backend.rawValue, forKey: Keys.backend) }
    }

    /// Port for the LiteLLM bridge (Claude Code's Anthropic → OpenAI proxy).
    @Published var bridgePort: Int {
        didSet { UserDefaults.standard.set(bridgePort, forKey: Keys.bridgePort) }
    }

    @Published var executablePath: String {
        didSet {
            UserDefaults.standard.set(executablePath, forKey: Keys.executable)
            resolvedExecutable = Self.resolveExecutable(override: executablePath)
        }
    }

    /// Path to the oMLX CLI (blank = auto-detect `~/.omlx/bin/omlx` or Homebrew).
    @Published var omlxCLIPath: String {
        didSet { UserDefaults.standard.set(omlxCLIPath, forKey: Keys.omlxCLIPath) }
    }

    /// Whether an oMLX runtime (launcher/venv) is available on this Mac.
    @Published private(set) var omlxRuntimeAvailable: Bool = false
    /// Version of the resolved oMLX CLI (nil until probed / when absent).
    @Published private(set) var omlxVersion: String?
    /// Kaggle runtime installed (venv python + adapter package present in the
    /// shared state dir). Mirrors `omlxRuntimeAvailable`.
    @Published private(set) var kaggleRuntimeAvailable: Bool = false
    /// The adapter package imports cleanly in the Kaggle venv (background probe,
    /// mirrors `optiqHealthy`).
    @Published private(set) var kaggleAdapterHealthy: Bool = false
    /// Selected remote model (manifest repo id). Persisted separately from the
    /// local `selectedModel` — remote repos never enter `availableModels`.
    @Published var kaggleModel: String {
        didSet { UserDefaults.standard.set(kaggleModel, forKey: Keys.kaggleModel) }
    }
    /// Mandatory AUP/privacy acknowledgment (brief §17) — hard gate before the
    /// first remote request; persisted, shown again only if revoked/reset.
    @Published var kaggleAUPAcknowledged: Bool {
        didSet { UserDefaults.standard.set(kaggleAUPAcknowledged, forKey: Keys.kaggleAUPAcknowledged) }
    }

    /// When true, the server omits `--kv-bits 4` so its KV cache stays full
    /// precision and requests can be batched in parallel. Off by default because
    /// quantized KV cache is what keeps larger models inside Metal memory.
    @Published var allowConcurrentRequests: Bool {
        didSet { UserDefaults.standard.set(allowConcurrentRequests, forKey: Keys.allowConcurrent) }
    }

    /// oMLX memory-guard tier (only used by the oMLX backends; MLX ignores it).
    @Published var omlxMemoryGuard: MemoryGuardTier {
        didSet { UserDefaults.standard.set(omlxMemoryGuard.rawValue, forKey: Keys.omlxMemoryGuard) }
    }

    /// When true, the server passes `--chat-template-args '{"enable_thinking":true}'`
    /// so Qwen3-family models emit a hidden reasoning step before answering.
    /// Per-model (stored under the selected model's repo id); only takes effect
    /// on the next Start.
    @Published var enableThinking: Bool {
        didSet { UserDefaults.standard.set(enableThinking, forKey: Self.thinkingKey(for: selectedModel.repoID)) }
    }

    /// Sampling temperature (0–2).
    @Published var temperature: Double {
        didSet { UserDefaults.standard.set(temperature, forKey: Keys.temperature) }
    }

    /// Nucleus sampling top-p (0–1).
    @Published var topP: Double {
        didSet { UserDefaults.standard.set(topP, forKey: Keys.topP) }
    }

    /// Top-k sampling (0 disables it).
    @Published var topK: Int {
        didSet { UserDefaults.standard.set(topK, forKey: Keys.topK) }
    }

    /// Default maximum number of generated tokens per request.
    @Published var maxTokens: Int {
        didSet { UserDefaults.standard.set(maxTokens, forKey: Keys.maxTokens) }
    }
    /// Prompt-cache cap in GB, passed as `--prompt-cache-bytes`. See
    /// `ModelDefaults.promptCacheBytesGB` for the sizing rule.
    @Published var promptCacheBytesGB: Int {
        didSet { UserDefaults.standard.set(promptCacheBytesGB, forKey: Keys.promptCacheBytes) }
    }

    /// KV-cache quantization bits (0 = full precision, or 2/4/6/8), passed as
    /// `--kv-bits`. 4 is the memory-safe default. Ignored for sliding-window
    /// (rotating) KV models and while "Allow concurrent requests" is on.
    @Published var kvBits: Int {
        didSet { UserDefaults.standard.set(kvBits, forKey: Keys.kvBits) }
    }

    /// Number of distinct prompt/KV sequences the cache retains, passed as
    /// `--prompt-cache-size`. See `ModelDefaults.promptCacheSequences`.
    @Published var promptCacheSequences: Int {
        didSet { UserDefaults.standard.set(promptCacheSequences, forKey: Keys.promptCacheSequences) }
    }

    /// Context window (tokens) the agent may send the model. Written into the
    /// client configs as OpenCode's `limit.context` and Claude Code's
    /// `CLAUDE_CODE_MAX_CONTEXT_TOKENS`. Clamped to the selected model's native
    /// max context; see `ModelDefaults.contextLength` for the safe default.
    @Published var contextLength: Int {
        didSet { UserDefaults.standard.set(contextLength, forKey: Keys.contextLength) }
    }

    private var process: Process?
    private var bridgeProcess: Process?
    private var pollTask: Task<Void, Never>?
    private var downloadPollTask: Task<Void, Never>?
    private var downloadProcess: Process?
    private var downloadRetryTask: Task<Void, Never>?
    /// True while the user is cancelling a download, so the process's later exit
    /// isn't mistaken for a failure that should auto-retry.
    private var downloadCancelled = false

    /// Auto-retry a failed/stalled model download this many times before handing
    /// back to the manual "Retry download" button.
    private static let maxDownloadRetries = 5
    /// Seconds the panel counts down between auto-retry attempts.
    private static let downloadRetryDelaySeconds = 5
    /// No new bytes on disk for this long → treat the download as stalled (e.g. a
    /// dropped connection) and kill the hung `hf download` process.
    private static let downloadStallTimeoutSeconds = 45.0

    private enum Keys {
        static let model = "mlxServerModel"
        static let port = "mlxServerPort"
        static let bridgePort = "mlxServerBridgePort"
        static let executable = "mlxServerExecutable"
        static let backend = "mlxServerBackend"
        static let kaggleModel = "mlxServerKaggleModel"
        static let kaggleAUPAcknowledged = "mlxServerKaggleAUPAcknowledged"
        static let omlxCLIPath = "mlxServerOmlxCLIPath"
        static let omlxMemoryGuard = "mlxServerOmlxMemoryGuard"
        static let allowConcurrent = "mlxServerAllowConcurrent"
        static let enableThinking = "mlxServerEnableThinking"
        static let temperature = "mlxServerTemperature"
        static let topP = "mlxServerTopP"
        static let topK = "mlxServerTopK"
        static let maxTokens = "mlxServerMaxTokens"
        static let promptCacheBytes = "mlxServerPromptCacheBytes"
        static let kvBits = "mlxServerKVBits"
        static let promptCacheSequences = "mlxServerPromptCacheSequences"
        static let contextLength = "mlxServerContextLength"
    }

    init() {
        let savedPort = UserDefaults.standard.integer(forKey: Keys.port)
        self.port = savedPort == 0 ? 8080 : savedPort

        let savedBridgePort = UserDefaults.standard.integer(forKey: Keys.bridgePort)
        self.bridgePort = savedBridgePort == 0 ? 4001 : savedBridgePort

        self.executablePath = UserDefaults.standard.string(forKey: Keys.executable) ?? ""
        self.backend = Self.resolveBackend(UserDefaults.standard.string(forKey: Keys.backend))
        self.omlxCLIPath = UserDefaults.standard.string(forKey: Keys.omlxCLIPath) ?? ""
        self.allowConcurrentRequests = UserDefaults.standard.bool(forKey: Keys.allowConcurrent)
        self.omlxMemoryGuard = MemoryGuardTier(rawValue: UserDefaults.standard.string(forKey: Keys.omlxMemoryGuard) ?? "") ?? ModelDefaults.omlxMemoryGuard
        self.kaggleModel = UserDefaults.standard.string(forKey: Keys.kaggleModel) ?? "Qwen/Qwen3-8B"
        self.kaggleAUPAcknowledged = UserDefaults.standard.bool(forKey: Keys.kaggleAUPAcknowledged)

        let savedModel = UserDefaults.standard.string(forKey: Keys.model)
        let initialModel = Self.availableModels.first(where: { $0.repoID == savedModel })
            ?? Self.availableModels.first!
        self.selectedModel = initialModel

        self.enableThinking = initialModel.profile.thinking == .toggleable
            ? Self.loadThinking(for: initialModel.repoID) : false
        self.temperature = UserDefaults.standard.object(forKey: Keys.temperature) as? Double ?? ModelDefaults.temperature
        self.topP = UserDefaults.standard.object(forKey: Keys.topP) as? Double ?? ModelDefaults.topP
        self.topK = UserDefaults.standard.object(forKey: Keys.topK) as? Int ?? ModelDefaults.topK
        self.maxTokens = UserDefaults.standard.object(forKey: Keys.maxTokens) as? Int ?? ModelDefaults.maxTokens
        self.promptCacheBytesGB = UserDefaults.standard.object(forKey: Keys.promptCacheBytes) as? Int ?? ModelDefaults.promptCacheBytesGB
        self.kvBits = UserDefaults.standard.object(forKey: Keys.kvBits) as? Int ?? ModelDefaults.kvBits
        self.promptCacheSequences = UserDefaults.standard.object(forKey: Keys.promptCacheSequences) as? Int ?? ModelDefaults.promptCacheSequences
        self.contextLength = UserDefaults.standard.object(forKey: Keys.contextLength) as? Int ?? Self.safeDefaultContextLength(for: initialModel)
        self.openCodePath = Self.resolveOpenCode()
        self.openCodeMajor = self.openCodePath.flatMap { Self.openCodeVersion(at: $0)?.major }
        self.claudeCodePath = Self.resolveClaudeCode()
        self.claudeCodeVersion = self.claudeCodePath.flatMap { Self.claudeVersion(at: $0) }
        self.claudeCodeProfileWritten = FileManager.default.fileExists(atPath: Self.claudeCodeEnvFilePath())
        self.claudeCodeProfilePortMismatch = Self.configPortMismatch(atPath: Self.claudeCodeEnvFilePath(), port: self.bridgePort)
        self.litellmPath = Self.resolveLitellm()
        self.hfPath = Self.findHF()
        self.pythonPath = Self.findPython(executableOverride: self.executablePath)
        self.litellmVersion = self.litellmPath.flatMap { Self.litellmVersion(at: $0) }
        self.litellmConfigWritten = FileManager.default.fileExists(atPath: Self.litellmConfigFilePath())
        self.litellmConfigPortMismatch = Self.configPortMismatch(atPath: Self.litellmConfigFilePath(), port: self.port)

        self.resolvedExecutable = Self.resolveExecutable(override: self.executablePath)

        // A persisted unsafe combination (large model + concurrent requests) must
        // not survive a relaunch: clamp it before the app can start the server.
        clampConcurrentRequestsForSelectedModel()
        clampContextForSelectedModel()
        loadKaggleManifest()
    }

    // MARK: - UI helpers

    var canSwitchModel: Bool {
        !state.isRunning && !state.isTransitioning
    }

    /// Whether the backend can be switched right now (not starting/stopping).
    var canSwitchBackend: Bool {
        !state.isTransitioning
    }

    /// The port the active backend's server listens on — the user's MLX `port`
    /// for MLX, 8000 for oMLX, 8001 for the Kaggle adapter.
    var activePort: Int {
        switch backend {
        case .mlx: return port
        case .omlx, .omlxM5: return 8000
        case .kaggle: return 8001
        }
    }

    /// Installed RAM in GiB, read live from `ProcessInfo.physicalMemory` (Apple's
    /// advertised unified-memory tier). Drives the memory-safety guard below — it
    /// is never hardcoded, so every Mac sees its own figure.
    static var physicalRAMGB: Double {
        Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
    }

    /// True when this Mac's CPU brand string starts with "Apple M5" (with a
    /// word boundary), used to gate the M5-optimized oMLX profile.
    static var isM5Chip: Bool {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        guard size > 0 else { return false }
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0)
        let brand = String(cString: buf)
        guard brand.hasPrefix("Apple M5") else { return false }
        let rest = brand.dropFirst("Apple M5".count)
        return rest.isEmpty || rest.first == " "
    }

    /// True when macOS is 26.2 or newer (the M5 Neural-Accelerator gate).
    static var isMacOS26_2OrLater: Bool {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return v.majorVersion > 26 || (v.majorVersion == 26 && v.minorVersion >= 2)
    }

    /// Resolve a stored backend string, downgrading the M5 profile when the
    /// hardware/OS can't run it. Missing/invalid → `.mlx`.
    static func resolveBackend(_ stored: String?) -> Backend {
        guard let stored else { return .mlx }
        var b = Backend(rawValue: stored) ?? .mlx
        if b == .omlxM5 && (!isM5Chip || !isMacOS26_2OrLater) {
            b = .omlx
        }
        return b
    }

    /// Whether "Allow concurrent requests" is safe with the currently-selected
    /// model on this machine. Concurrent mode drops the 4-bit KV cache and the
    /// prompt-cache byte cap, so it needs roughly 4× the model's weight footprint
    /// free in unified memory; anything larger risks a whole-machine Metal OOM.
    var concurrentRequestsSafe: Bool {
        selectedModel.profile.weightGB <= Self.physicalRAMGB / 4
    }

    /// Human-readable reason the current configuration must not be started, or nil
    /// when it's safe. `start()` treats this as a hard block, not a warning: the
    /// unsafe combination can take the whole machine down, not just the server.
    private func memorySafetyBlock() -> String? {
        // A model whose weights alone exceed the Mac's total unified memory can
        // never fit — even single-request mode OOMs the whole machine on the first
        // generation (mlx-lm mmap's the weights, so the server *looks* ready while
        // the pages aren't resident yet). Hard-block it before starting.
        if selectedModel.profile.weightGB > Self.physicalRAMGB {
            return "\(selectedModel.displayName) needs ~\(Int(selectedModel.profile.weightGB)) GB of weights, more than this Mac's \(Int(Self.physicalRAMGB)) GB of unified memory. Pick a smaller model."
        }
        // MLX only: weights within ~10% of total RAM can't materialize in Metal
        // memory alongside macOS's own wired pages — `mx.eval` dies at load with
        // "[METAL] … Insufficient Memory" (observed with a 35.5 GB Qwen4 4-bit
        // build on a 36 GB Mac). oMLX is exempt: its SSD n-gram offload can keep
        // part of a large oQ build off-RAM, and its own memory guard decides fit.
        if backend == .mlx && selectedModel.profile.weightGB > Self.physicalRAMGB * 0.9 {
            return "\(selectedModel.displayName) (~\(Int(selectedModel.profile.weightGB)) GB) is too close to this Mac's \(Int(Self.physicalRAMGB)) GB of unified memory — Metal can't load it alongside macOS (\"Insufficient Memory\" at load). Pick a smaller quant: for Qwen4, a 3-bit or 2-bit build."
        }
        guard allowConcurrentRequests else { return nil }
        guard concurrentRequestsSafe else {
            return "Allow concurrent requests is unsafe with \(selectedModel.displayName) on \(Int(Self.physicalRAMGB)) GB of RAM. Turn it off, or switch to Qwen3-14B."
        }
        return nil
    }

    /// Forces concurrent requests off when the selected model is too large for it
    /// on this machine, so an unsafe combination never persists.
    private func clampConcurrentRequestsForSelectedModel() {
        if allowConcurrentRequests && !concurrentRequestsSafe {
            allowConcurrentRequests = false
        }
    }

    /// The context window actually written to the client configs — the user's
    /// choice, never larger than the selected model's native max.
    var effectiveContextLength: Int {
        min(contextLength, selectedModel.profile.maxContext)
    }

    /// RAM-aware default context window for `model`. Static so `init` can call it
    /// before `self` is fully initialized. A memory-tight model (weights > RAM/4)
    /// keeps the conservative 32768 so its KV cache fits alongside the prompt
    /// cache and other apps; otherwise the model's native window is used, capped
    /// at 64K on ≤64 GB Macs / 128K above so an ultra-long-context model still
    /// gets a sane default.
    static func safeDefaultContextLength(for model: ModelOption) -> Int {
        if model.profile.weightGB > physicalRAMGB / 4 { return ModelDefaults.contextLength }
        let ceiling: Int = physicalRAMGB < 64 ? 65_536 : 131_072
        return min(model.profile.maxContext, ceiling)
    }

    /// Convenience: the RAM-aware default for the currently-selected model.
    var safeDefaultContextLength: Int {
        Self.safeDefaultContextLength(for: selectedModel)
    }

    /// Forces the stored context window down when the selected model can't safely
    /// use it: to 32768 for a memory-tight model, or to its native max otherwise.
    /// Runs on model switch and at launch, so a stale too-large value (e.g. 262K
    /// from an older default) never survives into a large model on a small Mac.
    private func clampContextForSelectedModel() {
        let cap = selectedModelIsMemoryTight ? ModelDefaults.contextLength : selectedModel.profile.maxContext
        contextLength = min(contextLength, cap)
    }

    /// True when the selected model's weight footprint is a large share of this
    /// Mac's RAM — the same `weightGB > RAM/4` line the concurrent-requests guard
    /// uses. On such a machine, high output caps and thinking mode are what tip it
    /// into OOM, so the UI warns about both (RAM-dependent: a bigger Mac shows no
    /// warning for the same model).
    var selectedModelIsMemoryTight: Bool {
        selectedModel.profile.weightGB > Self.physicalRAMGB / 4
    }

    /// KV bits actually in effect: 0 = full precision (16-bit). Concurrent
    /// requests and rotating-KV models always run full precision.
    var effectiveKVBits: Int {
        if allowConcurrentRequests || selectedModel.profile.rotatingKVCache { return 0 }
        return kvBits
    }

    /// Estimated KV-cache size (GB) for `contextTokens` tokens at the current
    /// KV bits. Approximate: ~3.9 KB/token per GB of weights at 4-bit (calibrated
    /// to the 35B model's measured ~6 GB of 4-bit KV for an ~85k-token prompt),
    /// scaled by the KV bits. MoE models are over-estimated (their attention is a
    /// small share of total weights), which errs toward warning rather than
    /// missing an OOM. Advisory only — the live memory sampler is authoritative.
    func estimatedKVCacheGB(contextTokens: Int) -> Double {
        let bits = effectiveKVBits == 0 ? 16 : effectiveKVBits
        return 3_922.0 * selectedModel.profile.weightGB * Double(contextTokens)
            * (Double(bits) / 4.0) / 1e9
    }

    /// Estimated total server memory (GB): weights + KV cache for the effective
    /// context + prompt-cache cap. Advisory only.
    var estimatedServerMemoryGB: Double {
        selectedModel.profile.weightGB
            + estimatedKVCacheGB(contextTokens: effectiveContextLength)
            + Double(promptCacheBytesGB)
    }

    /// Warning for the Max tokens field when the cap is raised high enough that a
    /// long generation's KV growth could exhaust memory — regardless of model size.
    var maxTokensWarning: String? {
        guard maxTokens > ModelDefaults.maxTokens else { return nil }
        let footprint = selectedModel.profile.weightGB
            + estimatedKVCacheGB(contextTokens: effectiveContextLength + maxTokens)
            + Double(promptCacheBytesGB)
        guard footprint > Self.physicalRAMGB * 0.75 else { return nil }
        return "Max tokens \(maxTokens) lets a single reply grow the KV cache to an estimated ~\(Int(footprint)) GB on this \(Int(Self.physicalRAMGB)) GB Mac during a long task. Keep it at \(ModelDefaults.maxTokens), or lower the context / free RAM."
    }

    /// Warning for the Context window field when it's raised past the safe default
    /// on a memory-tight machine — the KV cache grows with every token of context,
    /// and on a tight machine a large context is what tips it into a whole-machine
    /// Metal OOM.
    var contextWarning: String? {
        guard contextLength > safeDefaultContextLength else { return nil }
        guard estimatedServerMemoryGB > Self.physicalRAMGB * 0.75 else { return nil }
        return "Context \(contextLength) pushes the estimated server footprint to ~\(Int(estimatedServerMemoryGB)) GB on this \(Int(Self.physicalRAMGB)) GB Mac — every token of context grows the KV cache, and a long task can exhaust memory. Lower the context, or free RAM."
    }

    /// Warning for the oMLX backend when the selected model may not fit under
    /// oMLX's memory guard on this Mac. MLX (mmap'd weights) over-commits and loads
    /// anyway; oMLX's guard hard-refuses a model that doesn't fit the currently-free
    /// RAM (a "507 … does not fit" in the log). Surface it before Start so the user
    /// isn't left guessing why a request failed.
    var omlxMemoryWarning: String? {
        guard backend != .mlx else { return nil }
        let w = selectedModel.profile.weightGB
        if omlxMemoryGuard == .off {
            return "oMLX memory guard is OFF — \(selectedModel.displayName) can load, but if its ~\(Int(w)) GB of weights overflows free RAM the whole Mac can hang. A smaller model is safer."
        }
        guard w > Self.physicalRAMGB * 0.5 else { return nil }
        return "\(selectedModel.displayName) (~\(Int(w)) GB) may not fit on oMLX with the \(omlxMemoryGuard.displayName) guard — oMLX refuses a model that doesn't fit the Mac's currently-free RAM (a \"507 … does not fit\" in the log). Use a smaller model, close apps, or raise the guard to Aggressive/Off."
    }

    /// Warning when a Qwen4 model is selected on an oMLX older than 0.8.5 —
    /// Qwen4 (`qwen4_moe`) support landed in oMLX 0.8.5; older versions can't
    /// load it. The MLX backend doesn't need this (it uses the bundled mlx_qwen4
    /// registration), so the warning only applies to the oMLX backends.
    var omlxQwen4Warning: String? {
        guard backend != .mlx, selectedModel.profile.requiresQwen4 else { return nil }
        guard let v = omlxVersion, !v.isEmpty else { return nil }
        guard Self.isNewer("0.8.5", than: v) else { return nil }
        return "\(selectedModel.displayName) needs oMLX 0.8.5 or newer (installed: \(v)) — upgrade oMLX (brew install jundot/omlx/omlx, or the DMG from github.com/jundot/omlx/releases), or switch to the MLX backend, which serves Qwen4 through the bundled runtime."
    }

    /// Warning for the MLX backend when the selected model's weights are close
    /// to the Mac's *total* RAM. MLX mmap's weights and over-commits, so a model
    /// larger than currently-free RAM can still load — but the weights must
    /// ultimately materialize in Metal memory, and a model near total RAM dies
    /// at load with "[METAL] … Insufficient Memory" (generation thread died).
    /// Qwen4's 4-bit-and-up builds are the common case on 36 GB Macs; a 3-bit
    /// build is the safe pick there.
    var mlxMemoryWarning: String? {
        guard backend == .mlx else { return nil }
        let w = selectedModel.profile.weightGB
        guard w > Self.physicalRAMGB * 0.75 else { return nil }
        return "\(selectedModel.displayName) (~\(Int(w)) GB) is close to this Mac's total RAM (\(Int(Self.physicalRAMGB)) GB) — Metal may fail to load it with \"Insufficient Memory\". Pick a smaller quant (for Qwen4, a 3-bit build) or close apps to free RAM."
    }

    /// Warning for the thinking toggle. With mlx-lm ≥ 0.32 the reasoning arrives in
    /// a separate `reasoning` field, so agents still get a clean answer — but each
    /// turn is slower and, on a memory-tight machine, the extra tokens cost KV cache.
    /// One-line subtitle for the thinking toggle, describing how the selected
    /// model handles thinking.
    var thinkingSubtitle: String {
        switch selectedModel.profile.thinking {
        case .toggleable:
            return "The model reasons first, then answers — the reply stays clean either way."
        case .none:
            return "This model has no thinking mode."
        case .alwaysOn:
            return "This model always reasons — there's no off switch."
        }
    }

    var thinkingWarning: String? {
        // A model without a thinking channel can't reason first, and an
        // always-reasoning model has no off switch — tell the user why the
        // toggle is disabled/irrelevant for each.
        switch selectedModel.profile.thinking {
        case .none:
            return "\(selectedModel.displayName) has no thinking mode, so the toggle stays off for this model."
        case .alwaysOn:
            return "\(selectedModel.displayName) always reasons (there's no off switch), so the toggle doesn't apply — mlx-lm still keeps the reasoning in a separate field."
        case .toggleable:
            break
        }
        guard enableThinking else { return nil }
        var msg = "Thinking mode is ON — the model reasons in a separate step before answering. Claude Code and OpenCode still get a clean answer, but each turn is slower because it first emits those extra reasoning tokens."
        msg += " Those reasoning tokens share the Max tokens budget with the answer, so a long reasoning pass can leave the answer empty and trip an “output token limit” error — raise Max tokens if that happens."
        if selectedModelIsMemoryTight {
            msg += " On this \(Int(Self.physicalRAMGB)) GB Mac, \(selectedModel.displayName) is memory-tight, so those extra reasoning tokens can also exhaust memory."
        }
        return msg
    }

    /// KV-cache quantization can't be used by sliding-window (rotating) KV models
    /// (Gemma 4, Ministral 3, Llama 3.2 sliding-window layers) — they have no
    /// quantized form yet, so passing `--kv-bits` would raise "RotatingKVCache
    /// Quantization NYI" on the first request. The UI disables the picker for
    /// them and they always run a full-precision cache.
    var kvBitsSupported: Bool {
        !selectedModel.profile.rotatingKVCache
    }

    /// Note/warning for the KV-bits setting. Full precision (0) is the
    /// memory-hungry option the concurrent-requests guard exists to prevent, so
    /// warn when it's chosen on a memory-tight model; otherwise explain when the
    /// setting is currently ignored.
    var kvBitsWarning: String? {
        if !kvBitsSupported {
            return "\(selectedModel.displayName) uses a sliding-window KV cache with no quantized form yet, so it always runs at full precision — the KV-bits setting is ignored for this model."
        }
        if allowConcurrentRequests {
            return "Allow concurrent requests uses a full-precision KV cache (and batching), so the KV-bits setting is ignored while it's on. Turn it off to restore quantized KV cache."
        }
        if kvBits == 0, estimatedServerMemoryGB > Self.physicalRAMGB * 0.75 {
            return "KV quantization is off (full precision) — the KV cache grows to an estimated ~\(Int(estimatedServerMemoryGB)) GB on this \(Int(Self.physicalRAMGB)) GB Mac. Keep 4-bit for long tasks, or lower the context."
        }
        return nil
    }

    var primaryLabel: String {
        switch state {
        case .stopped, .failed: return "Start Server"
        case .starting: return "Cancel"
        case .running: return "Stop Server"
        case .stopping: return "Stopping…"
        }
    }

    /// Why the Start button is disabled (nil when it can start). Only applies in
    /// the stopped/failed states — while starting or running the button is
    /// "Cancel"/"Stop", which must stay enabled.
    var primaryDisabledReason: String? {
        switch state {
        case .starting, .running, .stopping:
            return nil
        case .stopped, .failed:
            break
        }
        if backend == .kaggle {
            // Remote backend: no local mlx_lm.server or local weights needed.
            // Mirror start()'s Kaggle gates (install + AUP); auth/quota/manifest
            // are gated adapter-side and surface as errors on start.
            if !kaggleRuntimeAvailable {
                return "Kaggle runtime isn't installed — click Install in the Kaggle section (or ./kaggle.sh setup)."
            }
            if !kaggleAUPAcknowledged {
                return "Acknowledge the Kaggle privacy/AUP disclosure in the Kaggle section first."
            }
            return nil
        }
        if resolvedExecutable == nil {
            return "mlx_lm.server not found — install mlx-lm first."
        }
        if modelCached != true {
            return "This model isn't downloaded yet — download it in Requirements first."
        }
        return nil
    }

    var primaryDisabled: Bool {
        state == .stopping || primaryDisabledReason != nil
    }

    func primaryAction() {
        switch state {
        case .stopped, .failed: start()
        case .starting, .running: stop()
        case .stopping: break
        }
    }

    func clearLog() {
        log = ""
    }

    // MARK: - Lifecycle

    func onAppear() {
        // Reclaim any stale server/bridge processes (from a previous crash or a
        // manual `start_server.sh`) so the app is the single owner of the model and
        // multiple instances never pile up competing for unified memory. Only sweep
        // while nothing is running: `start()` reclaims before it launches anyway,
        // and sweeping mid-generation risks killing the live server (and spams the
        // log while a request is in flight).
        if !state.isRunning && !state.isTransitioning {
            killAllServers()
        }
        checkMLXLM()
        checkOptiQ()
        checkTiktoken()
        checkOMLXRuntime()
        checkKaggleRuntime()
        if backend == .kaggle { refreshKaggleStatus() }
        startMemorySampling()
    }

    /// Kills every `mlx_lm.server` process and the app's own LiteLLM bridge,
    /// wherever they were started from — any port, any model — excluding the
    /// app's own tracked process/bridge. Matching is by command line (not port),
    /// so a stale instance left running on a *different* port is caught too.
    /// Synchronous: waits briefly for a clean SIGTERM exit, then SIGKILLs, so a
    /// Start right after this has the port free.
    func killAllServers() {
        let ownPIDs: Set<pid_t> = Set([process?.processIdentifier, bridgeProcess?.processIdentifier].compactMap { $0 })
        let targets = Array(Set(Self.pidsMatching("mlx_lm\\.server") + Self.pidsMatching("litellm-mlx\\.yaml") + Self.pidsMatching("omlx\\.cli") + Self.pidsMatching("python.* -m kaggle_adapter")))
            .filter { $0 > 0 && !ownPIDs.contains($0) }
        guard !targets.isEmpty else { return }

        appendLog("[Stopping \(targets.count) stale server/bridge process(es)]\n")
        Self.signal(targets, SIGTERM)
        var remaining = targets
        for _ in 0..<10 {                       // up to ~1s of grace for uvicorn
            remaining = remaining.filter { kill($0, 0) == 0 }
            if remaining.isEmpty { break }
            usleep(100_000)
        }
        if !remaining.isEmpty {
            Self.signal(remaining, SIGKILL)
        }
    }

    // MARK: - Memory sampling

    /// Refreshes `memorySnapshot` from the OS and the server process. Cheap (a
    /// couple of syscalls), so it's safe to run on a timer.
    func refreshMemorySnapshot() {
        let total = Self.physicalRAMGB
        let available = Double(Self.availableMemoryBytes()) / 1_073_741_824
        let serverFootprint: Double? = process.flatMap { p in
            Self.physFootprint(of: p.processIdentifier).map { Double($0) / 1_073_741_824 }
        }
        let ratio = total > 0 ? available / total : 1
        let pressure: MemorySnapshot.Pressure =
            ratio < 0.10 ? .critical : (ratio < 0.25 ? .warning : .normal)
        memorySnapshot = MemorySnapshot(
            totalGB: total,
            availableGB: available,
            serverFootprintGB: serverFootprint,
            modelWeightGB: selectedModel.profile.weightGB,
            pressure: pressure
        )
    }

    /// Reclaimable unified memory (free + inactive + purgeable pages) in bytes —
    /// the same notion of "available" that Activity Monitor / `memory_pressure` use.
    private static func availableMemoryBytes() -> UInt64 {
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)

        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }

        let pages = UInt64(stats.free_count) + UInt64(stats.inactive_count) + UInt64(stats.purgeable_count)
        return pages * UInt64(pageSize)
    }

    /// Physical footprint of a process in bytes, via `proc_pid_rusage`.
    /// `ri_phys_footprint` sits at byte offset 72 of `rusage_info_v3` (16-byte
    /// uuid + seven uint64 fields). The buffer is the full ~256-byte struct size
    /// so `proc_pid_rusage` can't overrun it.
    private static func physFootprint(of pid: pid_t) -> UInt64? {
        guard pid > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: 256)
        let ok = buffer.withUnsafeMutableBytes { bytes in
            guard let base = bytes.baseAddress else { return false }
            return proc_pid_rusage(pid, RUSAGE_INFO_V3, base) == 0
        }
        guard ok else { return nil }
        return buffer.withUnsafeBytes { $0.load(fromByteOffset: 72, as: UInt64.self) }
    }

    /// Starts the ~3-second sampler (idempotent). Stops automatically with the app.
    func startMemorySampling() {
        guard memoryTimer == nil else { return }
        refreshMemorySnapshot()
        let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            self?.refreshMemorySnapshot()
        }
        RunLoop.main.add(timer, forMode: .common)
        memoryTimer = timer
    }

    func stopMemorySampling() {
        memoryTimer?.invalidate()
        memoryTimer = nil
    }

    // MARK: - Update checking

    /// Sets up update checking once per launch: registers the notification
    /// delegate, asks for notification permission, runs an immediate check, and
    /// schedules a periodic re-check. Called from the AppDelegate before any UI.
    func startUpdateChecking() {
        UNUserNotificationCenter.current().delegate = UpdateNotificationDelegate.shared
        UpdateNotificationDelegate.shared.requestPermissionIfNeeded()
        checkForUpdates()
        scheduleUpdateChecks()
    }

    /// Queries the GitHub release feed for the latest tag and, if it's newer than
    /// this build, flips `updateAvailable` and posts a system notification (once
    /// per version).
    func checkForUpdates() {
        guard !isCheckingForUpdates else { return }
        isCheckingForUpdates = true
        let url = Self.updateFeedURL
        URLSession.shared.dataTask(with: url) { [weak self] data, _, error in
            guard let self = self else { return }
            defer { DispatchQueue.main.async { self.isCheckingForUpdates = false } }
            guard error == nil,
                  let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = json["tag_name"] as? String,
                  let htmlURL = json["html_url"] as? String,
                  let releaseURL = URL(string: htmlURL) else { return }
            let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            let isNew = Self.isNewer(version, than: Self.currentAppVersion)
            DispatchQueue.main.async {
                self.latestVersion = version
                self.releaseURL = releaseURL
                if isNew && !self.updateAvailable {
                    self.notifyUpdate(version: version, url: releaseURL)
                }
                self.updateAvailable = isNew
            }
        }.resume()
    }

    /// Re-checks for updates every few hours while the app stays running, so a
    /// menu-bar app left open all week still notices a release.
    private func scheduleUpdateChecks() {
        guard updateCheckTimer == nil else { return }
        let timer = Timer(timeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            self?.checkForUpdates()
        }
        RunLoop.main.add(timer, forMode: .common)
        updateCheckTimer = timer
    }

    /// Posts an "update available" system notification, at most once per version.
    private func notifyUpdate(version: String, url: URL) {
        let key = "lastNotifiedVersion"
        if UserDefaults.standard.string(forKey: key) == version { return }
        UserDefaults.standard.set(version, forKey: key)

        let content = UNMutableNotificationContent()
        content.title = "MLX Server update available"
        content.body = "Version \(version) is out — click to open the release."
        content.sound = .default
        content.userInfo = ["releaseURL": url.absoluteString]
        let request = UNNotificationRequest(
            identifier: "mlx-server-update-\(version)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    /// System alert when switching to a model that can't think while the previous
    /// model had thinking on: the toggle is forced off, so tell the user instead
    /// of silently changing their setting.
    private func notifyThinkingUnsupported() {
        let content = UNMutableNotificationContent()
        content.title = "Thinking mode turned off"
        content.body = "\(selectedModel.displayName) doesn't support thinking mode, so it was turned off for this model."
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "mlx-server-thinking-unsupported",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - Start / stop

    func start() {
        killAllServers()
        checkPortConflicts()
        if let conflict = portConflictMessage {
            state = .failed(conflict)
            return
        }
        // Hard block: the unsafe combination (concurrent requests on a large
        // model) can exhaust unified memory and take the whole machine down.
        // Local backends only — Kaggle inference runs remotely (the adapter
        // does its own VRAM preflight against the live hardware result).
        if backend.isLocal, let block = memorySafetyBlock() {
            state = .failed(block)
            return
        }
        // Hard block: starting a model that isn't on disk yet makes
        // `mlx_lm.server` fetch it itself at startup — bypassing the managed
        // download (and its HF_HUB_DISABLE_XET fix), with no progress UI — or
        // exit immediately. Require a complete snapshot, checked fresh here so a
        // stale cached flag can't sneak a start through. Local backends only —
        // Kaggle weights live remotely; the adapter gates on install/auth/quota/
        // manifest instead.
        if backend.isLocal && !Self.modelIsCached(repoID: selectedModel.repoID) {
            state = .failed("Model isn't downloaded yet — download it in Requirements, then start.")
            return
        }
        if backend == .kaggle {
            guard kaggleRuntimeAvailable else {
                state = .failed("Kaggle runtime isn't installed — click Install in the Kaggle section (or run ./kaggle.sh setup), then start.")
                return
            }
            guard kaggleAUPAcknowledged else {
                state = .failed("Kaggle's privacy/AUP disclosure must be acknowledged before the first remote request — review it in the Kaggle section.")
                return
            }
            writeKaggleConfig()
        }
        let proc = Process()
        var serverEnv = ProcessInfo.processInfo.environment

        if backend == .mlx {
            let serverArgs = arguments(model: selectedModel.repoID, port: port)
            if selectedModel.profile.requiresOptiQ {
                // OptiQ weights carry an MTP sidecar + mixed 4/8-bit architecture that
                // stock `mlx_lm.server` can't load. `import optiq` registers both, so
                // launch the server through the Python interpreter with the registration
                // import first (the model cards' documented hand-off:
                // `import optiq; from mlx_lm.server import main; main()`).
                guard let python = resolvePython() else {
                    state = .failed("Python not found — needed to run the mlx-optiq runtime. Install Python, then mlx-optiq.")
                    return
                }
                proc.executableURL = URL(fileURLWithPath: python)
                proc.arguments = ["-c", "import optiq; from mlx_lm.server import main; main()"] + serverArgs
            } else if selectedModel.profile.requiresQwen4 {
                // Qwen4 (qwen4_moe) isn't in any released mlx-lm (upstream PR #2140
                // is still open). Register the vendored architecture from the bundled
                // mlx_qwen4 resource in memory — the same hand-off as OptiQ — then
                // run the server. Nothing in site-packages is modified.
                guard let python = resolvePython() else {
                    state = .failed("Python not found — needed to register the Qwen4 runtime. Install Python, then mlx-lm.")
                    return
                }
                guard let resourceDir = Bundle.main.resourceURL?.path,
                      FileManager.default.fileExists(atPath: resourceDir + "/mlx_qwen4/register.py") else {
                    state = .failed("Qwen4 runtime resource (mlx_qwen4) is missing from the app bundle — reinstall the app.")
                    return
                }
                proc.executableURL = URL(fileURLWithPath: python)
                proc.arguments = ["-c", "import os, sys; sys.path.insert(0, os.environ[\"MLX_QWEN4_PATH\"]); from mlx_qwen4 import register; register(); from mlx_lm.server import main; main()"] + serverArgs
                serverEnv["MLX_QWEN4_PATH"] = resourceDir
            } else {
                guard let exe = resolvedExecutable else {
                    state = .failed("mlx_lm.server not found. Set its full path in Advanced.")
                    return
                }
                proc.executableURL = URL(fileURLWithPath: exe)
                proc.arguments = serverArgs
            }
            // MLX probes for MPI at import (distributed multi-node inference) and warns
            // when it finds MPICH (which Anaconda sometimes ships) instead of Open MPI.
            // This is a single-machine server, so disable the probe by pointing it at a
            // library that doesn't exist — no warning, no MPI.
            serverEnv["MLX_MPI_LIBNAME"] = "/nonexistent/libmpi.dylib"
        } else if backend == .kaggle {
            // Kaggle adapter subprocess: the same local OpenAI-compatible
            // contract on 8001, with all remote work (auth, session, quota,
            // transport) inside the adapter. No secrets in argv — the adapter
            // reads the Keychain itself. The runtime package lives in the
            // shared state dir (installed by kaggle.sh / the Install button).
            let python = Self.kaggleVenvPython
            guard FileManager.default.isExecutableFile(atPath: python) else {
                state = .failed("Kaggle venv is missing — run ./kaggle.sh setup (or Install in the Kaggle section).")
                return
            }
            proc.executableURL = URL(fileURLWithPath: python)
            proc.arguments = ["-m", "kaggle_adapter", "--port", "\(activePort)", "--state", Self.kaggleStateDir]
            serverEnv = serverEnv.filter { !$0.key.hasPrefix("PYTHON") }
            serverEnv["PYTHONPATH"] = Self.kaggleStateDir + "/runtime"
            serverEnv["KAGGLE_STATE_DIR"] = Self.kaggleStateDir
        } else {
            // oMLX backend (omlx / omlxM5). Isolated env + own state dir + API key.
            guard let omlxCLI = resolveOMLXCLI() else {
                state = .failed("oMLX isn't installed — install it (brew install jundot/omlx/omlx, or set its CLI path in Advanced), then switch to oMLX.")
                return
            }
            proc.executableURL = URL(fileURLWithPath: omlxCLI)
            proc.arguments = [
                "serve",
                "--host", "127.0.0.1",
                "--port", "\(activePort)",
                "--model-dir", omlxModelDir,
                "--headless",
                "--paged-ssd-cache-max-size", "20GB",
                "--memory-guard", omlxMemoryGuard.rawValue
            ]
            // Env isolation: never inherit a separate oMLX app's settings/credentials.
            serverEnv = serverEnv.filter { !$0.key.hasPrefix("OMLX_") && !$0.key.hasPrefix("PYTHON") }
            serverEnv["OMLX_BASE_PATH"] = Self.omlxStateDir
            serverEnv["OMLX_API_KEY"] = omlxAPIKeyOrCreate()
            if backend == .omlx {
                // GPU-only baseline: NAX kill switch for a deterministic cross-chip baseline.
                serverEnv["OMLX_QWEN35_QMM_NAX"] = "0"
            }
            // omlxM5 leaves the kill switch unset (NAX kernels on).
        }

        proc.environment = serverEnv

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if let text = String(data: data, encoding: .utf8), !text.isEmpty {
                DispatchQueue.main.async { self?.appendLog(text) }
            }
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if let text = String(data: data, encoding: .utf8), !text.isEmpty {
                DispatchQueue.main.async { self?.appendLog(text) }
            }
        }

        process = proc
        state = .starting
        log = ""
        mlxOutOfMemory = false
        let launchLine = ([proc.executableURL?.path ?? ""] + (proc.arguments ?? [])).joined(separator: " ")
        appendLog("$ \(launchLine)\n\n")

        proc.terminationHandler = { [weak self] finished in
            DispatchQueue.main.async {
                self?.handleTermination(of: finished)
            }
        }

        do {
            try proc.run()
            beginHealthPoll()
            startBridge()
        } catch {
            state = .failed(error.localizedDescription)
            process = nil
            appendLog("\nFailed to launch: \(error.localizedDescription)\n")
        }
    }

    func stop() {
        stopBridge()
        guard let proc = process else {
            state = .stopped
            return
        }
        state = .stopping
        appendLog("\n[Stopping server…]\n")

        let tree = Self.processTreePIDs(root: proc.processIdentifier)
        Self.signal(tree, SIGTERM) // lets uvicorn shut down cleanly

        // Escalate to SIGKILL if anything is still alive after a few seconds.
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { [weak self] in
            let survivors = tree.filter { kill($0, 0) == 0 }
            guard !survivors.isEmpty else { return } // all gone
            DispatchQueue.main.async {
                self?.appendLog("[Server ignored SIGTERM; sending SIGKILL]\n")
            }
            Self.signal(survivors, SIGKILL)
        }
    }

    /// Directory oMLX serves models from (its own format, separate from the
    /// HuggingFace cache MLX uses).
    var omlxModelDir: String { Self.omlxStateDir + "/models" }

    /// Switches the inference backend. Stops the current backend (with a
    /// confirmed exit), then starts the target if it was running. A failed oMLX
    /// start reverts to the previous backend.
    func switchBackend(to target: Backend) {
        guard canSwitchBackend else { return }
        if target == .omlx || target == .omlxM5 {
            guard omlxRuntimeAvailable else {
                state = .failed("oMLX runtime isn't installed — install oMLX (or set its Python path in Advanced), then switch.")
                return
            }
        }
        if target == .kaggle {
            guard kaggleRuntimeAvailable else {
                state = .failed("Kaggle runtime isn't installed — click Install in the Kaggle section (or run ./kaggle.sh setup), then switch.")
                return
            }
        }
        let previous = backend
        let wasRunning = state.isRunning
        if wasRunning {
            stop()
            confirmServerExit()
        }
        backend = target
        rewriteOpenCodeConfig()
        if target == .kaggle {
            checkKaggleRuntime()
            refreshKaggleStatus()
        }
        guard wasRunning else { return }
        start()
        if case .failed = state, target != .mlx {
            // oMLX failed to launch synchronously; revert and restart the previous backend.
            backend = previous
            rewriteOpenCodeConfig()
            if previous == .mlx {
                start()
            }
        }
    }

    /// Re-writes the OpenCode config in place to the active backend's port +
    /// model id. The port changes on a backend switch, so the "already
    /// configured" guard in `autoSyncOpenCodeConfig` would skip it — this forces
    /// the write regardless.
    private func rewriteOpenCodeConfig() {
        refreshOpenCodeMajor()
        let path = openCodeConfigPath()
        guard FileManager.default.fileExists(atPath: path) else { return }
        let existing = Self.existingOpenCodeConfig(at: path)
        try? Self.openCodeConfigJSON(mergedOpenCodeConfig(existing: existing))
            .write(toFile: path, atomically: true, encoding: .utf8)
        checkOpenCodeConfig()
    }

    /// Synchronously waits (up to ~5s) for the server process tree to exit.
    private func confirmServerExit() {
        guard let proc = process else { return }
        let tree = Self.processTreePIDs(root: proc.processIdentifier)
        for _ in 0..<100 {
            if tree.allSatisfy({ kill($0, 0) != 0 }) { break }
            usleep(50_000)
        }
        Self.signal(tree.filter { kill($0, 0) == 0 }, SIGKILL)
    }

    /// Stops the server and every process it spawned, waits (up to ~3s) for them
    /// to actually exit before hard-killing, then sweeps the port. Used on quit
    /// so the menu-bar app never leaves an `mlx_lm.server` (or any child process)
    /// running after it disappears.
    func stopSynchronouslyForQuit() {
        pollTask?.cancel()
        pollTask = nil
        stopBridge()

        if let proc = process {
            let root = proc.processIdentifier
            process = nil

            // Collect the whole tree up front, then signal it together so we
            // don't lose track of children after the parent starts dying.
            let tree = Self.processTreePIDs(root: root)
            Self.signal(tree, SIGTERM)

            // The kernel marks a pid dead independently of our run loop, so
            // polling is safe even though quit runs on the main thread.
            for _ in 0..<60 {
                if tree.allSatisfy({ kill($0, 0) != 0 }) { break } // all gone
                usleep(50_000)                                      // 50 ms
            }
            Self.signal(tree.filter { kill($0, 0) == 0 }, SIGKILL)
        }

        // Safety net: also kill anything still listening on our port, tracked or
        // not, so a server from a crashed/previous session can't outlive the app.
        Self.killListeners(on: port)
        Self.killListeners(on: bridgePort)
    }

    // MARK: - Process tree

    /// The PID of `root` and every process descended from it.
    private static func processTreePIDs(root: pid_t) -> [pid_t] {
        var seen: Set<pid_t> = [root]
        var frontier: [pid_t] = [root]
        while let parent = frontier.popLast() {
            for child in childPIDs(of: parent) where !seen.contains(child) {
                seen.insert(child)
                frontier.append(child)
            }
        }
        return Array(seen)
    }

    /// Direct child PIDs of `pid` (via `pgrep -P`). Empty on failure.
    private static func childPIDs(of pid: pid_t) -> [pid_t] {
        let output = runTool("/usr/bin/pgrep", ["-P", "\(pid)"])
        return output.split(separator: "\n").compactMap { Int32($0) }
    }

    /// Sends `signal` to every pid in `pids`.
    private static func signal(_ pids: [pid_t], _ signal: Int32) {
        for pid in pids { kill(pid, signal) }
    }

    /// PIDs whose full command line matches `pattern` (via `pgrep -f`). Empty on
    /// failure or no match.
    private static func pidsMatching(_ pattern: String) -> [pid_t] {
        let output = runTool("/usr/bin/pgrep", ["-f", pattern])
        return output.split(separator: "\n").compactMap { Int32($0) }
    }

    /// Kills any process currently listening on `port`. A last-resort sweep.
    private static func killListeners(on port: Int) {
        let output = runTool("/usr/sbin/lsof", ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-t"])
        for pidStr in output.split(separator: "\n") {
            guard let pid = Int32(pidStr) else { continue }
            kill(pid, SIGTERM)
            usleep(200_000)
            if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
        }
    }

    /// Runs a tool synchronously and returns its stdout ("" on failure).
    private static func runTool(_ path: String, _ arguments: [String], environment: [String: String]? = nil) -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = arguments
        if let environment { proc.environment = environment }
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            return ""
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8) ?? ""
    }

    // MARK: - Polling / process bookkeeping

    private func beginHealthPoll() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            guard let self else { return }
            // The 35B model can take 10–30s (longer on first load) before the
            // HTTP server accepts requests. Poll for up to ~2 minutes; the
            // Kaggle backend provisions a remote session (up to ~10 min).
            let iterations = backend == .kaggle ? 600 : 120
            for _ in 0..<iterations {
                if Task.isCancelled { return }
                let up = await self.isServerUp()
                let keepGoing = await MainActor.run { self.notePoll(serverUp: up) }
                if !keepGoing { return }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            await MainActor.run { self.pollTimedOut() }
        }
    }

    /// Runs on the main actor. Returns false to stop polling.
    private func notePoll(serverUp: Bool) -> Bool {
        if process == nil {
            return false // process already exited; termination handler handled it
        }
        if serverUp {
            if state == .starting {
                state = .running
                appendLog("\n[Server is ready on port \(activePort)]\n")
            }
            return false
        }
        return true
    }

    private func pollTimedOut() {
        if state == .starting {
            let limit = backend == .kaggle ? "10 minutes" : "2 minutes"
            state = .failed("Server did not become ready within \(limit) — see log.")
        }
        pollTask = nil
    }

    private func handleTermination(of finished: Process) {
        pollTask?.cancel()
        pollTask = nil

        if process !== finished { return } // stale process; ignore
        process = nil
        stopBridge()

        let status = finished.terminationStatus
        switch state {
        case .stopping:
            state = .stopped
            appendLog("\n[Server stopped]\n")
        case .starting:
            state = .failed("Server exited during startup (status \(status)). See log.")
        case .running:
            state = .failed("Server exited unexpectedly (status \(status)). See log.")
        case .stopped, .failed:
            break
        }
    }

    // MARK: - Prerequisites

    /// Checks whether the currently-selected model is already in the local
    /// HuggingFace cache and updates `modelCached`.
    func checkModelCached() {
        modelCached = Self.modelIsCached(repoID: selectedModel.repoID)
        // A partial download leaves blobs but no complete snapshot — flag it so
        // the UI can offer "Retry download" (hf resumes) instead of a fresh start.
        modelPartialDownload = (modelCached == false) && Self.modelIsPartiallyDownloaded(repoID: selectedModel.repoID)
        modelMessage = ""
    }

    /// Whether the given repo is already fully in the local HuggingFace cache.
    /// Used by the model picker to badge already-downloaded models.
    func isModelDownloaded(_ repoID: String) -> Bool {
        Self.modelIsCached(repoID: repoID)
    }

    /// On-disk bytes of the currently-selected model in the HF cache (0 if absent).
    /// Follows the shared-blob symlinks so the multi-GB weights are counted, not
    /// just the small files huggingface_hub keeps inline in the repo folder.
    var selectedModelDiskBytes: Int64 {
        Self.repoDiskBytes(repoID: selectedModel.repoID)
    }

    /// Total on-disk bytes of every model in the HF cache (0 if none cached).
    var allModelsDiskBytes: Int64 {
        Self.availableModels.reduce(into: Int64(0)) { acc, model in
            acc += Self.repoDiskBytes(repoID: model.repoID)
        }
    }

    /// The local HuggingFace cache folder for the currently-selected model.
    var modelFolderPath: String {
        Self.hfHubDir() + "/models--" + selectedModel.repoID.replacingOccurrences(of: "/", with: "--")
    }

    /// Finds the Python interpreter that backs the resolved `mlx_lm.server`
    /// (they live side by side, e.g. `/opt/anaconda3/bin/`). Deletion shells out
    /// to huggingface_hub's cache API — the only way to correctly clear a repo
    /// from the ≥ 2 shared-blob store. Falls back to common installs, then
    /// `python3` on the login-shell PATH.
    private func resolvePython() -> String? {
        var candidates: [String] = []
        if let exe = resolvedExecutable {
            let dir = (exe as NSString).deletingLastPathComponent
            candidates += [dir + "/python", dir + "/python3"]
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        candidates += [
            "/opt/anaconda3/bin/python",
            "/opt/miniconda3/bin/python",
            "/opt/homebrew/bin/python3",
            "/usr/local/bin/python3",
            home + "/anaconda3/bin/python",
            home + "/miniconda3/bin/python",
            home + "/miniforge3/bin/python"
        ]
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate) {
            return candidate
        }
        return Self.resolveViaLoginShell(command: "python3")
    }

    /// Deletes repos from the HuggingFace cache via `scan_cache_dir` +
    /// `delete_revisions`, which removes the `models--…` folder AND sweeps the
    /// now-orphaned weights out of the shared-blob store. A plain `removeItem` on
    /// the repo folder leaves those multi-GB weights behind.
    private func deleteReposFromCache(_ repoIDs: [String]) -> (freedBytes: Int64, deleted: [String], notCached: [String], error: String?) {
        guard let python = resolvePython() else {
            return (0, [], [], "Python not found — can't clear the HuggingFace cache.")
        }
        let script = """
        import sys, json, pathlib
        try:
            from huggingface_hub import scan_cache_dir
            targets = set(sys.argv[1:])
            info = scan_cache_dir()
            cached = [r.repo_id for r in info.repos if r.repo_id in targets]
            hashes = [rev.commit_hash for r in info.repos if r.repo_id in targets for rev in r.revisions]
            missing = sorted(targets - set(cached))
            freed = 0
            if hashes:
                strategy = info.delete_revisions(*hashes)
                freed = strategy.expected_freed_size
                strategy.execute()
            # `delete_revisions` only clears *complete* revisions. Interrupted
            # downloads leave `blobs/*.incomplete` files behind (and a repo with no
            # complete snapshot is skipped entirely), so sweep those for the target
            # repos too — otherwise "Delete models" leaves the partial bytes on disk.
            cache_dir = pathlib.Path(info.cache_dir) if info.cache_dir else None
            incomplete_freed = 0
            if cache_dir is not None:
                for repo_id in targets:
                    blobs = cache_dir / ("models--" + repo_id.replace("/", "--")) / "blobs"
                    for p in blobs.glob("*.incomplete"):
                        try:
                            incomplete_freed += p.stat().st_size
                            p.unlink()
                        except OSError:
                            pass
            freed += incomplete_freed
            print(json.dumps({"ok": True, "freed_bytes": freed, "deleted": cached, "not_cached": missing, "incomplete_freed": incomplete_freed}))
        except Exception as exc:
            print(json.dumps({"ok": False, "error": str(exc)}))
        """
        let output = Self.runTool(python, ["-c", script] + repoIDs)
        guard let data = output.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (0, [], [], "Couldn't read the deletion result.")
        }
        if json["ok"] as? Bool == false {
            return (0, [], [], (json["error"] as? String) ?? "Deletion failed.")
        }
        let freed = (json["freed_bytes"] as? NSNumber)?.int64Value ?? 0
        let deleted = (json["deleted"] as? [String]) ?? []
        let notCached = (json["not_cached"] as? [String]) ?? []
        return (freed, deleted, notCached, nil)
    }

    /// Deletes the currently-selected model from the local HuggingFace cache,
    /// weights included (not just the `models--…` folder).
    func deleteModel() {
        guard !isInstalling, canSwitchModel else { return }
        let repo = selectedModel.repoID
        let result = deleteReposFromCache([repo])
        checkModelCached()
        if let error = result.error {
            modelMessage = "Failed to delete \(repo): \(error)"
        } else if result.deleted.isEmpty {
            modelMessage = "\(repo) is not cached."
        } else {
            let freedText = ByteCountFormatter.string(fromByteCount: result.freedBytes, countStyle: .file)
            modelMessage = "Deleted \(repo) — freed \(freedText)."
        }
    }

    /// Deletes every model in `availableModels` from the local HuggingFace cache
    /// (weights included), reporting how many were removed and how much disk
    /// space was freed. Safe to run when nothing is cached.
    func deleteAllModels() {
        guard !isInstalling, canSwitchModel else { return }
        let result = deleteReposFromCache(Self.availableModels.map(\.repoID))
        checkModelCached()
        if let error = result.error {
            modelMessage = "Delete failed: \(error)"
        } else if result.deleted.isEmpty {
            modelMessage = "No cached models to delete."
        } else {
            let freedText = ByteCountFormatter.string(fromByteCount: result.freedBytes, countStyle: .file)
            modelMessage = "Deleted \(result.deleted.count) model(s) — freed \(freedText)."
        }
    }

    /// Restores every model setting to its default (the values `start_server.sh`
    /// shipped with), including the concurrent-requests memory-safety toggle.
    /// Takes effect on the next Start.
    func resetModelSettings() {
        enableThinking = ModelDefaults.enableThinking
        temperature = ModelDefaults.temperature
        topP = ModelDefaults.topP
        topK = ModelDefaults.topK
        maxTokens = ModelDefaults.maxTokens
        contextLength = safeDefaultContextLength
        promptCacheBytesGB = ModelDefaults.promptCacheBytesGB
        kvBits = ModelDefaults.kvBits
        promptCacheSequences = ModelDefaults.promptCacheSequences
        allowConcurrentRequests = false
        omlxMemoryGuard = ModelDefaults.omlxMemoryGuard
    }

    // MARK: - Per-model settings

    /// UserDefaults key that stores a model's thinking preference.
    private static func thinkingKey(for repoID: String) -> String {
        Keys.enableThinking + "." + repoID
    }

    /// Loads a model's thinking preference (default: off).
    private static func loadThinking(for repoID: String) -> Bool {
        UserDefaults.standard.bool(forKey: thinkingKey(for: repoID))
    }

    /// Re-resolves the `mlx_lm.server` binary (used after an install finishes).
    func refreshExecutableResolution() {
        resolvedExecutable = Self.resolveExecutable(override: executablePath)
    }

    /// Runs `mlx_lm.server --help` to confirm the mlx-lm install actually imports
    /// (a broken install — e.g. a transformers/huggingface_hub conflict — exits
    /// non-zero). Off the main thread so the UI doesn't stall.
    func checkMLXLM() {
        guard let exe = resolvedExecutable else { return }
        DispatchQueue.global(qos: .utility).async {
            let healthy = Self.mlxLMHealth(at: exe)
            DispatchQueue.main.async {
                self.mlxLMHealthy = healthy
            }
        }
    }

    /// Confirms the `optiq` package imports into the discovered Python environment.
    /// Only meaningful for OptiQ models (see `ModelProfile.requiresOptiQ`), which
    /// can't load without it. Off the main thread so the UI doesn't stall.
    func checkOptiQ() {
        guard let python = resolvePython() else {
            optiqHealthy = false
            return
        }
        DispatchQueue.global(qos: .utility).async {
            let healthy = Self.optiqHealthy(at: python)
            DispatchQueue.main.async {
                self.optiqHealthy = healthy
            }
        }
    }

    /// Confirms `tiktoken` imports into the discovered Python environment.
    /// Only meaningful for models with a remote-code tokenizer
    /// (`ModelProfile.requiresTrustRemoteCode` — the Qwen4 oQ-e/affine8 builds
    /// and some third-party converts), whose tokenizer code imports it. Off the
    /// main thread so the UI doesn't stall.
    func checkTiktoken() {
        guard let python = resolvePython() else {
            tiktokenHealthy = false
            return
        }
        DispatchQueue.global(qos: .utility).async {
            let healthy = Self.tiktokenHealthy(at: python)
            DispatchQueue.main.async {
                self.tiktokenHealthy = healthy
            }
        }
    }

    /// Probes for an oMLX runtime (a Python with `omlx` installed, via the
    /// user-configured path or the repo-local `.venv-omlx`). Sets
    /// `omlxRuntimeAvailable`; never blocks the MLX workflow. Also probes the
    /// CLI version in the background (Qwen4 needs oMLX ≥ 0.8.5 — see
    /// `omlxQwen4Warning`), guarded so quick successive checks never stack
    /// duplicate `--version` subprocesses.
    func checkOMLXRuntime() {
        let cli = resolveOMLXCLI()
        omlxRuntimeAvailable = cli != nil
        guard let cli, !Self.omlxProbeInFlight else { return }
        Self.omlxProbeInFlight = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var version: String?
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: cli)
            proc.arguments = ["--version"]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = Pipe()
            do {
                try proc.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                let raw = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                // "0.8.5" or "omlx 0.8.5" — take the last token, keep the
                // numeric prefix so "0.8.6rc1" compares as 0.8.6.
                let token = raw.split(separator: " ").last.map(String.init) ?? raw
                let numeric = String(token.prefix(while: { $0.isNumber || $0 == "." }))
                version = numeric.isEmpty ? nil : numeric
            } catch {
                version = nil
            }
            DispatchQueue.main.async {
                Self.omlxProbeInFlight = false
                self?.omlxVersion = version
            }
        }
    }

    /// The oMLX state directory (`OMLX_BASE_PATH`, API key, logs).
    static var omlxStateDir: String {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("MLXServer/omlx", isDirectory: true).path
    }

    // MARK: - Kaggle backend (remote GPU via a local adapter subprocess)

    /// The Kaggle state directory — shared by the app and the CLI (brief §5.1).
    static var kaggleStateDir: String {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("MLXServer/kaggle", isDirectory: true).path
    }

    /// The isolated Kaggle venv's Python (the adapter's interpreter).
    static var kaggleVenvPython: String { kaggleStateDir + "/venv/bin/python" }

    /// The mandatory AUP/privacy disclosure (brief §17). Shown before the first
    /// remote request; acknowledgment is persisted in `kaggleAUPAcknowledged`.
    static let kaggleAUPDisclosure = """
    Kaggle is external infrastructure. Before you continue, understand that:

    • Your source code, prompts, tool definitions and tool results are transmitted to and processed on Google Kaggle's servers (a private notebook session with internet access for model downloads).
    • Kaggle's Acceptable Use Policy prohibits server farming and activity unrelated to ML data science. Sustained use as a general-purpose remote coding API is subject to Kaggle's authorization and account-level enforcement.
    • For confidential repositories, you must confirm you are authorized to transmit the content to external infrastructure.
    • GPU time counts against your free weekly Kaggle quota; this app tracks it locally and can hard-stop at the cap you set.

    This feature is experimental and free-tier only. It is not a production API host.
    """

    /// Probes the Kaggle runtime: venv python + adapter package present, and the
    /// package imports cleanly (background, mirrors `checkOptiQ`). Never blocks
    /// the local backends.
    func checkKaggleRuntime() {
        let python = Self.kaggleVenvPython
        let runtime = Self.kaggleStateDir + "/runtime/kaggle_adapter/__main__.py"
        let installed = FileManager.default.isExecutableFile(atPath: python)
            && FileManager.default.fileExists(atPath: runtime)
        kaggleRuntimeAvailable = installed
        guard installed else {
            kaggleAdapterHealthy = false
            return
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: python)
            proc.arguments = ["-c", "import kaggle_adapter"]
            var env = ProcessInfo.processInfo.environment
            env["PYTHONPATH"] = Self.kaggleStateDir + "/runtime"
            proc.environment = env
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            var healthy = false
            do {
                try proc.run()
                proc.waitUntilExit()
                healthy = proc.terminationStatus == 0
            } catch {
                healthy = false
            }
            DispatchQueue.main.async { self?.kaggleAdapterHealthy = healthy }
        }
    }

    /// Writes the adapter's config (selected remote model + quota + transport
    /// defaults) into the shared state dir before launch. The adapter reads it
    /// at startup; the CLI writes the same shape.
    func writeKaggleConfig() {
        let config: [String: Any] = [
            "model": kaggleModel,
            "quota": ["weekly_gpu_hours": 30, "hard_stop": true],
            "transport": ["mode": "file_poll"]
        ]
        let dir = Self.kaggleStateDir
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: dir + "/config.json"))
        }
    }

    // MARK: - Kaggle GUI surface (manifest picker, status, install/connect)

    /// One remote-manifest entry. Separate from ModelOption/availableModels:
    /// these are upstream Transformers repos, never loaded locally.
    struct KaggleModel: Identifiable, Hashable {
        let repoID: String
        let displayName: String
        let params: String
        let tag: String
        let summary: String
        let maxContext: Int
        let minVRAMGB: Double
        let minGPUs: Int
        var id: String { repoID }
        var hfURL: URL { URL(string: "https://huggingface.co/\(repoID)")! }
    }

    /// Parsed `kaggle_adapter.status --json` — the SAME numbers the CLI prints
    /// (both come from QuotaTracker.summary), so GUI and CLI never disagree.
    struct KaggleStatus {
        var sessionState: String?
        var sessionModel: String?
        var gpuCount: Int?
        var kernelSessionID: Int?
        var usedHours: Double = 0
        var capHours: Double = 30
        var remainingHours: Double = 30
        var percentUsed: Double = 0
        var warnings: [Int] = []
        var exhausted = false
        var hardStop = true
        var streaming = false
        var claudeCodeAvailable = false
        var mock = false
        var lastSessionMinutes: Double?
        var lastRequestTokens: Int?
        var authConnected = false
        var authSource: String?
    }

    @Published private(set) var kaggleModels: [KaggleModel] = []
    @Published private(set) var kaggleStatus: KaggleStatus?
    @Published private(set) var kaggleInstallOutput: String = ""
    @Published private(set) var isKaggleInstalling = false
    private static var kaggleStatusProbeInFlight = false

    var selectedKaggleEntry: KaggleModel? {
        kaggleModels.first(where: { $0.repoID == kaggleModel }) ?? kaggleModels.first
    }

    /// Loads the remote manifest: state-dir copy first (installer-refreshable),
    /// then the copy bundled as an app resource.
    func loadKaggleManifest() {
        var path = Self.kaggleStateDir + "/manifests/models.json"
        if !FileManager.default.fileExists(atPath: path) {
            guard let res = Bundle.main.resourceURL?.path else { return }
            path = res + "/kaggle_adapter/manifests/models.json"
        }
        guard let data = FileManager.default.contents(atPath: path),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = json["models"] as? [[String: Any]] else { return }
        kaggleModels = models.compactMap { m in
            guard let repo = m["repoID"] as? String, let name = m["displayName"] as? String else { return nil }
            return KaggleModel(
                repoID: repo, displayName: name,
                params: m["params"] as? String ?? "",
                tag: m["tag"] as? String ?? "Chat",
                summary: m["summary"] as? String ?? "",
                maxContext: m["maxContext"] as? Int ?? 32768,
                minVRAMGB: (m["minVRAMGB"] as? NSNumber)?.doubleValue ?? 0,
                minGPUs: m["minGPUs"] as? Int ?? 1)
        }
        if !kaggleModels.contains(where: { $0.repoID == kaggleModel }), let first = kaggleModels.first {
            kaggleModel = first.repoID
        }
    }

    /// Polls the adapter's status via the venv Python (same code path as
    /// `kaggle.sh status`). Background + guarded; never blocks the UI.
    func refreshKaggleStatus() {
        loadKaggleManifest()
        let python = Self.kaggleVenvPython
        guard FileManager.default.isExecutableFile(atPath: python),
              !Self.kaggleStatusProbeInFlight else { return }
        Self.kaggleStatusProbeInFlight = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var status: KaggleStatus?
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: python)
            proc.arguments = ["-m", "kaggle_adapter.status", "--json", "--state", Self.kaggleStateDir]
            var env = ProcessInfo.processInfo.environment
            env["PYTHONPATH"] = Self.kaggleStateDir + "/runtime"
            proc.environment = env
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                if proc.terminationStatus == 0,
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    var s = KaggleStatus()
                    if let sess = json["session"] as? [String: Any] {
                        s.sessionState = sess["state"] as? String
                        s.sessionModel = sess["model"] as? String
                        s.gpuCount = sess["gpu_count"] as? Int
                        s.kernelSessionID = sess["kernel_session_id"] as? Int
                    }
                    if let q = json["quota"] as? [String: Any] {
                        s.usedHours = (q["used_hours"] as? NSNumber)?.doubleValue ?? 0
                        s.capHours = (q["cap_hours"] as? NSNumber)?.doubleValue ?? 30
                        s.remainingHours = (q["remaining_hours"] as? NSNumber)?.doubleValue ?? 0
                        s.percentUsed = (q["percent_used"] as? NSNumber)?.doubleValue ?? 0
                        s.warnings = q["warnings"] as? [Int] ?? []
                        s.exhausted = q["exhausted"] as? Bool ?? false
                        s.hardStop = q["hard_stop"] as? Bool ?? true
                        s.lastSessionMinutes = (q["last_session_minutes"] as? NSNumber)?.doubleValue
                        s.lastRequestTokens = q["last_request_tokens"] as? Int
                    }
                    if let a = json["auth"] as? [String: Any] {
                        s.authConnected = a["connected"] as? Bool ?? false
                        s.authSource = a["source"] as? String
                    }
                    status = s
                }
            } catch {
                status = nil
            }
            DispatchQueue.main.async {
                Self.kaggleStatusProbeInFlight = false
                self?.kaggleStatus = status
            }
        }
    }

    /// One-click install: runs the bundled adapter's installer with the managed
    /// Python (same install.py the CLI uses), streaming output to the panel.
    func installKaggle() {
        guard !isKaggleInstalling else { return }
        guard let python = resolvePython() else {
            kaggleInstallOutput = "Python not found — install Python 3 first.\n"
            return
        }
        guard let res = Bundle.main.resourceURL?.path,
              FileManager.default.fileExists(atPath: res + "/kaggle_adapter/install.py") else {
            kaggleInstallOutput = "Kaggle installer resource missing from the app bundle — reinstall the app.\n"
            return
        }
        isKaggleInstalling = true
        kaggleInstallOutput = ""
        appendKaggleInstall("$ \(python) -m kaggle_adapter.install setup --repo \(res) --state \(Self.kaggleStateDir)\n\n")
        var env = ProcessInfo.processInfo.environment
        env["PYTHONPATH"] = res
        runStreaming(executable: python,
                     arguments: ["-m", "kaggle_adapter.install", "setup", "--repo", res, "--state", Self.kaggleStateDir],
                     environment: env,
                     sink: { [weak self] in self?.appendKaggleInstall($0) },
                     completion: { [weak self] status in
            guard let self else { return }
            self.isKaggleInstalling = false
            self.appendKaggleInstall(status == 0 ? "\n[Kaggle runtime installed]\n" : "\n[install failed (status \(status))]\n")
            self.checkKaggleRuntime()
            self.refreshKaggleStatus()
        })
    }

    private func appendKaggleInstall(_ text: String) {
        kaggleInstallOutput += text
    }

    /// Stores a pasted KGAT token in the Keychain via the adapter's stdin path
    /// (the token never appears in argv). Returns success.
    func connectKaggle(token: String) -> Bool {
        guard let python = resolvePython() else { return false }
        let res = Bundle.main.resourceURL?.path ?? ""
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: python)
        proc.arguments = ["-m", "kaggle_adapter.auth", "set-token", "--state", Self.kaggleStateDir]
        var env = ProcessInfo.processInfo.environment
        env["PYTHONPATH"] = res + ":" + Self.kaggleStateDir + "/runtime"
        proc.environment = env
        let inPipe = Pipe(), outPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            inPipe.fileHandleForWriting.write((token + "\n").data(using: .utf8)!)
            inPipe.fileHandleForWriting.closeFile()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            let ok = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["ok"] as? Bool ?? false
            refreshKaggleStatus()
            return ok && proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    /// Guided browser OAuth via the official Kaggle CLI in the venv.
    func kaggleBrowserLogin() {
        let cli = Self.kaggleStateDir + "/venv/bin/kaggle"
        guard FileManager.default.isExecutableFile(atPath: cli) else {
            kaggleInstallOutput = "Kaggle CLI not found — install the runtime first.\n"
            return
        }
        appendKaggleInstall("$ \(cli) auth login\n\n")
        runStreaming(executable: cli, arguments: ["auth", "login"],
                     sink: { [weak self] in self?.appendKaggleInstall($0) },
                     completion: { [weak self] _ in
            // import the cached OAuth token into the Keychain
            guard let self, let python = self.resolvePython() else { return }
            let res = Bundle.main.resourceURL?.path ?? ""
            var env = ProcessInfo.processInfo.environment
            env["PYTHONPATH"] = res + ":" + Self.kaggleStateDir + "/runtime"
            _ = Self.runTool(python, ["-m", "kaggle_adapter.auth", "import", "--state", Self.kaggleStateDir], environment: env)
            self.refreshKaggleStatus()
        })
    }

    /// Resolves the `omlx` CLI (nil if none — install via Homebrew/DMG).
    func resolveOMLXCLI() -> String? {
        var candidates: [String] = []
        if !omlxCLIPath.isEmpty {
            candidates.append(omlxCLIPath)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        candidates += [
            home + "/.omlx/bin/omlx",
            "/opt/homebrew/bin/omlx",
            "/usr/local/bin/omlx"
        ]
        for c in candidates where FileManager.default.isExecutableFile(atPath: c) {
            return c
        }
        return nil
    }

    /// Returns the oMLX API key, generating and persisting it (0600) once so
    /// client configs stay valid across starts.
    func omlxAPIKeyOrCreate() -> String {
        let keyPath = Self.omlxStateDir + "/api_key"
        if let existing = try? String(contentsOfFile: keyPath, encoding: .utf8),
           !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return existing.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let key = "sk-omlx-" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        try? FileManager.default.createDirectory(atPath: Self.omlxStateDir, withIntermediateDirectories: true)
        try? key.write(toFile: keyPath, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyPath)
        return key
    }

    /// Re-resolves the HuggingFace `hf` CLI (nil if not installed).
    func checkHF() {
        hfPath = Self.findHF()
    }

    /// Re-resolves the Python interpreter (nil if none found). Everything here —
    /// mlx-lm, the `hf` CLI, and the server itself — runs on Python, so this is
    /// the base prerequisite the install buttons depend on.
    func checkPython() {
        pythonPath = Self.findPython(executableOverride: executablePath)
    }

    /// Re-runs every prerequisite check (mlx-lm binary, model cache, OpenCode CLI,
    /// and OpenCode config) in one go, so "Check status" can re-verify readiness
    /// after the user installs a missing piece.
    func checkAllPrerequisites() {
        refreshExecutableResolution()
        checkModelCached()
        checkOpenCode()
        checkOpenCodeConfig()
        checkClaudeCode()
        checkLitellm()
        checkHF()
        checkPython()
        checkPortConflicts()
        checkMLXLM()
        checkOptiQ()
        checkTiktoken()
        checkOMLXRuntime()
        checkKaggleRuntime()
        if backend == .kaggle { refreshKaggleStatus() }
    }

    /// Whether every prerequisite is met: mlx-lm installed, the selected model
    /// downloaded, OpenCode installed + configured, and Claude Code installed +
    /// runnable with its bridge profile and the LiteLLM bridge config written.
    var isReady: Bool {
        resolvedExecutable != nil &&
        mlxLMHealthy == true &&
        (!selectedModel.profile.requiresOptiQ || optiqHealthy) &&
        (!selectedModel.profile.requiresTrustRemoteCode || tiktokenHealthy) &&
        pythonPath != nil &&
        hfPath != nil &&
        modelCached == true &&
        openCodePath != nil &&
        openCodeConfigStatus == .configured &&
        claudeCodePath != nil &&
        claudeCodeVersion != nil &&
        claudeCodeProfileWritten &&
        litellmPath != nil &&
        litellmVersion != nil &&
        litellmConfigWritten
    }

    /// The prerequisite names still missing (empty when `isReady`).
    var missingPrerequisites: [String] {
        var missing: [String] = []
        if pythonPath == nil { missing.append("Python 3") }
        if resolvedExecutable == nil {
            missing.append("mlx-lm")
        } else if !mlxLMHealthy {
            missing.append("mlx-lm (broken)")
        }
        if selectedModel.profile.requiresOptiQ && !optiqHealthy {
            missing.append("mlx-optiq")
        }
        if hfPath == nil { missing.append("Hugging Face CLI (hf)") }
        if modelCached != true { missing.append("model files") }
        if openCodePath == nil { missing.append("OpenCode") }
        if openCodeConfigStatus != .configured { missing.append("OpenCode config") }
        if claudeCodePath == nil {
            missing.append("Claude Code")
        } else if claudeCodeVersion == nil {
            missing.append("Claude Code (broken)")
        }
        if !claudeCodeProfileWritten { missing.append("Claude Code profile") }
        if litellmPath == nil {
            missing.append("LiteLLM")
        } else if litellmVersion == nil {
            missing.append("LiteLLM (broken)")
        }
        if !litellmConfigWritten { missing.append("LiteLLM config") }
        return missing
    }

    /// Ordered, guided view of every prerequisite still missing, each with a
    /// one-line "what to do" hint. Drives the startup banner so a fresh machine
    /// sees a path to a working setup, not just a bare list of names.
    var setupGuide: [SetupStep] {
        var steps: [SetupStep] = []
        if pythonPath == nil {
            steps.append(.init(title: "Python 3",
                               hint: "Install it — xcode-select --install, or brew install python@3.12 (see “How to install Python”).",
                               optional: false))
        }
        if resolvedExecutable == nil {
            steps.append(.init(title: "mlx-lm (mlx_lm.server)",
                               hint: "Click Install in Requirements — runs pip install mlx-lm.",
                               optional: false))
        } else if !mlxLMHealthy {
            steps.append(.init(title: "mlx-lm (broken)",
                               hint: "Click Repair in Requirements to reinstall and clear the dependency conflict.",
                               optional: false))
        }
        if selectedModel.profile.requiresOptiQ && !optiqHealthy {
            steps.append(.init(title: "mlx-optiq",
                               hint: "Click Install in Requirements — installs the mlx-optiq runtime this OptiQ model needs.",
                               optional: false))
        }
        if selectedModel.profile.requiresTrustRemoteCode && !tiktokenHealthy {
            steps.append(.init(title: "tiktoken",
                               hint: "Click Install in Requirements — this model's remote-code tokenizer needs the tiktoken package.",
                               optional: false))
        }
        if !omlxRuntimeAvailable {
            steps.append(.init(title: "oMLX (optional backend)",
                               hint: "Click Install in Requirements — installs oMLX via Homebrew (or the DMG from github.com/jundot/omlx/releases).",
                               optional: true))
        }
        if hfPath == nil {
            steps.append(.init(title: "Hugging Face CLI (hf)",
                               hint: "Click Install in Requirements. No Hugging Face account is needed.",
                               optional: false))
        }
        if modelCached != true {
            steps.append(.init(title: "Model files",
                               hint: "Click Download in Requirements to fetch the selected model.",
                               optional: false))
        }
        if openCodePath == nil {
            steps.append(.init(title: "OpenCode",
                               hint: "Install it — curl -fsSL https://opencode.ai/install | bash (see “How to install OpenCode”).",
                               optional: false))
        }
        if openCodeConfigStatus != .configured {
            steps.append(.init(title: "OpenCode config",
                               hint: "Click Set up in Integrations to point OpenCode at the server.",
                               optional: false))
        }
        if claudeCodePath == nil {
            steps.append(.init(title: "Claude Code",
                               hint: "Install it — curl -fsSL https://claude.ai/install.sh | bash (see “How to install Claude Code”).",
                               optional: true))
        } else if claudeCodeVersion == nil {
            steps.append(.init(title: "Claude Code (broken)",
                               hint: "Reinstall — curl -fsSL https://claude.ai/install.sh | bash.",
                               optional: true))
        }
        if !claudeCodeProfileWritten {
            steps.append(.init(title: "Claude Code profile",
                               hint: "Click Set up in Integrations to write the bridge profile.",
                               optional: true))
        }
        if litellmPath == nil {
            steps.append(.init(title: "LiteLLM",
                               hint: "Click Install in Integrations — installs into its own venv.",
                               optional: true))
        } else if litellmVersion == nil {
            steps.append(.init(title: "LiteLLM (broken)",
                               hint: "Click Repair in Integrations.",
                               optional: true))
        }
        if !litellmConfigWritten {
            steps.append(.init(title: "LiteLLM config",
                               hint: "Click Set up in Integrations to write the bridge config.",
                               optional: true))
        }
        return steps
    }

    /// Warns if the MLX server or bridge port is already taken by another process
    /// (ignoring the app's own running server/bridge). Call before starting.
    func checkPortConflicts() {
        var conflicts: [String] = []
        let serverLabel = backend == .mlx ? "MLX server" : "oMLX server"
        if isExternalPortInUse(activePort) { conflicts.append("\(activePort) (\(serverLabel))") }
        if isExternalPortInUse(bridgePort) { conflicts.append("\(bridgePort) (LiteLLM bridge)") }
        portConflictMessage = conflicts.isEmpty
            ? nil
            : "Port already in use: " + conflicts.joined(separator: ", ") + " — change it in Advanced."
    }

    /// Whether `port` is listened on by a process other than the app's own.
    private func isExternalPortInUse(_ port: Int) -> Bool {
        let output = Self.runTool("/usr/sbin/lsof", ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-t"])
        let pids = output.split(separator: "\n").compactMap { Int32($0) }
        let ours: Set<pid_t> = Set([process?.processIdentifier, bridgeProcess?.processIdentifier].compactMap { $0 })
        return pids.contains { !ours.contains($0) }
    }

    /// Installs `mlx-lm` (plus the `uvicorn`/`fastapi` its server needs, and
    /// `tiktoken` for the Qwen4 remote-code tokenizers) into the
    /// discovered Python environment, streaming output to `installOutput`.
    func installMLX() {
        guard !isInstalling else { return }
        guard let python = Self.findPython(executableOverride: executablePath) else {
            installOutput = "Could not find a Python interpreter to install into.\n"
            return
        }
        isInstalling = true
        installOutput = ""
        appendInstallOutput("$ \(python) -m pip install --upgrade mlx-lm uvicorn fastapi tiktoken huggingface_hub 'brotli>=1.2.0'\n\n")
        runStreaming(executable: python,
                     arguments: ["-m", "pip", "install", "--upgrade", "mlx-lm", "uvicorn", "fastapi", "tiktoken", "huggingface_hub", "brotli>=1.2.0"],
                     sink: { [weak self] in self?.appendInstallOutput($0) },
                     completion: { [weak self] status in
            guard let self else { return }
            self.isInstalling = false
            self.appendInstallOutput(status == 0 ? "\n[mlx-lm installed]\n" : "\n[install failed (status \(status))]\n")
            self.refreshExecutableResolution()
            self.checkMLXLM()
        })
    }

    /// Installs `mlx-optiq` — the second runtime that registers the OptiQ
    /// architecture + MTP sidecar that stock `mlx_lm.server` can't load — into
    /// the discovered Python environment, streaming output to `installOutput`.
    /// Only needed for the OptiQ models in the picker (see `requiresOptiQ`).
    func installOptiQ() {
        guard !isInstalling else { return }
        guard let python = Self.findPython(executableOverride: executablePath) else {
            installOutput = "Could not find a Python interpreter to install into.\n"
            return
        }
        isInstalling = true
        installOutput = ""
        appendInstallOutput("$ \(python) -m pip install --upgrade mlx-optiq\n\n")
        runStreaming(executable: python,
                     arguments: ["-m", "pip", "install", "--upgrade", "mlx-optiq"],
                     sink: { [weak self] in self?.appendInstallOutput($0) },
                     completion: { [weak self] status in
            guard let self else { return }
            self.isInstalling = false
            self.appendInstallOutput(status == 0 ? "\n[mlx-optiq installed]\n" : "\n[install failed (status \(status))]\n")
            self.checkOptiQ()
        })
    }

    /// Installs `tiktoken` into the discovered Python environment — needed by
    /// the Qwen4 oQ-e/affine8 remote-code tokenizers. Streams output to
    /// `installOutput`, same as the other one-click installers.
    func installTiktoken() {
        guard !isInstalling else { return }
        guard let python = Self.findPython(executableOverride: executablePath) else {
            installOutput = "Could not find a Python interpreter to install into.\n"
            return
        }
        isInstalling = true
        installOutput = ""
        appendInstallOutput("$ \(python) -m pip install --upgrade tiktoken\n\n")
        runStreaming(executable: python,
                     arguments: ["-m", "pip", "install", "--upgrade", "tiktoken"],
                     sink: { [weak self] in self?.appendInstallOutput($0) },
                     completion: { [weak self] status in
            guard let self else { return }
            self.isInstalling = false
            self.appendInstallOutput(status == 0 ? "\n[tiktoken installed]\n" : "\n[install failed (status \(status))]\n")
            self.checkTiktoken()
        })
    }

    /// Installs `huggingface_hub` (which provides the `hf` download CLI) into the
    /// discovered Python environment, streaming output to `installOutput`.
    func installHF() {
        guard !isInstalling else { return }
        guard let python = Self.findPython(executableOverride: executablePath) else {
            installOutput = "Could not find a Python interpreter to install into.\n"
            return
        }
        isInstalling = true
        installOutput = ""
        appendInstallOutput("$ \(python) -m pip install --upgrade huggingface_hub 'brotli>=1.2.0'\n\n")
        runStreaming(executable: python,
                     arguments: ["-m", "pip", "install", "--upgrade", "huggingface_hub", "brotli>=1.2.0"],
                     sink: { [weak self] in self?.appendInstallOutput($0) },
                     completion: { [weak self] status in
            guard let self else { return }
            self.isInstalling = false
            self.appendInstallOutput(status == 0 ? "\n[huggingface_hub (hf) installed]\n" : "\n[install failed (status \(status))]\n")
            self.checkHF()
        })
    }

    /// Installs oMLX (the second inference backend) via Homebrew, streaming
    /// output to `installOutput`. oMLX is optional — only needed for the oMLX
    /// backend; the MLX workflow never depends on it.
    func installOMLX() {
        guard !isInstalling else { return }
        isInstalling = true
        installOutput = ""
        appendInstallOutput("$ brew tap jundot/omlx && brew install jundot/omlx/omlx\n\n")
        runStreaming(executable: "/bin/bash",
                     arguments: ["-lc", "brew tap jundot/omlx https://github.com/jundot/omlx && brew install jundot/omlx/omlx"],
                     sink: { [weak self] in self?.appendInstallOutput($0) },
                     completion: { [weak self] status in
            guard let self else { return }
            self.isInstalling = false
            self.appendInstallOutput(status == 0 ? "\n[oMLX installed]\n" : "\n[oMLX install failed (status \(status)) — install the DMG from https://github.com/jundot/omlx/releases]\n")
            self.checkOMLXRuntime()
        })
    }

    /// Downloads the currently-selected model into the local HuggingFace cache,
    /// reporting byte-level progress to `downloadProgress` while it runs. On a
    /// failed or stalled download (e.g. a dropped connection) it auto-retries a
    /// few times, counting down between attempts, then hands back to the manual
    /// "Retry download" button once those are exhausted.
    func downloadModel() {
        guard !isInstalling else { return }
        downloadRetryCount = 0
        downloadRetrySecondsRemaining = 0
        installOutput = ""
        performDownload()
    }

    /// Skips the retry countdown and starts the next download attempt immediately.
    func retryNow() {
        downloadRetryTask?.cancel()
        downloadRetryTask = nil
        downloadRetrySecondsRemaining = 0
        performDownload()
    }

    /// Stops an in-flight download (or cancels a pending auto-retry) and returns
    /// to the manual "Retry download" button, so a hung download never traps the
    /// user with no way out.
    func cancelDownload() {
        downloadCancelled = true
        downloadRetryTask?.cancel()
        downloadRetryTask = nil
        downloadPollTask?.cancel()
        downloadPollTask = nil
        if let proc = downloadProcess {
            proc.terminate() // SIGTERM
            let pid = proc.processIdentifier
            // Escalate to SIGKILL if it ignores SIGTERM.
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
            }
        }
        downloadProcess = nil
        downloadRetryCount = 0
        downloadRetrySecondsRemaining = 0
        downloadProgress = nil
        downloadTotalBytes = nil
        downloadBytes = 0
        isInstalling = false
        appendInstallOutput("\n[Download stopped]\n")
        checkModelCached()
    }

    /// Starts (or restarts) the `hf download` subprocess and the progress poll.
    /// `isInstalling` is already true here on retries, so the panel stays in
    /// "downloading" while the countdown runs. `hf` resumes partial downloads, so
    /// each attempt continues from the bytes already on disk rather than restarting.
    private func performDownload() {
        guard downloadProcess == nil else { return } // never stack two downloads
        guard let hf = Self.findHF() else {
            installOutput = "Download tool (`hf`) not found. Install mlx-lm first — it bundles huggingface_hub.\n"
            isInstalling = false
            return
        }
        downloadCancelled = false
        isInstalling = true
        downloadProgress = 0
        downloadTotalBytes = nil
        downloadBytes = 0
        let repo = selectedModel.repoID
        appendInstallOutput("\n$ \(hf) download \(repo)\n\n")

        let blobsDir = Self.hfHubDir() + "/models--" + repo.replacingOccurrences(of: "/", with: "--") + "/blobs"

        // Poll the cache's blobs directory to turn bytes-on-disk into a real
        // percentage, instead of trying to parse the CLI's animated progress bar.
        // Also watches for a stalled download (no new bytes for a while) and kills
        // the hung process so the retry logic can take over.
        downloadPollTask = Task { [weak self] in
            guard let self else { return }
            let total = await Self.totalDownloadSize(repoID: repo)
            await MainActor.run { self.downloadTotalBytes = total }
            var lastBytes: Int64 = -1
            var lastProgress = Date()
            while !Task.isCancelled {
                let bytes = Self.directorySize(atPath: blobsDir)
                let fraction: Double?
                if let total = total, total > 0 {
                    fraction = min(1.0, Double(bytes) / Double(total))
                } else {
                    fraction = nil
                }
                await MainActor.run {
                    self.downloadBytes = bytes
                    self.downloadProgress = fraction
                }
                if bytes != lastBytes {
                    lastBytes = bytes
                    lastProgress = Date()
                }
                let finished = total.map { bytes >= $0 } ?? false
                if !finished && Date().timeIntervalSince(lastProgress) > Self.downloadStallTimeoutSeconds {
                    await MainActor.run { self.killStalledDownload() }
                    return
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }

        // Disable hf_xet's Xet backend: its CAS reconstruction API hangs on
        // anonymous downloads (established sockets, zero bytes — see the xet logs),
        // while the classic LFS path downloads and resumes cleanly. Verified:
        // Xet = 0 bytes in 30s, classic = ~2–3 MB/s sustained.
        downloadProcess = runStreaming(executable: hf,
                                       arguments: ["download", repo],
                                       environment: ["HF_HUB_DISABLE_XET": "1"],
                                       sink: { [weak self] in self?.appendInstallOutput($0) },
                                       completion: { [weak self] status in
            self?.handleDownloadCompletion(status: status)
        })
    }

    /// Called when `hf download` exits (or is killed). Success clears the retry
    /// state; failure schedules the next auto-retry.
    private func handleDownloadCompletion(status: Int32) {
        downloadProcess = nil
        downloadPollTask?.cancel()
        downloadPollTask = nil

        // The user cancelled it: nothing to retry.
        if downloadCancelled {
            downloadCancelled = false
            return
        }

        if status == 0 {
            downloadRetryCount = 0
            downloadRetrySecondsRemaining = 0
            isInstalling = false
            downloadProgress = nil
            downloadTotalBytes = nil
            downloadBytes = 0
            appendInstallOutput("\n[Model downloaded]\n")
            checkModelCached()
        } else {
            appendInstallOutput("\n[download failed (status \(status))]\n")
            scheduleDownloadRetry()
        }
    }

    /// A stalled download (dropped connection) — kill the hung `hf` process so it
    /// fails and the retry logic can take over.
    private func killStalledDownload() {
        guard let proc = downloadProcess else { return }
        appendInstallOutput("\n[Download stalled — no progress for \(Int(Self.downloadStallTimeoutSeconds))s, stopping it]\n")
        proc.terminate() // SIGTERM
        let pid = proc.processIdentifier
        // Escalate to SIGKILL if it ignores SIGTERM.
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
            if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
        }
    }

    /// Schedules the next auto-retry (with a countdown), or gives up once the max
    /// number of attempts is reached.
    private func scheduleDownloadRetry() {
        guard downloadRetryCount < Self.maxDownloadRetries else {
            // Exhausted auto-retries: hand back to the manual "Retry download" button.
            downloadRetryTask?.cancel()
            downloadRetryTask = nil
            downloadRetrySecondsRemaining = 0
            isInstalling = false
            downloadProgress = nil
            downloadTotalBytes = nil
            downloadBytes = 0
            appendInstallOutput("\n[Download failed after \(Self.maxDownloadRetries) attempts — check your connection and click Retry download]\n")
            checkModelCached()
            return
        }
        downloadRetryCount += 1
        downloadRetrySecondsRemaining = Self.downloadRetryDelaySeconds
        appendInstallOutput("\n[Download failed — retrying in \(Self.downloadRetryDelaySeconds)s (attempt \(downloadRetryCount + 1) of \(Self.maxDownloadRetries))]\n")

        downloadRetryTask?.cancel()
        downloadRetryTask = Task { [weak self] in
            guard let self else { return }
            for _ in 0..<Self.downloadRetryDelaySeconds {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                await MainActor.run {
                    if self.downloadRetrySecondsRemaining > 0 { self.downloadRetrySecondsRemaining -= 1 }
                }
            }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self.downloadRetryTask = nil
                self.performDownload()
            }
        }
    }

    private func appendInstallOutput(_ text: String) {
        installOutput.append(text)
        if installOutput.count > 200_000 {
            installOutput = String(installOutput.suffix(100_000))
        }
    }

    /// Runs a subprocess, streaming stdout/stderr into `sink` on the main actor
    /// and reporting the exit status to `completion`.
    @discardableResult
    private func runStreaming(executable: String,
                              arguments: [String],
                              environment: [String: String]? = nil,
                              sink: @escaping (String) -> Void,
                              completion: @escaping (Int32) -> Void) -> Process? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        if let environment {
            var env = ProcessInfo.processInfo.environment
            for (key, value) in environment { env[key] = value }
            proc.environment = env
        }
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        outPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if let text = String(data: data, encoding: .utf8), !text.isEmpty {
                DispatchQueue.main.async { sink(text) }
            }
        }
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if let text = String(data: data, encoding: .utf8), !text.isEmpty {
                DispatchQueue.main.async { sink(text) }
            }
        }
        proc.terminationHandler = { finished in
            DispatchQueue.main.async { completion(finished.terminationStatus) }
        }
        do {
            try proc.run()
            return proc
        } catch {
            DispatchQueue.main.async {
                sink("\nFailed to launch: \(error.localizedDescription)\n")
                completion(-1)
            }
            return nil
        }
    }

    // MARK: - Integrations

    /// Path to OpenCode's global config file.
    func openCodeConfigPath() -> String {
        FileManager.default.homeDirectoryForCurrentUser.path + "/.config/opencode/opencode.jsonc"
    }

    /// Folder containing OpenCode's config file (used for "Show in Finder").
    var configFolderPath: String {
        (openCodeConfigPath() as NSString).deletingLastPathComponent
    }

    /// Re-checks the OpenCode config file. Because the config is port-specific,
    /// this verifies the file actually points at the *current* port (and reports
    /// a stale port as a mismatch rather than "configured"), so a manual or
    /// automatic setup is never treated as done unless it aligns with the server.
    /// Only the app's own `mlx` provider entry is inspected: the user's other
    /// providers may legitimately point at other local ports (an OAuth proxy,
    /// another server), and a whole-file scan would misread those as the MLX
    /// port — a mismatch no "Update" could ever clear.
    func checkOpenCodeConfig() {
        let path = openCodeConfigPath()
        let config = Self.existingOpenCodeConfig(at: path)
        if let entry = Self.mlxProviderEntry(in: config) {
            let settings = entry["settings"] as? [String: Any] ?? entry["options"] as? [String: Any]
            let baseURL = settings?["baseURL"] as? String ?? ""
            if let found = Self.portReferenced(in: baseURL) {
                openCodeConfigStatus = found == activePort ? .configured : .portMismatch(foundPort: found)
            } else {
                openCodeConfigStatus = .notConfigured
            }
            return
        }
        // No `mlx` entry (or an unparseable file, e.g. JSONC with comments):
        // fall back to the legacy whole-file scan so a hand-written config that
        // points at the server is still detected.
        guard let contents = try? String(contentsOfFile: path, encoding: .utf8),
              let found = Self.portReferenced(in: contents) else {
            openCodeConfigStatus = .notConfigured
            return
        }
        openCodeConfigStatus = found == activePort ? .configured : .portMismatch(foundPort: found)
    }

    /// The app's own `mlx` provider entry from a parsed OpenCode config, in
    /// either shape: v2 `providers.mlx` or v1 `provider.mlx`. nil when absent.
    private static func mlxProviderEntry(in config: [String: Any]) -> [String: Any]? {
        (config["providers"] as? [String: Any])?["mlx"] as? [String: Any]
            ?? (config["provider"] as? [String: Any])?["mlx"] as? [String: Any]
    }

    /// Extracts the `127.0.0.1:<port>/v1` (or `localhost:<port>/v1`) port that a
    /// config file's `baseURL` points at, if any.
    private static func portReferenced(in text: String) -> Int? {
        let pattern = #"(?:127\.0\.0\.1|localhost):(\d+)/v1"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let portRange = Range(match.range(at: 1), in: text),
              let found = Int(text[portRange]) else {
            return nil
        }
        return found
    }

    /// Extracts the first `127.0.0.1:<port>` / `localhost:<port>` from `text`,
    /// with or without a trailing `/v1`. Used for config files that embed the
    /// port in an `api_base` or `ANTHROPIC_BASE_URL` line.
    private static func firstHostPort(in text: String) -> Int? {
        let pattern = #"(?:127\.0\.0\.1|localhost):(\d+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let portRange = Range(match.range(at: 1), in: text),
              let found = Int(text[portRange]) else {
            return nil
        }
        return found
    }

    /// True when the config/profile at `path` exists but points at a different
    /// `host:port` than `port` (stale after a port change). False when missing,
    /// matching, or unparseable.
    private static func configPortMismatch(atPath path: String, port: Int) -> Bool {
        guard let contents = try? String(contentsOfFile: path, encoding: .utf8),
              let found = firstHostPort(in: contents) else {
            return false
        }
        return found != port
    }

    /// Re-resolves the OpenCode CLI (nil if not installed). The probe runs off
    /// the main thread — resolving can shell out to a login shell — so opening
    /// the panel never stalls; the path fills in a moment later.
    func checkOpenCode() {
        guard !Self.openCodeProbeInFlight else { return }
        Self.openCodeProbeInFlight = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let path = Self.resolveOpenCode()
            let major = path.flatMap { Self.openCodeVersion(at: $0)?.major }
            DispatchQueue.main.async {
                Self.openCodeProbeInFlight = false
                guard let self else { return }
                self.openCodePath = path
                if path == nil {
                    // Binary no longer resolvable: forget the last major rather
                    // than writing a config for a version that isn't installed.
                    self.openCodeMajor = nil
                } else if let major {
                    self.openCodeMajor = major
                }
                // A nil from a transient re-probe failure intentionally keeps the
                // last known major, so "Check status" can't downgrade a known-v2
                // install to the destructive unknown-version fallback.
            }
        }
    }

    /// Synchronously re-resolves the installed OpenCode major so an imminent
    /// config write reflects the *current* install rather than a stale async
    /// probe. This makes the app self-correct when OpenCode is upgraded (or
    /// first installed) while the app is running, and when the launch-time
    /// probe hasn't resolved yet. Fast in the common case (`--version` against
    /// a known path); only falls back to a login-shell lookup if OpenCode isn't
    /// in a known location.
    private func refreshOpenCodeMajor() {
        guard let path = Self.resolveOpenCode() else {
            openCodeMajor = nil
            return
        }
        if let major = Self.openCodeVersion(at: path)?.major {
            openCodeMajor = major
        }
        // A nil parse keeps the last known major (same rule as checkOpenCode).
    }

    // MARK: - Claude Code (separate profile via the LiteLLM bridge)

    /// Path to Claude Code's env profile (sourced by the `claude-local` /
    /// `claude-mlx` shell alias). Separate from OpenCode's config because Claude
    /// Code speaks the Anthropic API and reaches the model through the LiteLLM
    /// bridge rather than the OpenAI endpoint directly.
    func claudeCodeEnvPath() -> String {
        Self.claudeCodeEnvFilePath()
    }

    /// Folder containing Claude Code's env profile (for "Show in Finder").
    var claudeCodeEnvFolderPath: String {
        (Self.claudeCodeEnvFilePath() as NSString).deletingLastPathComponent
    }

    private static func claudeCodeEnvFilePath() -> String {
        FileManager.default.homeDirectoryForCurrentUser.path + "/.config/mlx-local/claude-code.env"
    }

    /// Re-resolves the Claude Code CLI, confirms it runs (`--version`), and
    /// re-checks whether its env profile exists. The profile/exists checks are
    /// cheap file reads and stay synchronous; the path resolution + `--version`
    /// subprocess (a cold Node start) runs off the main thread so the panel
    /// doesn't stall on open.
    func checkClaudeCode() {
        claudeCodeProfileWritten = FileManager.default.fileExists(atPath: Self.claudeCodeEnvFilePath())
        claudeCodeProfilePortMismatch = Self.configPortMismatch(atPath: Self.claudeCodeEnvFilePath(), port: bridgePort)
        guard !Self.claudeCodeProbeInFlight else { return }
        Self.claudeCodeProbeInFlight = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let path = Self.resolveClaudeCode()
            let version = path.flatMap { Self.claudeVersion(at: $0) }
            DispatchQueue.main.async {
                Self.claudeCodeProbeInFlight = false
                guard let self else { return }
                self.claudeCodePath = path
                self.claudeCodeVersion = version
            }
        }
    }

    /// Lightweight re-check of just the profile's bridge port (no subprocess) —
    /// used when the bridge port changes so the UI flags a stale profile fast.
    func checkClaudeCodeProfilePort() {
        claudeCodeProfilePortMismatch = Self.configPortMismatch(atPath: Self.claudeCodeEnvFilePath(), port: bridgePort)
    }

    /// The Claude Code env profile. Points `claude` at the LiteLLM bridge, which
    /// translates Anthropic → OpenAI to reach the MLX server on its configured port.
    var claudeCodeConfigText: String {
        """
        # Claude Code → local MLX model via the LiteLLM bridge.
        # Sourced by the `claude-local` / `claude-mlx` shell alias (see ~/.bashrc),
        # or by `source`-ing this file before running `claude`.
        # Prerequisites: the MLX server (\(port)) AND the LiteLLM bridge (\(bridgePort))
        # running — the app starts the bridge automatically with the server.
        export ANTHROPIC_BASE_URL="http://127.0.0.1:\(bridgePort)"
        export ANTHROPIC_AUTH_TOKEN="sk-local-claude"
        export ANTHROPIC_MODEL="default_model"
        export ANTHROPIC_DEFAULT_OPUS_MODEL="default_model"
        export ANTHROPIC_DEFAULT_SONNET_MODEL="default_model"
        export ANTHROPIC_DEFAULT_HAIKU_MODEL="default_model"
        export CLAUDE_CODE_SUBAGENT_MODEL="default_model"
        export CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS=1
        # "default_model" isn't a Claude model ID, so Claude Code can't resolve its
        # context window: it warns and assumes 200k. Tell it the chosen context
        # window (the Context setting) so auto-compact fires at the right size.
        export CLAUDE_CODE_MAX_CONTEXT_TOKENS=\(effectiveContextLength)
        # Claude Code sends max_tokens: 32000 on every request, overriding the
        # server's --max-tokens default. Cap it here (client-side) to the app's
        # Max tokens so a long reply can't balloon the history and OOM Metal.
        export CLAUDE_CODE_MAX_OUTPUT_TOKENS=\(maxTokens)
        export MAX_THINKING_TOKENS=0
        """
    }

    /// Writes the Claude Code env profile (backing up any existing file first).
    func writeClaudeCodeConfig() {
        let path = claudeCodeEnvPath()
        let dir = (path as NSString).deletingLastPathComponent
        do {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

            if FileManager.default.fileExists(atPath: path) {
                let df = DateFormatter()
                df.dateFormat = "yyyyMMdd-HHmmss"
                let backup = path + ".bak-" + df.string(from: Date())
                try FileManager.default.moveItem(atPath: path, toPath: backup)
                setupMessage = "Backed up existing Claude Code profile to \(backup)\n"
            } else {
                setupMessage = ""
            }

            try claudeCodeConfigText.write(toFile: path, atomically: true, encoding: .utf8)
            setupMessage += "Wrote \(path)\n"
            checkClaudeCode()
        } catch {
            setupMessage = "Failed to write Claude Code profile: \(error.localizedDescription)\n"
        }
    }

    /// Re-writes the Claude Code env profile in place when it already exists, so a
    /// model change keeps `CLAUDE_CODE_MAX_CONTEXT_TOKENS` in sync with the selected
    /// model. Does nothing if the profile hasn't been set up yet.
    func autoSyncClaudeCodeConfig() {
        guard claudeCodeProfileWritten else { return }
        let path = claudeCodeEnvPath()
        do {
            try claudeCodeConfigText.write(toFile: path, atomically: true, encoding: .utf8)
            checkClaudeCode()
        } catch {
            // Non-fatal: a stale value persists until the next "Set up".
        }
    }

    // MARK: - LiteLLM bridge (Claude Code needs it; written here so repo-less users get it too)

    /// Path to the LiteLLM bridge config the app writes for Claude Code.
    func litellmConfigPath() -> String {
        Self.litellmConfigFilePath()
    }

    /// Folder containing the LiteLLM bridge config (for "Show in Finder").
    var litellmConfigFolderPath: String {
        (Self.litellmConfigFilePath() as NSString).deletingLastPathComponent
    }

    private static func litellmConfigFilePath() -> String {
        FileManager.default.homeDirectoryForCurrentUser.path + "/.config/mlx-local/litellm-mlx.yaml"
    }

    /// Re-resolves the `litellm` CLI and re-checks whether the bridge config
    /// exists. The config-file checks are cheap and stay synchronous; the path
    /// resolution + `litellm --version` (a cold Python import) run off the main
    /// thread so opening the panel doesn't stall.
    func checkLitellm() {
        litellmConfigWritten = FileManager.default.fileExists(atPath: Self.litellmConfigFilePath())
        litellmConfigPortMismatch = Self.configPortMismatch(atPath: Self.litellmConfigFilePath(), port: port)
        guard !Self.litellmProbeInFlight else { return }
        Self.litellmProbeInFlight = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let path = Self.resolveLitellm()
            let version = path.flatMap { Self.litellmVersion(at: $0) }
            DispatchQueue.main.async {
                Self.litellmProbeInFlight = false
                guard let self else { return }
                self.litellmPath = path
                self.litellmVersion = version
            }
        }
    }

    /// Lightweight re-check of just the bridge config's MLX port (no subprocess)
    /// — used when the MLX port changes so the UI flags a stale config fast.
    func checkLitellmConfigPort() {
        litellmConfigPortMismatch = Self.configPortMismatch(atPath: Self.litellmConfigFilePath(), port: port)
    }

    /// The LiteLLM bridge config. Maps `default_model` to the MLX server's OpenAI
    /// endpoint so Claude Code (Anthropic API) can reach the local model.
    var litellmConfigText: String {
        let apiKey = backend.requiresAPIKey ? omlxAPIKeyOrCreate() : "sk-no-key-needed"
        return """
        # LiteLLM bridge: Anthropic Messages API (/v1/messages) -> MLX-LM OpenAI API.
        # Written and auto-started by MLX Server when you click "Start Server" —
        # you don't need to launch this proxy yourself.

        model_list:
          - model_name: default_model
            litellm_params:
              model: custom_openai/\(apiModelID)
              api_base: http://127.0.0.1:\(activePort)/v1
              api_key: \(apiKey)

        litellm_settings:
          drop_params: true

        general_settings:
          master_key: sk-local-claude
        """
    }

    /// Writes the LiteLLM bridge config (backing up any existing file first).
    func writeLitellmConfig() {
        let path = litellmConfigPath()
        let dir = (path as NSString).deletingLastPathComponent
        do {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

            if FileManager.default.fileExists(atPath: path) {
                let df = DateFormatter()
                df.dateFormat = "yyyyMMdd-HHmmss"
                let backup = path + ".bak-" + df.string(from: Date())
                try FileManager.default.moveItem(atPath: path, toPath: backup)
                setupMessage = "Backed up existing LiteLLM config to \(backup)\n"
            } else {
                setupMessage = ""
            }

            try litellmConfigText.write(toFile: path, atomically: true, encoding: .utf8)
            setupMessage += "Wrote \(path)\n"
            checkLitellm()
        } catch {
            setupMessage = "Failed to write LiteLLM config: \(error.localizedDescription)\n"
        }
    }

    /// Installs `litellm[proxy]` into its own venv (`.venv-litellm`), never into
    /// the mlx-lm environment: litellm pins `tokenizers==0.22.2` while mlx_lm's
    /// transformers needs `>=0.23.1`, so they cannot share a Python environment.
    func installLitellm() {
        guard !isInstalling else { return }
        guard let python = Self.findPython(executableOverride: executablePath) else {
            installOutput = "Could not find a Python interpreter to bootstrap litellm.\n"
            return
        }
        isInstalling = true
        installOutput = ""

        let venvDir = Self.litellmVenvFolderPath()
        let venvPython = venvDir + "/bin/python"
        let venvLitellm = venvDir + "/bin/litellm"

        if FileManager.default.isExecutableFile(atPath: venvLitellm) {
            installLitellmIntoVenv(python: venvPython)
        } else {
            appendInstallOutput("$ \(python) -m venv \(venvDir)\n\n")
            runStreaming(executable: python,
                         arguments: ["-m", "venv", venvDir],
                         sink: { [weak self] in self?.appendInstallOutput($0) },
                         completion: { [weak self] status in
                guard let self else { return }
                guard status == 0 else {
                    self.isInstalling = false
                    self.appendInstallOutput("\n[Failed to create the litellm venv (status \(status))]\n")
                    self.checkLitellm()
                    return
                }
                self.installLitellmIntoVenv(python: venvPython)
            })
        }
    }

    private func installLitellmIntoVenv(python: String) {
        appendInstallOutput("$ \(python) -m pip install --upgrade 'litellm[proxy]'\n\n")
        runStreaming(executable: python,
                     arguments: ["-m", "pip", "install", "--upgrade", "litellm[proxy]"],
                     sink: { [weak self] in self?.appendInstallOutput($0) },
                     completion: { [weak self] status in
            guard let self else { return }
            self.isInstalling = false
            self.appendInstallOutput(status == 0 ? "\n[litellm installed in its own venv]\n" : "\n[install failed (status \(status))]\n")
            self.checkLitellm()
        })
    }

    // MARK: - LiteLLM bridge process (auto-started with the server)

    /// Starts the LiteLLM bridge on `bridgePort` alongside the MLX server. Writes the
    /// bridge config first (so its `api_base` always matches the current port),
    /// then launches `litellm`. No-op if litellm isn't installed or already runs.
    private func startBridge() {
        guard let litellm = litellmPath else {
            appendLog("\n[LiteLLM bridge not started: litellm not installed]\n")
            return
        }
        guard bridgeProcess == nil else { return }

        let configPath = Self.litellmConfigFilePath()
        let dir = (configPath as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? litellmConfigText.write(toFile: configPath, atomically: true, encoding: .utf8)
        litellmConfigWritten = FileManager.default.fileExists(atPath: configPath)
        litellmConfigPortMismatch = false

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: litellm)
        proc.arguments = ["--config", configPath, "--host", "127.0.0.1", "--port", "\(bridgePort)"]

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if let text = String(data: data, encoding: .utf8), !text.isEmpty {
                DispatchQueue.main.async { self?.appendLog("[bridge] " + text) }
            }
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if let text = String(data: data, encoding: .utf8), !text.isEmpty {
                DispatchQueue.main.async { self?.appendLog("[bridge] " + text) }
            }
        }
        proc.terminationHandler = { [weak self] finished in
            DispatchQueue.main.async {
                guard let self else { return }
                if self.bridgeProcess === finished {
                    self.bridgeProcess = nil
                    self.bridgeRunning = false
                    if finished.terminationStatus != 0 && self.state.isRunning {
                        self.appendLog("\n[LiteLLM bridge exited (status \(finished.terminationStatus))]\n")
                    }
                }
            }
        }

        bridgeProcess = proc
        do {
            try proc.run()
            bridgeRunning = true
            appendLog("\n[LiteLLM bridge starting on port \(bridgePort)]\n")
        } catch {
            bridgeProcess = nil
            bridgeRunning = false
            appendLog("\n[Failed to launch LiteLLM bridge: \(error.localizedDescription)]\n")
        }
    }

    /// Stops the LiteLLM bridge (if running).
    private func stopBridge() {
        guard let proc = bridgeProcess else { return }
        bridgeProcess = nil
        bridgeRunning = false
        let tree = Self.processTreePIDs(root: proc.processIdentifier)
        Self.signal(tree, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
            let survivors = tree.filter { kill($0, 0) == 0 }
            guard !survivors.isEmpty else { return }
            Self.signal(survivors, SIGKILL)
        }
    }

    /// Writes a global OpenCode config pointing at this server (current port +
    /// selected model), backing up any existing file first. The app's `mlx`
    /// provider is merged into whatever is already there, so other providers,
    /// MCP servers and agent settings the user added are left untouched.
    func writeOpenCodeConfig() {
        refreshOpenCodeMajor()
        let path = openCodeConfigPath()
        let dir = (path as NSString).deletingLastPathComponent
        do {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

            // Read the current config before backing it up so the merge below
            // preserves the user's non-mlx entries.
            let existing = Self.existingOpenCodeConfig(at: path)

            if FileManager.default.fileExists(atPath: path) {
                let df = DateFormatter()
                df.dateFormat = "yyyyMMdd-HHmmss"
                let backup = path + ".bak-" + df.string(from: Date())
                try FileManager.default.moveItem(atPath: path, toPath: backup)
                setupMessage = "Backed up existing config to \(backup)\n"
            } else {
                setupMessage = ""
            }

            try Self.openCodeConfigJSON(mergedOpenCodeConfig(existing: existing))
                .write(toFile: path, atomically: true, encoding: .utf8)
            setupMessage += "Wrote \(path)\n"
            checkOpenCodeConfig()
        } catch {
            setupMessage = "Failed to write OpenCode config: \(error.localizedDescription)\n"
        }
    }

    /// Re-writes the OpenCode config in place (no backup) to reflect the current
    /// model name and limits. Only does anything when OpenCode is already
    /// configured for this server, so switching models never creates a config the
    /// user didn't ask for. Called when the selected model or Max tokens changes.
    func autoSyncOpenCodeConfig() {
        refreshOpenCodeMajor()
        checkOpenCodeConfig()
        guard openCodeConfigStatus == .configured else { return }
        let path = openCodeConfigPath()
        do {
            let existing = Self.existingOpenCodeConfig(at: path)
            try Self.openCodeConfigJSON(mergedOpenCodeConfig(existing: existing))
                .write(toFile: path, atomically: true, encoding: .utf8)
            checkOpenCodeConfig()
        } catch {
            // Non-fatal: the stale name/limits remain until the next "Update".
        }
    }

    /// The `mlx` provider entry written into the OpenCode config, for the
    /// installed OpenCode major version. Kept as a dict so `mergedOpenCodeConfig`
    /// can drop it into an existing config without clobbering the rest of the
    /// file. v1 and v2 use different shapes.
    private var mlxProviderConfig: [String: Any] {
        openCodeIsV2 ? mlxProviderConfigV2 : mlxProviderConfigV1
    }

    /// The model identifier clients send. MLX serves everything under the fixed
    /// alias `default_model`; oMLX serves models by their catalog id, which
    /// spells the HF repo id with `--` instead of `/`.
    var apiModelID: String {
        backend == .mlx ? "default_model" : selectedModel.repoID.replacingOccurrences(of: "/", with: "--")
    }

    /// Shared client `options`/`settings` for the active backend (port + apiKey
    /// when the backend requires one).
    private var mlxClientSettings: [String: Any] {
        var s: [String: Any] = [
            "baseURL": "http://127.0.0.1:\(activePort)/v1",
            "chunkTimeout": false,
            "headerTimeout": false
        ]
        if backend.requiresAPIKey {
            s["apiKey"] = omlxAPIKeyOrCreate()
        }
        return s
    }

    /// v1 OpenCode provider entry (`provider` / `npm` / `options` shape).
    private var mlxProviderConfigV1: [String: Any] {
        [
            "npm": "@ai-sdk/openai-compatible",
            "name": "MLX (local)",
            "options": mlxClientSettings,
            "models": [
                apiModelID: [
                    "name": selectedModel.displayName,
                    "limit": ["context": effectiveContextLength, "output": maxTokens],
                    // mlx_lm.server loads no vision processor for any of these
                    // models (only `muse_spark` is wired up in this mlx-lm), so an
                    // image/screenshot attachment makes it reply 404 ("Only 'text'
                    // content type is supported."). Tell OpenCode the model is
                    // text-only so it never attaches images to the request.
                    "modalities": ["input": ["text"], "output": ["text"]],
                    "attachment": false
                ]
            ]
        ]
    }

    /// v2 OpenCode provider entry (`providers` / `package` / `settings` /
    /// `capabilities` shape). Mistral-family repoIDs additionally get
    /// `compatibility.requireAssistantAfterTool` (see `mlxNeedsAssistantAfterTool`).
    private var mlxProviderConfigV2: [String: Any] {
        var model: [String: Any] = [
            "modelID": apiModelID,
            "name": selectedModel.displayName,
            "limit": ["context": effectiveContextLength, "output": maxTokens],
            // Same text-only constraint as v1, expressed via v2 `capabilities`:
            // without a vision processor the server 404s on image attachments.
            "capabilities": [
                "tools": true,
                "input": ["text"],
                "output": ["text"]
            ]
        ]
        if mlxNeedsAssistantAfterTool {
            model["compatibility"] = ["requireAssistantAfterTool": true]
        }
        return [
            "package": "@opencode/ai/providers/openai-compatible",
            "name": "MLX (local)",
            "settings": mlxClientSettings,
            "models": ["default_model": model]
        ]
    }

    /// The Mistral-family repoIDs whose chat template rejects a `tool result →
    /// user` boundary ("conversation roles must alternate"). OpenCode v2 bridges
    /// that boundary with `compatibility.requireAssistantAfterTool`.
    private static let mistralFamilyRepoIDs: Set<String> = [
        "mlx-community/Devstral-Small-2-24B-Instruct-2512-4bit",
        "mlx-community/Ministral-3-8B-Instruct-2512-4bit",
        "mlx-community/Ministral-3-3B-Instruct-2512-4bit"
    ]

    /// Lenient Mistral-family chat template. The stock template enforces strict
    /// user/assistant role alternation and raises "conversation roles must
    /// alternate" (which mlx_lm.server surfaces as a 404) on OpenCode's
    /// tool-call follow-ups. This drops that one check so Mistral models
    /// behave like the Qwen/Gemma templates (which don't reject it), keeping
    /// the exact `[SYSTEM_PROMPT]` / `[INST]` / `[TOOL_CALLS]` token format.
    /// The only stock difference this flattens is Ministral 3's baked-in
    /// `default_system_message` (used solely when the client sends no system
    /// message — a bare curl smoke test). Agents always send a system prompt,
    /// so the OpenCode/Claude Code/Xcode path is byte-for-byte identical.
    private static let lenientMistralChatTemplate = """
    {#- Default system message if no system prompt is passed. #}
    {%- set default_system_message = '' %}
    {{- bos_token }}
    {%- if messages[0]['role'] == 'system' %}
        {{- '[SYSTEM_PROMPT]' -}}
        {%- if messages[0]['content'] is string %}
            {{- messages[0]['content'] -}}
        {%- else %}
            {%- for block in messages[0]['content'] %}
                {%- if block['type'] == 'text' %}
                    {{- block['text'] }}
                {%- else %}
                    {{- raise_exception('Only text chunks are supported in system message contents.') }}
                {%- endif %}
            {%- endfor %}
        {%- endif %}
        {{- '[/SYSTEM_PROMPT]' -}}
        {%- set loop_messages = messages[1:] %}
    {%- else %}
        {%- set loop_messages = messages %}
        {%- if default_system_message != '' %}
            {{- '[SYSTEM_PROMPT]' + default_system_message + '[/SYSTEM_PROMPT]' }}
        {%- endif %}
    {%- endif %}
    {%- set tools_definition = '' %}
    {%- set has_tools = false %}
    {%- if tools is defined and tools is not none and tools|length > 0 %}
        {%- set has_tools = true %}
        {%- set tools_definition = '[AVAILABLE_TOOLS]' + (tools| tojson) + '[/AVAILABLE_TOOLS]' %}
        {{- tools_definition }}
    {%- endif %}
    {%- for message in loop_messages %}
        {%- if message['role'] == 'user' %}
            {%- if message['content'] is string %}
                {{- '[INST]' + message['content'] + '[/INST]' }}
            {%- elif message['content'] | length > 0 %}
                {{- '[INST]' }}
                {%- if message['content'] | length == 2 %}
                    {%- set blocks = message['content'] | sort(attribute='type') %}
                {%- else %}
                    {%- set blocks = message['content'] %}
                {%- endif %}
                {%- for block in blocks %}
                    {%- if block['type'] == 'text' %}
                        {{- block['text'] }}
                    {%- elif block['type'] in ['image', 'image_url'] %}
                        {{- '[IMG]' }}
                    {%- else %}
                        {{- raise_exception('Only text, image and image_url chunks are supported in user message content.') }}
                    {%- endif %}
                {%- endfor %}
                {{- '[/INST]' }}
            {%- else %}
                {{- raise_exception('User message must have a string or a list of chunks in content') }}
            {%- endif %}
        {%- elif message['role'] == 'assistant' %}
            {%- if (message['content'] is none or message['content'] == '' or message['content']|length == 0) and (message['tool_calls'] is not defined or message['tool_calls'] is none or message['tool_calls']|length == 0) %}
                {{- raise_exception('Assistant message must have a string or a list of chunks in content or a list of tool calls.') }}
            {%- endif %}
            {%- if message['content'] is string %}
                {{- message['content'] }}
            {%- elif message['content'] | length > 0 %}
                {%- for block in message['content'] %}
                    {%- if block['type'] == 'text' %}
                        {{- block['text'] }}
                    {%- else %}
                        {{- raise_exception('Only text chunks are supported in assistant message contents.') }}
                    {%- endif %}
                {%- endfor %}
            {%- endif %}
            {%- if message['tool_calls'] is defined and message['tool_calls'] is not none and message['tool_calls']|length > 0 %}
                {%- for tool in message['tool_calls'] %}
                    {%- set arguments = tool['function']['arguments'] %}
                    {%- if arguments is not string %}
                        {%- set arguments = arguments|tojson|safe %}
                    {%- elif arguments == '' %}
                        {%- set arguments = '{}' %}
                    {%- endif %}
                    {{- '[TOOL_CALLS]' + tool['function']['name'] + '[ARGS]' + arguments }}
                {%- endfor %}
            {%- endif %}
            {{- eos_token }}
        {%- elif message['role'] == 'tool' %}
            {{- '[TOOL_RESULTS]' + message['content']|string + '[/TOOL_RESULTS]' }}
        {%- else %}
            {{- raise_exception('Only user, assistant and tool roles are supported, got ' + message['role'] + '.') }}
        {%- endif %}
    {%- endfor %}
    """

    /// True when the selected model needs OpenCode v2's assistant-after-tool
    /// bridge. OpenCode auto-defaults this only for Mistral-family *model IDs*,
    /// but mlx_lm.server serves every model under the fixed alias `default_model`,
    /// so that default never fires — we must opt in explicitly for these repoIDs.
    private var mlxNeedsAssistantAfterTool: Bool {
        Self.mistralFamilyRepoIDs.contains(selectedModel.repoID)
    }

    /// True when the installed OpenCode reads/writes the v2 config shape
    /// (`providers`/`package`/`settings`/`capabilities`). Defaults to false (v1)
    /// when the version probe hasn't resolved yet — writing a v2 shape a v1
    /// client can't read is worse than staying on the current, working v1 shape.
    private var openCodeIsV2: Bool { (openCodeMajor ?? 1) >= 2 }

    /// Merges the app's `mlx` provider into `existing`, keeping every other key
    /// (other providers, MCP servers, agent settings) intact. The `provider` vs
    /// `providers` root key follows the detected OpenCode major version. Only the
    /// app's own `mlx` entry is pruned from the other shape — the user's other
    /// providers (e.g. `deepseek`) stay put so a v1→v2 switch never drops them.
    private func mergedOpenCodeConfig(existing: [String: Any]) -> [String: Any] {
        var config = existing
        config["$schema"] = "https://opencode.ai/config.json"
        config["model"] = openCodeIsV2 ? "mlx/default_model" : "mlx/\(apiModelID)"
        if openCodeIsV2 {
            var providers = config["providers"] as? [String: Any] ?? [:]
            providers["mlx"] = mlxProviderConfig
            config["providers"] = providers
            Self.removeMlx(fromKey: "provider", in: &config)
        } else {
            var provider = config["provider"] as? [String: Any] ?? [:]
            provider["mlx"] = mlxProviderConfig
            config["provider"] = provider
            // Only prune the stale v2 entry once the major is known; while the
            // probe is pending, writing the v1 shape must not delete a real
            // `providers` entry (or the user's other providers under it).
            if openCodeMajor != nil {
                Self.removeMlx(fromKey: "providers", in: &config)
            }
        }
        return config
    }

    /// Removes the app's `mlx` entry from the provider map stored under `key`,
    /// dropping `key` itself only if that leaves it empty. Never touches other
    /// provider entries.
    private static func removeMlx(fromKey key: String, in config: inout [String: Any]) {
        guard var map = config[key] as? [String: Any] else { return }
        map.removeValue(forKey: "mlx")
        if map.isEmpty {
            config.removeValue(forKey: key)
        } else {
            config[key] = map
        }
    }

    /// Reads an existing OpenCode config as a dictionary (`[:]` when missing or
    /// not parseable, e.g. a `.jsonc` with comments).
    private static func existingOpenCodeConfig(at path: String) -> [String: Any] {
        guard let data = FileManager.default.contents(atPath: path),
              let json = try? JSONSerialization.jsonObject(with: data),
              let dict = json as? [String: Any] else {
            return [:]
        }
        return dict
    }

    /// Serializes an OpenCode config dict to pretty-printed JSON. JSONSerialization
    /// escapes "/" as "\/"; unescape for a readable file and so the "already
    /// configured" substring check matches.
    private static func openCodeConfigJSON(_ config: [String: Any]) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: config,
                                                  options: [.prettyPrinted, .sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            return text.replacingOccurrences(of: "\\/", with: "/")
        }
        return "{}\n"
    }

    /// The OpenCode config that points the agent at this MLX server. The
    /// `limit.output` caps OpenCode's requests to match the server's
    /// `--max-tokens` (kept in sync with the Model settings), which keeps a
    /// mid-generation disconnect from wedging the single generation thread (see
    /// the main repo README).
    var openCodeConfigText: String {
        var config: [String: Any] = [
            "$schema": "https://opencode.ai/config.json",
            "model": "mlx/default_model"
        ]
        if openCodeIsV2 {
            config["providers"] = ["mlx": mlxProviderConfig]
        } else {
            config["provider"] = ["mlx": mlxProviderConfig]
        }
        return Self.openCodeConfigJSON(config)
    }

    // MARK: - Connect info

    /// OpenAI-compatible base URL for the active backend.
    var baseURL: String { "http://127.0.0.1:\(activePort)/v1" }

    /// The stable model key used in OpenCode's config (`default_model` on both
    /// backends) so the selector shows the same name; the actual API model id
    /// lives in `apiModelID`.
    var modelAlias: String { "default_model" }

    /// A ready-to-paste `curl` smoke test for the active backend.
    var curlExample: String {
        let auth = backend.requiresAPIKey ? " \\\n  -H \"Authorization: Bearer \(omlxAPIKeyOrCreate())\"" : ""
        return """
        curl http://127.0.0.1:\(activePort)/v1/chat/completions \\
          -H "Content-Type: application/json"\(auth) \\
          -d '{"model": "\(apiModelID)", "messages": [{"role": "user", "content": "Hello!"}]}'
        """
    }

    /// A ready-to-paste Python example using the OpenAI SDK.
    var pythonExample: String {
        let apiKey = backend.requiresAPIKey ? omlxAPIKeyOrCreate() : "not-needed"
        return """
        from openai import OpenAI

        client = OpenAI(base_url="http://127.0.0.1:\(activePort)/v1", api_key="\(apiKey)")
        resp = client.chat.completions.create(
            model="\(apiModelID)",
            messages=[{"role": "user", "content": "Hello!"}],
        )
        print(resp.choices[0].message.content)
        """
    }

    // MARK: - Networking

    private func isServerUp() async -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(activePort)/v1/models") else {
            return false
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 1.5
        if backend.requiresAPIKey {
            request.setValue("Bearer \(omlxAPIKeyOrCreate())", forHTTPHeaderField: "Authorization")
        }
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    // MARK: - Logging

    private func appendLog(_ text: String) {
        log.append(text)
        if log.count > 200_000 {
            log = String(log.suffix(100_000))
        }
        // The MLX server's generation thread dies unrecoverably when Metal runs
        // out of memory (e.g. two large-context requests at once on a small-RAM
        // machine). Surface that so the user knows to restart instead of staring
        // at a silent "Generating…".
        if !mlxOutOfMemory,
           text.contains("Insufficient Memory") || text.contains("generation thread died") {
            mlxOutOfMemory = true
        }
    }

    // MARK: - Static helpers

    private func arguments(model: String, port: Int) -> [String] {
        // A token cap that lets tool calls finish, and deterministic-but-not-greedy
        // sampling to avoid repetition loops. All values are user-configurable in
        // the Model settings section and only take effect on the next Start.
        var args: [String] = [
            "--model", model,
            "--host", "127.0.0.1",
            "--port", "\(port)"
        ]
        // Quantized KV cache (--kv-bits, default 4) keeps large models inside Metal
        // memory. Combined with prompt/decode concurrency of 1, requests are
        // served one at a time so two agents (e.g. Claude Code + OpenCode)
        // can't be prefilled together and exhaust Metal RAM — the trigger for
        // the "generation thread died" out-of-memory crash. A byte cap on the
        // prompt cache keeps a long session from accumulating 10 full KV caches
        // and OOMing too. When the user opts into concurrent requests we drop
        // the caps, at their own risk.
        if !allowConcurrentRequests {
            args += [
                "--prompt-concurrency", "1",
                "--decode-concurrency", "1",
                "--prompt-cache-bytes", "\(promptCacheBytesGB)GB",
                "--prompt-cache-size", "\(promptCacheSequences)"
            ]
            // Rotating-KV-cache models (Gemma 4, Ministral 3, Llama 3.2 sliding
            // window) have no quantized form yet, so skip --kv-bits there rather
            // than crash the first request with "RotatingKVCache Quantization NYI".
            // kvBits 0 = full precision (concurrent mode also drops it, above).
            if !selectedModel.profile.rotatingKVCache && kvBits > 0 {
                args += ["--kv-bits", "\(kvBits)"]
            }
        }
        args += [
            "--max-tokens", "\(maxTokens)",
            "--temp", Self.samplingText(temperature),
            "--top-p", Self.samplingText(topP),
            "--top-k", "\(topK)"
        ]
        // Only models whose chat template accepts `enable_thinking` (Qwen3-family)
        // get the flag. Non-thinking models (Coder, Ministral, Gemma, Llama,
        // Devstral) don't — passing it there is meaningless noise.
        if selectedModel.profile.thinking == .toggleable {
            args += ["--chat-template-args", "{\"enable_thinking\":\(enableThinking ? "true" : "false")}"]
        }
        // Qwen4 oQ-e builds (and some third-party converts) ship a custom
        // remote-code tokenizer that mlx_lm.server refuses without this flag.
        if selectedModel.profile.requiresTrustRemoteCode {
            args += ["--trust-remote-code"]
        }
        // Mistral-family templates reject OpenCode's tool-call follow-ups with
        // "conversation roles must alternate" (a 404 through mlx_lm.server).
        // Serve them with a lenient template that keeps the same token format
        // but drops that one alternation check, matching Qwen/Gemma behaviour.
        if Self.mistralFamilyRepoIDs.contains(model) {
            args += ["--chat-template", Self.lenientMistralChatTemplate]
        }
        return args
    }

    /// Formats a sampling Double for the command line without trailing noise
    /// (0.8, not 0.80).
    private static func samplingText(_ value: Double) -> String {
        String(format: "%.4g", value)
    }

    /// Splits "1.6.0" / "v1.6.0" into (major, minor, patch), tolerating missing
    /// or non-numeric components.
    private static func parseVersion(_ raw: String) -> (Int, Int, Int) {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let noV = trimmed.hasPrefix("v") ? String(trimmed.dropFirst()) : trimmed
        let parts = noV.split(separator: ".", omittingEmptySubsequences: false)
        func component(_ i: Int) -> Int { i < parts.count ? (Int(parts[i]) ?? 0) : 0 }
        return (component(0), component(1), component(2))
    }

    /// True when `lhs` is a strictly newer semantic version than `rhs`.
    static func isNewer(_ lhs: String, than rhs: String) -> Bool {
        let a = parseVersion(lhs), b = parseVersion(rhs)
        if a.0 != b.0 { return a.0 > b.0 }
        if a.1 != b.1 { return a.1 > b.1 }
        return a.2 > b.2
    }

    private static func resolveExecutable(override: String) -> String? {
        if !override.isEmpty {
            return FileManager.default.isExecutableFile(atPath: override) ? override : nil
        }

        // GUI apps don't inherit the shell PATH, so check common install spots.
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "/opt/anaconda3/bin/mlx_lm.server",
            "/opt/miniconda3/bin/mlx_lm.server",
            "/opt/homebrew/bin/mlx_lm.server",
            "/usr/local/bin/mlx_lm.server",
            "\(home)/anaconda3/bin/mlx_lm.server",
            "\(home)/miniconda3/bin/mlx_lm.server",
            "\(home)/miniforge3/bin/mlx_lm.server",
            "\(home)/.local/bin/mlx_lm.server"
        ]
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate) {
            return candidate
        }
        return resolveViaLoginShell(command: "mlx_lm.server")
    }

    /// Finds the OpenCode CLI, preferring its standard install location.
    private static func resolveOpenCode() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            home + "/.opencode/bin/opencode",
            home + "/.local/bin/opencode",
            "/opt/homebrew/bin/opencode",
            "/usr/local/bin/opencode"
        ]
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate) {
            return candidate
        }
        return resolveViaLoginShell(command: "opencode")
    }

    /// Finds the LiteLLM CLI (the bridge Claude Code needs), preferring common
    /// venv / Homebrew / conda locations, then the login shell's PATH.
    private static func litellmVenvFolderPath() -> String {
        FileManager.default.homeDirectoryForCurrentUser.path + "/.config/mlx-local/.venv-litellm"
    }

    private static func resolveLitellm() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            litellmVenvFolderPath() + "/bin/litellm",
            home + "/.local/bin/litellm",
            "/opt/homebrew/bin/litellm",
            "/usr/local/bin/litellm",
            "/opt/anaconda3/bin/litellm",
            "/opt/miniconda3/bin/litellm"
        ]
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate) {
            return candidate
        }
        return resolveViaLoginShell(command: "litellm")
    }

    /// Finds the Claude Code CLI, preferring the platform-native binary, then the
    /// npm/nvm shim, then common Homebrew / native-installer locations.
    private static func resolveClaudeCode() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            home + "/.local/bin/claude",
            home + "/.claude/local/claude",
            home + "/.claude/bin/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude"
        ]
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate) {
            return candidate
        }

        // npm-global installs under nvm live at ~/.nvm/versions/node/<v>/bin/claude.
        // That path is a symlink to a shim whose target can be non-executable when
        // npm's postinstall didn't run, so accept it if it merely exists.
        let nvmNodes = home + "/.nvm/versions/node"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvmNodes) {
            for version in versions.sorted(by: >) {
                let bin = nvmNodes + "/" + version + "/bin/claude"
                if FileManager.default.fileExists(atPath: bin) { return bin }
            }
        }

        return resolveViaLoginShell(command: "claude")
    }

    /// Runs `claude --version` to confirm the binary actually works — a broken
    /// npm install leaves a non-executable shim or a stub that exits non-zero.
    private static func claudeVersion(at path: String) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = ["--version"]
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            let version = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (version?.isEmpty == false) ? version : nil
        } catch {
            return nil
        }
    }

    /// Runs `litellm --version` to confirm the binary actually works — a partial
    /// install (missing the `[proxy]` extras such as `boto3`) exits non-zero.
    private static func litellmVersion(at path: String) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = ["--version"]
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            let version = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (version?.isEmpty == false) ? version : nil
        } catch {
            return nil
        }
    }

    /// Runs `opencode --version` and parses the major version (accepts "1.19.3",
    /// "v2.0.29", "opencode v2.2.4", etc.). Returns nil when the binary can't be
    /// run or doesn't report a numeric major. Used to pick the v1 vs v2 shape.
    private static func openCodeVersion(at path: String) -> (major: Int, raw: String)? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = ["--version"]
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            guard let raw = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                !raw.isEmpty else { return nil }
            // `opencode --version` prints "opencode v2.2.4" (not "v2.2.4"), so
            // match the first version token anywhere in the line instead of
            // assuming it starts with "v" or a digit.
            guard let match = raw.range(of: #"\d+(?:\.\d+)*"#, options: .regularExpression) else {
                return nil
            }
            let majorText = String(raw[match]).split(separator: ".").first.map(String.init) ?? ""
            guard let major = Int(majorText) else { return nil }
            return (major, raw)
        } catch {
            return nil
        }
    }

    /// Runs `mlx_lm.server --help`; a healthy install exits 0, a broken one (e.g.
    /// a transformers/huggingface_hub conflict) exits non-zero. `--help` can fail
    /// transiently (right after a stale server is reclaimed, or while another MLX
    /// process is initializing), so it retries before declaring the install broken.
    private static func mlxLMHealth(at path: String) -> Bool {
        for attempt in 0..<3 {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: path)
            proc.arguments = ["--help"]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                proc.waitUntilExit()
                if proc.terminationStatus == 0 {
                    return true
                }
            } catch {
                // fall through and retry
            }
            if attempt < 2 {
                usleep(1_000_000) // 1s between attempts
            }
        }
        return false
    }

    /// Whether `import optiq` succeeds in the given Python interpreter. A clean
    /// import prints nothing and exits 0; a missing package exits non-zero.
    private static func optiqHealthy(at python: String) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: python)
        proc.arguments = ["-c", "import optiq"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    private static func tiktokenHealthy(at python: String) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: python)
        proc.arguments = ["-c", "import tiktoken"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    private static func resolveViaLoginShell(command: String) -> String? {
        for shell in ["/bin/bash", "/bin/zsh"] {
            for flags in [["-lc"], ["-ic"]] {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: shell)
                proc.arguments = flags + ["command -v \(command)"]
                let out = Pipe()
                proc.standardOutput = out
                proc.standardError = Pipe()
                do {
                    try proc.run()
                    proc.waitUntilExit()
                    let data = out.fileHandleForReading.readDataToEndOfFile()
                    let path = String(data: data, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if let path, !path.isEmpty, FileManager.default.isExecutableFile(atPath: path) {
                        return path
                    }
                } catch {
                    // try the next shell/flags
                }
            }
        }
        return nil
    }

    /// Directories that may contain the conda/homebrew Python and `hf` tooling.
    private static func candidateBinDirs() -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            "/opt/anaconda3/bin",
            "/opt/miniconda3/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            home + "/anaconda3/bin",
            home + "/miniconda3/bin",
            home + "/miniforge3/bin",
            home + "/.local/bin"
        ]
    }

    /// Finds a usable Python interpreter, preferring the one that owns
    /// `mlx_lm.server` (read from its shebang).
    private static func findPython(executableOverride: String = "") -> String? {
        if let exe = resolveExecutable(override: executableOverride),
           let shebang = try? String(contentsOfFile: exe, encoding: .utf8).split(separator: "\n").first {
            let line = shebang.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#!") {
                var p = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
                if let space = p.firstIndex(of: " ") { p = String(p[..<space]) }
                if FileManager.default.isExecutableFile(atPath: p) { return p }
            }
        }
        for bin in candidateBinDirs() {
            for name in ["python3.13", "python3.12", "python3.11", "python3.10", "python3"] {
                let p = bin + "/" + name
                if FileManager.default.isExecutableFile(atPath: p) { return p }
            }
        }
        return nil
    }

    /// Finds the HuggingFace `hf` CLI used to download models.
    private static func findHF() -> String? {
        for bin in candidateBinDirs() {
            let p = bin + "/hf"
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return resolveViaLoginShell(command: "hf")
    }

    /// The local HuggingFace cache `hub/` directory (respects `HF_HOME`).
    private static func hfHubDir() -> String {
        if let hfHome = ProcessInfo.processInfo.environment["HF_HOME"], !hfHome.isEmpty {
            return (hfHome as NSString).expandingTildeInPath + "/hub"
        }
        return FileManager.default.homeDirectoryForCurrentUser.path + "/.cache/huggingface/hub"
    }

    /// Total byte size of a repo's downloadable files, from the HF API.
    private static func totalDownloadSize(repoID: String) async -> Int64? {
        guard let url = URL(string: "https://huggingface.co/api/models/\(repoID)?blobs=true") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let siblings = json["siblings"] as? [[String: Any]] else {
            return nil
        }
        let total = siblings.reduce(into: Int64(0)) { acc, file in
            if let size = file["size"] as? NSNumber { acc += size.int64Value }
        }
        return total > 0 ? total : nil
    }

    /// Sum of regular-file sizes directly under `path` (0 if it doesn't exist).
    private static func directorySize(atPath path: String) -> Int64 {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: path) else { return 0 }
        return names.reduce(into: Int64(0)) { acc, name in
            if let attrs = try? fm.attributesOfItem(atPath: path + "/" + name),
               let size = attrs[.size] as? NSNumber {
                acc += size.int64Value
            }
        }
    }

    /// Physical on-disk bytes of one repo in the HF cache. huggingface_hub ≥ 2
    /// keeps small files inline under `blobs/` but stores the weights in a shared
    /// content-addressed store and symlinks them into the repo — `directorySize`
    /// misses those, so this resolves each entry to its real target before sizing.
    private static func repoDiskBytes(repoID: String) -> Int64 {
        let blobsDir = hfHubDir() + "/models--" + repoID.replacingOccurrences(of: "/", with: "--") + "/blobs"
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: blobsDir) else { return 0 }
        return names.reduce(into: Int64(0)) { acc, name in
            let resolved = URL(fileURLWithPath: blobsDir + "/" + name).resolvingSymlinksInPath().path
            if let attrs = try? fm.attributesOfItem(atPath: resolved),
               let size = attrs[.size] as? NSNumber {
                acc += size.int64Value
            }
        }
    }

    private static let weightExtensions = [".safetensors", ".gguf", ".npz", ".bin"]

    /// True when the repo's `blobs/` folder already has bytes on disk — evidence
    /// of a started (possibly interrupted) download — even though no complete
    /// snapshot exists yet. Lets the UI offer "Retry download" (hf resumes).
    private static func modelIsPartiallyDownloaded(repoID: String) -> Bool {
        let repoName = "models--" + repoID.replacingOccurrences(of: "/", with: "--")
        let blobsDir = hfHubDir() + "/" + repoName + "/blobs"
        return directorySize(atPath: blobsDir) > 0
    }

    /// A model is considered cached when some snapshot has both a `config.json`
    /// and at least one weight file.
    private static func modelIsCached(repoID: String) -> Bool {
        let repoName = "models--" + repoID.replacingOccurrences(of: "/", with: "--")
        let snapshots = hfHubDir() + "/" + repoName + "/snapshots"
        guard let dirs = try? FileManager.default.contentsOfDirectory(atPath: snapshots) else { return false }
        for dir in dirs {
            let snapshotDir = snapshots + "/" + dir
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: snapshotDir) else { continue }
            let hasConfig = entries.contains("config.json")
            let hasWeights = entries.contains { e in weightExtensions.contains(where: { e.hasSuffix($0) }) }
            if hasConfig && hasWeights { return true }
        }
        return false
    }
}

/// Handles a tap on the "update available" notification by opening the release
/// page, and asks for alert/sound permission once at launch.
final class UpdateNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = UpdateNotificationDelegate()

    func requestPermissionIfNeeded() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if let urlString = response.notification.request.content.userInfo["releaseURL"] as? String,
           let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
        completionHandler()
    }
}
