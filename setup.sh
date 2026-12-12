#!/usr/bin/env bash
# One-command setup for the terminal (non-GUI) path of this repo.
#
# Checks that every prerequisite is installed, installs whatever is missing, and
# (optionally) downloads one of the supported models and writes the OpenCode +
# Claude Code configs that point at it. This is the shell equivalent of the
# menu-bar app's "Install" buttons + model picker.
#
# Usage:
#   ./setup.sh                                              # check, install missing tools, then pick a model
#   ./setup.sh --check                                      # only report status, install nothing
#   ./setup.sh --yes                                        # non-interactive: install tools + the default model
#   ./setup.sh --model mlx-community/Qwen3-14B-4bit         # install tools + a specific model
#   ./setup.sh --context 32768                              # cap the context window (default 32768)
#   ./setup.sh --project-config --model <id>                # write ./opencode.jsonc for this project
#   ./setup.sh --no-model                                   # install tools only, skip the model
#   ./setup.sh --backend omlx                               # use + install the oMLX backend (default mlx)
#
# Ports (must match the app and start_server.sh):
#   MLX server     = 8080
#   LiteLLM bridge = 4001  (not 4000 — that's commonly taken by another LiteLLM)
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# The directory the user invoked us from, before we cd into SCRIPT_DIR — used by
# --project-config to write ./opencode.jsonc into the project they're standing in.
INVOKED_DIR="$(pwd)"
cd "$SCRIPT_DIR"

# Overridable settings (same defaults as the app / start_server.sh).
MLX_PORT="${MLX_PORT:-8080}"
BRIDGE_PORT="${BRIDGE_PORT:-4001}"
MAX_OUTPUT_TOKENS="${MAX_OUTPUT_TOKENS:-8192}"
CONTEXT="${CONTEXT:-32768}"
# Sampling + server-side defaults (mirror start_server.sh). These are shown in the
# project config's header so every value is visible in one place, but only
# CONTEXT / MAX_OUTPUT_TOKENS / TEMP / TOP_P are OpenCode client settings — the
# rest are mlx_lm.server launch flags and can't be overridden per project.
TEMP="${TEMP:-0.2}"
TOP_P="${TOP_P:-0.8}"
TOP_K="${TOP_K:-20}"
KV_BITS="${KV_BITS:-4}"
PROMPT_CACHE_BYTES_GB="${PROMPT_CACHE_BYTES_GB:-6}"
PROMPT_CACHE_SEQUENCES="${PROMPT_CACHE_SEQUENCES:-10}"
ENABLE_THINKING="${ENABLE_THINKING:-0}"
BACKEND="${BACKEND:-mlx}"
OMLX_PORT="${OMLX_PORT:-8000}"
BACKEND_STATE_DIR="$HOME/.config/mac-mlx-agent"
PYTHON="${PYTHON:-python3}"

# --- model table (mirrors ServerController.availableModels) --------------------
MODELS_REPO=(
  "mlx-community/Qwen3.5-35B-A3B-4bit"
  "mlx-community/Qwen3.6-35B-A3B-4bit"
  "ornith-ai/Ornith-1.5-35B-A3B-MLX-4bit"
  "mlx-community/Qwen3.8-27B-4bit"
  "mlx-community/Qwen3-14B-4bit"
  "mlx-community/Qwen3.5-9B-4bit"
  "mlx-community/Qwen2.5-Coder-7B-Instruct-4bit"
  "mlx-community/Qwen3.5-4B-4bit"
  "mlx-community/Qwen3.5-2B-4bit"
  "mlx-community/Qwen4-35B-A3B-4bit"
  "mlx-community/Qwen4-35B-A3B-4bit-text"
  "mlx-community/Qwen4-35B-A3B-8bit"
  "mlx-community/Qwen4-35B-A3B-6bit"
  "mlx-community/Qwen4-35B-A3B-6bit-text"
  "mlx-community/Qwen4-35B-A3B-3bit"
  "mlx-community/Qwen4-35B-A3B-3bit-text"
  "mlx-community/Qwen4-35B-A3B-oQ4e-mtp"
  "mlx-community/Qwen4-35B-A3B-oQ6e-mtp"
  "mlx-community/Qwen4-35B-A3B-oQ8e-mtp"
  "mlx-community/Qwen4-35B-A3B-oQ3e-mtp"
  "mlx-community/Qwen4-35B-A3B-oQ5e-mtp"
  "mlx-community/Qwen4-35B-A3B-oQ2.5e-mtp"
  "mlx-community/Qwen4-35B-A3B-oQ4h"
  "mlx-community/Qwen4-35B-A3B-oQ4h-mtp"
  "mlx-community/Qwen4-35B-A3B-oQ8h"
  "mlx-community/Qwen4-35B-A3B-oQ8h-mtp"
  "mlx-community/Qwen4-35B-A3B-affine8-mtp"
  "mlx-community/Devstral-Small-2-24B-Instruct-2512-4bit"
  "mlx-community/gemma-4-12B-it-qat-4bit"
  "mlx-community/Ministral-3-8B-Instruct-2512-4bit"
  "mlx-community/gemma-4-e4b-it-4bit"
  "mlx-community/gemma-4-e2b-it-4bit"
  "mlx-community/Ministral-3-3B-Instruct-2512-4bit"
  "mlx-community/Llama-3.2-3B-Instruct-4bit"
  "mlx-community/Qwen3-Coder-Next-4bit"
  "mlx-community/Qwen3-Coder-30B-A3B-Instruct-4bit"
  "mlx-community/DeepSeek-R1-Distill-Qwen-32B-4bit"
  "mlx-community/gpt-oss-120b-MXFP4-Q8"
  "mlx-community/gpt-oss-20b-MXFP4-Q8"
  "mlx-community/gemma-4-26B-A4B-it-qat-4bit"
  "mlx-community/gemma-4-26b-a4b-it-4bit"
  "mlx-community/GLM-4.7-Flash-4bit"
  "mlx-community/LFM2-24B-A2B-4bit"
  "mlx-community/LFM2.5-1.2B-Instruct-4bit"
  "mlx-community/Apertus-8B-Instruct-2509-bf16"
  "tthoman79/WhiteRabbitNeo-V3-7B-mlx-8bit"
  "tthoman79/Foundation-Sec-8B-Reasoning-mlx-8bit"
  "ahmedandaloes/CyberStrike-OffSec-35B-MLX-6bit"
  "MK4-Research/LOREA-cyber-v5.5"
  "sahilchachra/Qwensploit-V2-9B-MXFP4"
  "mlx-community/Apriel-1.5-15b-Thinker-CYBERSEC-MERGED-4bit"
  "peculiar-ragdoll/Cyber-Tiel-Coder-35B-A3B-MLX-oQ4e"
  "Soaperloafidksum/LOREA-cyber-coder-30B-A3B-v5.1"
  "sahilchachra/Qwensploit-V2-9B-MXFP8"
  "UraionLabs/Uraion-Cyber-V1.0-MLX-oQ4e"
  "mlx-community/glm-4.7-flash-abliterated-8bit"
  "mlx-community/GLM-4.7-Flash-Derestricted-8bit-gs32"
  "Foresee/Qwen3.8-9B-heretic-uncensored-5bit-MLX"
  "avan-ag/Qwen3.5-4B-Uncensored-MLX-4bit"
  "froggeric/Qwen3.6-35B-A3B-Uncensored-Heretic-MLX-4bit"
  "FrostWolfAI/Frost-Cyber-Mini-Uncensored-v1.1-MLX-8bit"
  "FrostWolfAI/Frost-Cyber-Mini-Uncensored-v1.1-MLX"
  "cmdhawk/Cyber-Ornith-1.5-9B-OBLITERATED-MLX-6bit"
  "TheCluster/Qwen3.5-2B-Uncensored-HauhauCS-Aggressive-MLX-bf16"
  "AITRADER/Jackrong-Qwen3.5-2B-Claude-Reasoning-abliterated-fp16-MLX"
  "mlx-community/SmolLM3-3B-abliterated-bf16"
  "mlx-community/Qwen4-35B-A3B-Uncensored-v2-MLX-8bit"
  "mlx-community/Huihui-Qwen4-35B-A3B-abliterated-oQ3e-mtp"
  "mlx-community/Huihui-Qwen4-35B-A3B-abliterated-oQ6e-mtp"
  "mlx-community/Huihui-Qwen4-35B-A3B-abliterated-oQ8e-mtp"
  "AtomicChat/Qwen4-35B-A3B-Uncensored-MLX-AD-4bit"
  "AtomicChat/Qwen4-35B-A3B-Uncensored-MLX-AD-3bit"
  "AtomicChat/Qwen4-35B-A3B-Uncensored-MLX-AD-2bit"
  "nokeepai/Qwen4-35B-A3B-Unbound-MLX-4bit"
  "hletrd/Qwen4-35B-A3B-Uncensored-MLX-8bit"
  "alexcovo/Qwen4-35B-A3B-OBLITERATED-MLX-4bit-text"
  "Studio-Research-M1/Qwen4-35B-A3B-Abliterated-oQ4e-FP16-MTP-MLX"
  "Chungulus/Qwen4-35B-A3B-Uncensored-MLX-4bit"
  "Shiftedx/Qwen4-35B-A3B-MLX-4bit-Abliterated"
  "benthecarman/Qwen4-35B-A3B-uncensored-MLX-4bit"
  "RolanDorisTech/Qwen3.8-4B-Distill-MLX-4bit"
  "RolanDorisTech/Qwen3.8-2B-Distill-MLX-4bit"
  "mlx-community/Qwen3.8-27B-Uncensored-OptiQ-4bit"
  "mlx-community/Qwen3.8-27B-OBLITERATED-OptiQ-4bit"
)
MODELS_NAME=(
  "Qwen3.5-35B-A3B (4-bit)"
  "Qwen3.6-35B-A3B (4-bit)"
  "Ornith-1.5-35B-A3B (MLX 4-bit)"
  "Qwen3.8-27B (4-bit)"
  "Qwen3-14B (4-bit)"
  "Qwen3.5-9B (4-bit)"
  "Qwen2.5-Coder-7B-Instruct (4-bit)"
  "Qwen3.5-4B (4-bit)"
  "Qwen3.5-2B (4-bit)"
  "Qwen4-35B-A3B (4-bit)"
  "Qwen4-35B-A3B (4-bit, text-only)"
  "Qwen4-35B-A3B (8-bit)"
  "Qwen4-35B-A3B (6-bit)"
  "Qwen4-35B-A3B (6-bit, text-only)"
  "Qwen4-35B-A3B (3-bit)"
  "Qwen4-35B-A3B (3-bit, text-only)"
  "Qwen4-35B-A3B oQ4e MTP"
  "Qwen4-35B-A3B oQ6e MTP"
  "Qwen4-35B-A3B oQ8e MTP"
  "Qwen4-35B-A3B oQ3e MTP"
  "Qwen4-35B-A3B oQ5e MTP"
  "Qwen4-35B-A3B oQ2.5e MTP"
  "Qwen4-35B-A3B oQ4h"
  "Qwen4-35B-A3B oQ4h MTP"
  "Qwen4-35B-A3B oQ8h"
  "Qwen4-35B-A3B oQ8h MTP"
  "Qwen4-35B-A3B affine8 MTP"
  "Devstral Small 2 24B Instruct (4-bit)"
  "Gemma 4 12B IT QAT (4-bit)"
  "Ministral 3 8B Instruct (4-bit)"
  "Gemma 4 E4B Instruct (4-bit)"
  "Gemma 4 E2B Instruct (4-bit)"
  "Ministral 3 3B Instruct (4-bit)"
  "Llama 3.2 3B Instruct (4-bit)"
  "Qwen3-Coder-Next (4-bit)"
  "Qwen3-Coder-30B-A3B-Instruct (4-bit)"
  "DeepSeek-R1-Distill-Qwen-32B (4-bit)"
  "GPT-OSS 120B (MXFP4-Q8)"
  "GPT-OSS 20B (MXFP4-Q8)"
  "Gemma 4 26B A4B IT QAT (4-bit)"
  "Gemma 4 26B A4B IT (4-bit)"
  "GLM-4.7-Flash (4-bit)"
  "LFM2 24B A2B (4-bit)"
  "LFM2.5 1.2B Instruct (4-bit)"
  "Apertus 8B Instruct (BF16)"
  "WhiteRabbitNeo V3 7B (8-bit)"
  "Foundation-Sec 8B Reasoning (8-bit)"
  "CyberStrike-OffSec 35B (6-bit)"
  "LOREA Cyber v5.5 (4-bit)"
  "Qwensploit V2 9B (MXFP4)"
  "Apriel 1.5 15B Cybersec (4-bit)"
  "Cyber-Tiel Coder 35B-A3B (4-bit)"
  "LOREA Cyber Coder 30B-A3B (4-bit)"
  "Qwensploit V2 9B (MXFP8)"
  "Uraion Cyber V1.0 (4-bit)"
  "GLM-4.7-Flash Abliterated (8-bit)"
  "GLM-4.7-Flash Derestricted (8-bit)"
  "Qwen3.8-9B Heretic Uncensored (5-bit)"
  "Qwen3.5-4B Uncensored (4-bit)"
  "Qwen3.6-35B-A3B Heretic Uncensored (4-bit)"
  "Frost-Cyber-Mini Uncensored (8-bit)"
  "Frost-Cyber-Mini Uncensored (4-bit)"
  "Cyber-Ornith 9B Obliterated (6-bit)"
  "Qwen3.5-2B Uncensored Aggressive (BF16)"
  "Qwen3.5-2B Claude Reasoning Abliterated (FP16)"
  "SmolLM3-3B Abliterated (BF16)"
  "Qwen4-35B-A3B Uncensored v2 (8-bit)"
  "Huihui Qwen4-35B-A3B Abliterated oQ3e MTP"
  "Huihui Qwen4-35B-A3B Abliterated oQ6e MTP"
  "Huihui Qwen4-35B-A3B Abliterated oQ8e MTP"
  "Qwen4-35B-A3B Uncensored AD (4-bit)"
  "Qwen4-35B-A3B Uncensored AD (3-bit)"
  "Qwen4-35B-A3B Uncensored AD (2-bit)"
  "Qwen4-35B-A3B Unbound (4-bit)"
  "Qwen4-35B-A3B Uncensored (8-bit)"
  "Qwen4-35B-A3B OBLITERATED (4-bit, text-only)"
  "Qwen4-35B-A3B Abliterated oQ4e MTP"
  "Qwen4-35B-A3B Uncensored (Chungulus, 4-bit)"
  "Qwen4-35B-A3B Abliterated (Shiftedx, 4-bit)"
  "Qwen4-35B-A3B Uncensored (benthecarman, 4-bit)"
  "Qwen3.8-4B Distill (4-bit)"
  "Qwen3.8-2B Distill (4-bit)"
  "Qwen3.8-27B Uncensored OptiQ (4-bit)"
  "Qwen3.8-27B OBLITERATED OptiQ (4-bit)"
)
MODELS_CTX=(262144 262144 262144 262144 40960 262144 32768 262144 262144 1048576 1048576 1048576 1048576 1048576 1048576 1048576 1048576 1048576 1048576 1048576 1048576 1048576 1048576 1048576 1048576 1048576 1048576 393216 262144 262144 131072 131072 262144 131072 262144 262144 131072 131072 131072 262144 262144 202752 128000 128000 65536 32768 131072 262144 1048576 1048576 262400 262144 262144 1048576 262144 202752 202752 262144 262144 262144 131072 131072 262144 262144 262144 65536 1048576 1048576 1048576 1048576 1048576 1048576 1048576 1048576 1048576 1048576 1048576 1048576 1048576 1048576 262144 262144 262144 262144)
MODELS_WGT=(18 18 19.51 14 7 6 4.28 3.03 1.72 32.15 31.26 59.88 46.03 45.14 25.22 24.32 35.22 48.72 62.05 30.86 41.86 27.83 34.67 35.18 60.14 61.05 60.8 15.10 10.99 5.60 5.15 3.55 2.75 1.81 44.84 17.18 18.43 63.39 12.08 15.61 15.34 16.85 12.49 0.66 16.11 7.62 8.03 28.17 5.04 5.67 8.12 21.63 17.18 10.15 22.13 29.94 29.94 6.9 2.37 20.40 4.37 2.32 7.28 4.43 4.43 6.15 61.6 30.86 48.72 62.05 35.55 26.95 20.36 32.65 60.26 31.26 36.11 33.85 32.14 32.14 2.49 1.11 19.8 20.7)
MODELS_THINK=(yes yes yes yes yes yes no yes yes yes yes yes yes yes yes yes yes yes yes yes yes yes yes yes yes yes yes no no no no no no no no no no no no no no yes no no yes no no no yes yes no yes no yes yes yes yes yes yes yes yes yes yes yes no yes yes yes yes yes yes yes yes yes yes yes yes yes yes yes yes yes yes yes)
MODELS_TAG=(
  "Agent"
  "Agent"
  "Code"
  "Agent"
  "Agent"
  "Agent"
  "Code"
  "Agent"
  "Agent"
  "Agent"
  "Agent"
  "Agent"
  "Agent"
  "Agent"
  "Agent"
  "Agent"
  "Agent"
  "Agent"
  "Agent"
  "Agent"
  "Agent"
  "Agent"
  "Agent"
  "Agent"
  "Agent"
  "Agent"
  "Agent"
  "Code"
  "Chat"
  "Chat"
  "Chat"
  "Chat"
  "Chat"
  "Chat"
  "Code"
  "Code"
  "Reasoning"
  "Chat"
  "Chat"
  "Chat"
  "Chat"
  "Chat"
  "Chat"
  "Chat"
  "Chat"
  "Pentesting"
  "Pentesting"
  "Pentesting"
  "Pentesting"
  "Pentesting"
  "Pentesting"
  "Pentesting"
  "Pentesting"
  "Pentesting"
  "Pentesting"
  "Uncensored"
  "Uncensored"
  "Uncensored"
  "Uncensored"
  "Uncensored"
  "Uncensored"
  "Uncensored"
  "Uncensored"
  "Uncensored"
  "Uncensored"
  "Uncensored"
  "Uncensored"
  "Uncensored"
  "Uncensored"
  "Uncensored"
  "Uncensored"
  "Uncensored"
  "Uncensored"
  "Uncensored"
  "Uncensored"
  "Uncensored"
  "Uncensored"
  "Uncensored"
  "Uncensored"
  "Uncensored"
  "Chat"
  "Chat"
  "Uncensored"
  "Uncensored"
)
MODELS_DESC=(
  "Flagship Qwen MoE (35B total, 3B active) — the strongest agentic coding and reasoning here."
  "Newest Qwen MoE (35B total, 3B active) — refined reasoning and tool use for long agent sessions."
  "Ornith's 35B-A3B self-improving coding MoE (Qwen3.5-based) — strong coding and agentic scores."
  "Dense 27B — consistent coding and multi-turn agent work."
  "Balanced 14B — fast tool calling and solid reasoning; the memory-safe default for most Macs."
  "Compact 9B with huge context — quick daily coding and chat that still fits smaller-RAM Macs."
  "Dedicated code model — strong at snippets, edits, and refactors; no thinking mode, no agent tool calling."
  "Tiny 4B — snappy replies and full 262K context for light tasks."
  "Smallest Qwen — near-instant on any Mac; fine for quick Q&A."
  "Qwen4 flagship MoE (35B total, 3B active + 20B n-gram) — long-horizon agentic coding and reasoning with native 1M context."
  "Text-only Qwen4 conversion (vision weights stripped) — the same agentic flagship, slightly smaller on disk and in RAM."
  "Qwen4 flagship MoE in 8-bit — the highest-quality standard quant; needs a large-RAM Mac (~60 GB weights)."
  "Qwen4 flagship MoE in 6-bit — quality/RAM middle ground between the 4-bit and 8-bit builds."
  "Text-only Qwen4 in 6-bit (vision weights stripped) — quality/RAM middle ground."
  "Qwen4 flagship MoE in 3-bit — the smallest standard quant; fits more Macs at some quality cost."
  "Text-only Qwen4 in 3-bit — the smallest Qwen4 build; fits more Macs at some quality cost."
  "oMLX oQ4e mixed-precision Qwen4 with MTP head — the flagship oMLX build; needs --trust-remote-code (custom tokenizer)."
  "oMLX oQ6e mixed-precision Qwen4 with MTP head — higher quality than oQ4e; needs --trust-remote-code."
  "oMLX oQ8e mixed-precision Qwen4 with MTP head — near-8-bit quality; needs --trust-remote-code."
  "oMLX oQ3e mixed-precision Qwen4 with MTP head — compact oQ build; needs --trust-remote-code."
  "oMLX oQ5e mixed-precision Qwen4 with MTP head — mid-tier oQ build; needs --trust-remote-code."
  "oMLX oQ2.5e mixed-precision Qwen4 with MTP head — the smallest oQ build, with the plain (no remote code) tokenizer."
  "oMLX oQ4h Qwen4 — 8-bit hyper-connection projections for the fused kernel; plain tokenizer, no MTP head."
  "oMLX oQ4h Qwen4 with MTP head — 8-bit hyper-connection projections for the fused kernel; plain tokenizer."
  "oMLX oQ8h Qwen4 — high-quality oQ build with 8-bit hyper-connection projections; plain tokenizer."
  "oMLX oQ8h Qwen4 with MTP head — high-quality oQ build; plain tokenizer."
  "Uniform affine 8-bit Qwen4 with MTP head (full text + vision + MTP payload) — needs --trust-remote-code."
  "Mistral's 24B coding specialist — strong instruction following; agent tool calling not validated in this app."
  "Google's 12B with quantized-aware training — capable multilingual general assistant with long context."
  "Mistral 8B built for edge/on-device — efficient multilingual chat and light coding."
  "Google's efficient 4B-class assistant — long context at low memory cost."
  "Google's smallest Gemma 4 — fast general chat."
  "Mistral 3B for edge devices — tiny multilingual assistant."
  "Meta's on-device 3B — small, fast, multilingual general assistant."
  "Qwen's next-gen coding MoE (512 experts, 10 active) — very large; agent tool calling isn't validated in this app."
  "Qwen's 30B-A3B coder MoE — strong coding, but it drops the <tool_call> wrapper this app's parser needs."
  "DeepSeek-R1 reasoning distilled into Qwen 32B — strong reasoning; agent tool calling isn't validated in this app."
  "OpenAI's largest open MoE (120B, 4 active) in mixed MXFP4/Q8 — a thinking model (analysis/final channels)."
  "OpenAI's open 20B MoE (4 active) in mixed MXFP4/Q8 — a thinking model (analysis/final channels)."
  "Google's 26B-A4B MoE with quantization-aware training (QAT) — the higher-quality 4-bit build, strong multilingual assistant with long context."
  "Google's 26B-A4B MoE in standard 4-bit (post-training quant, no QAT) — the same multilingual assistant, slightly smaller than the QAT build with a small quality tradeoff."
  "Zhipu's GLM-4.7-Flash MoE — fast general assistant with large context."
  "Liquid AI's 24B-A2B MoE — efficient; agent integration isn't validated."
  "Liquid AI's tiny 1.2B — near-instant; agent integration isn't validated."
  "Swiss AI Apertus 8B Instruct — general assistant with tool calling and thinking, in BF16."
  "Security-focused Qwen2.5-Coder fine-tune for code review, vulnerability discussion, and DevSecOps."
  "Security reasoning model for findings analysis, vulnerability prioritization, and threat modeling."
  "Offensive-security Qwen3.6-35B-A3B MoE (red-team, pen-testing, CTF) in 6-bit."
  "Guarded cybersecurity Qwen3.5 (Qwythos 9B) — security analysis, CTFs, reverse engineering."
  "Red-team Qwensploit V2 9B (Qwen3.5) in MXFP4 — cybersecurity and red-team work."
  "Cybersecurity Apriel-1.5-15B (LlaVA) in 4-bit — vision latent, text-only."
  "Coding + cybersecurity Qwen3.6-35B-A3B MoE (agentic tool-use) in oQe 4-bit."
  "Qwen3-MoE security + reverse-engineering coder fine-tune in 4-bit — agent tool use."
  "Red-team Qwensploit V2 9B (Qwen3.5) in MXFP8 — cybersecurity and red-team work."
  "Defensive-security Qwen3.5-35B-A3B MoE (agent work) in oQe 4-bit."
  "Reduced-refusal GLM-4.7-Flash (huihui-ai abliterated) — experimental."
  "Reduced-refusal GLM-4.7-Flash (koute derestricted) — experimental."
  "Reduced-refusal Qwen3.8-9B (Heretic Uncensored) in 5-bit — experimental."
  "Reduced-refusal Qwen3.5-4B (Heretic-based Uncensored) — experimental."
  "Reduced-refusal Qwen3.6-35B-A3B (Heretic Uncensored) in 4-bit — experimental."
  "Abliterated cybersecurity agentic tool-use Spark2.5 fine-tune — enable thinking."
  "Abliterated cybersecurity agentic tool-use Spark2.5 fine-tune — enable thinking."
  "Obliterated Cyber-Ornith 9B — cybersecurity, terminal interaction, Hermes-style tool calls."
  "Strongly uncensored Qwen3.5-2B (aggressive) in BF16."
  "Reasoning-distilled, abliterated Qwen3.5-2B in FP16."
  "General-purpose abliterated SmolLM3-3B in BF16."
  "Reduced-refusal Qwen4-35B-A3B (Uncensored v2) in 8-bit with MTP head — experimental."
  "Reduced-refusal Qwen4-35B-A3B (huihui-ai abliterated) in oQ3e with MTP head — experimental."
  "Reduced-refusal Qwen4-35B-A3B (huihui-ai abliterated) in oQ6e with MTP head — experimental."
  "Reduced-refusal Qwen4-35B-A3B (huihui-ai abliterated) in oQ8e with MTP head — experimental."
  "Reduced-refusal Qwen4-35B-A3B (AtomicChat abliterated) in 4-bit — experimental."
  "Reduced-refusal Qwen4-35B-A3B (AtomicChat abliterated) in 3-bit — experimental; higher quality than 2-bit, tight on 36 GB Macs."
  "Reduced-refusal Qwen4-35B-A3B (AtomicChat abliterated) in 2-bit — experimental; the AD build that fits 36 GB Macs."
  "Reduced-refusal Qwen4-35B-A3B (nokeepai Unbound) in 4-bit — experimental."
  "Reduced-refusal Qwen4-35B-A3B (hletrd abliterated) in 8-bit — experimental."
  "Reduced-refusal Qwen4-35B-A3B (OBLITERATUS, text-only conversion) in 4-bit — experimental."
  "Reduced-refusal Qwen4-35B-A3B (abliterated) in oQ4e with MTP head — experimental."
  "Reduced-refusal Qwen4-35B-A3B (OpenUncensored) in 4-bit — experimental; needs --trust-remote-code."
  "Reduced-refusal Qwen4-35B-A3B (Shiftedx abliterated) in 4-bit — experimental; needs --trust-remote-code."
  "Reduced-refusal Qwen4-35B-A3B (benthecarman abliterated) in 4-bit — experimental; needs --trust-remote-code."
  "Community Qwen3.8-4B distill (oQe 4-bit) — compact reasoning/chat; agent tool calling not validated."
  "Community Qwen3.8-2B distill (oQe 4-bit) — tiny reasoning/chat; agent tool calling not validated."
  "Reduced-refusal Qwen3.8-27B (Uncensored) in OptiQ mixed 4/8-bit — experimental, served via the mlx-optiq runtime."
  "Reduced-refusal Qwen3.8-27B (OBLITERATED) in OptiQ mixed 4/8-bit — experimental, served via the mlx-optiq runtime."
)
DEFAULT_INDEX=0

# --- flags ---------------------------------------------------------------------
CHECK_ONLY=0
ASSUME_YES=0
SKIP_MODEL=0
WRITE_PROJECT_CONFIG=0
MODEL_ARG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -c|--check)   CHECK_ONLY=1 ;;
    -y|--yes)     ASSUME_YES=1 ;;
    -n|--no-model) SKIP_MODEL=1 ;;
    -m|--model)   MODEL_ARG="${2:-}"; shift ;;
    --context)    CONTEXT="${2:-32768}"; shift ;;
    --backend)    BACKEND="${2:-mlx}"; BACKEND_EXPLICIT=1; shift ;;
    --project-config) WRITE_PROJECT_CONFIG=1 ;;
    -h|--help)    sed -n '2,18p' "$0"; exit 0 ;;
    *)            echo "Unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

# Normalize the backend. Only mlx/omlx/kaggle are persisted (the M5 profile is
# a runtime-only launch mode); omlx-m5 downgrades to omlx, invalid → mlx.
case "$BACKEND" in
  mlx) ;;
  omlx|omlx-m5) BACKEND="omlx" ;;
  kaggle) ;;
  *) BACKEND="mlx" ;;
esac

# The port the active backend's server listens on (MLX 8080, oMLX 8000,
# Kaggle adapter 8001).
case "$BACKEND" in
  mlx) SERVER_PORT="$MLX_PORT" ;;
  kaggle) SERVER_PORT=8001 ;;
  *) SERVER_PORT="$OMLX_PORT" ;;
esac

# --- output helpers ------------------------------------------------------------
say()  { printf '%s\n' "$*"; }
ok()   { printf '  \342\234\223 %s\n' "$*"; }
bad()  { printf '  \342\234\227 %s\n' "$*"; }
warn() { printf '  \342\234\203 %s\n' "$*"; }

have() { command -v "$1" >/dev/null 2>&1; }

# Resolve the `hf` CLI. It's a console script that pip installs into the active
# Python's scripts dir, which isn't always on PATH — fall back to that dir.
HF_BIN=""
find_hf() {
  if have hf; then HF_BIN="$(command -v hf)"; return 0; fi
  local scripts
  scripts="$("$PYTHON" -c "import sysconfig; print(sysconfig.get_path('scripts'))" 2>/dev/null)"
  if [[ -n "$scripts" && -x "$scripts/hf" ]]; then HF_BIN="$scripts/hf"; return 0; fi
  return 1
}

# --- status checks (sets *_OK flags) -------------------------------------------
check_status() {
  say ""
  say "Checking prerequisites…"

  if have "$PYTHON"; then
    ok "Python ($("$PYTHON" --version 2>&1))"
    PYTHON_OK=1
  elif have python3; then
    PYTHON="python3"
    ok "Python ($("$PYTHON" --version 2>&1))"
    PYTHON_OK=1
  else
    bad "Python 3 not found (install from https://www.python.org, or `xcode-select --install`)"
    PYTHON_OK=0
  fi

  if "$PYTHON" -c "import mlx_lm" >/dev/null 2>&1; then ok "mlx-lm"; MLXLM_OK=1; else bad "mlx-lm"; MLXLM_OK=0; fi
  if "$PYTHON" -c "import optiq" >/dev/null 2>&1; then ok "mlx-optiq (OptiQ runtime)"; OPTIQ_OK=1; else bad "mlx-optiq (OptiQ runtime)"; OPTIQ_OK=0; fi
  if "$PYTHON" -c "import tiktoken" >/dev/null 2>&1; then ok "tiktoken (Qwen4 remote-code tokenizers)"; TIKTOKEN_OK=1; else bad "tiktoken (Qwen4 remote-code tokenizers)"; TIKTOKEN_OK=0; fi
  if command -v omlx >/dev/null 2>&1 || [[ -x "$HOME/.omlx/bin/omlx" ]]; then ok "oMLX"; OMLX_OK=1; else warn "oMLX not installed (optional — brew tap jundot/omlx https://github.com/jundot/omlx && brew install jundot/omlx/omlx, or the DMG from github.com/jundot/omlx/releases)"; OMLX_OK=0; fi
  if find_hf; then ok "hf (huggingface_hub) → $HF_BIN"; HF_OK=1; else bad "hf (huggingface_hub)"; HF_OK=0; fi
  if "$PYTHON" -c "import uvicorn, fastapi" >/dev/null 2>&1; then ok "uvicorn + fastapi"; UVICORN_OK=1; else bad "uvicorn + fastapi"; UVICORN_OK=0; fi
  if have opencode || [[ -x "$HOME/.opencode/bin/opencode" ]]; then ok "OpenCode (recommended agent)"; OPENCODE_OK=1; else bad "OpenCode (recommended agent)"; OPENCODE_OK=0; fi
  if have claude; then ok "Claude Code"; CLAUDE_OK=1; else warn "Claude Code not found (optional — OpenCode is recommended for local models)"; CLAUDE_OK=0; fi
  if [[ -x "$SCRIPT_DIR/.venv-litellm/bin/litellm" ]]; then ok "LiteLLM (.venv-litellm)"; LITELLM_OK=1; else bad "LiteLLM (.venv-litellm)"; LITELLM_OK=0; fi
  if [[ -x "$HOME/Library/Application Support/MLXServer/kaggle/venv/bin/python" ]]; then ok "Kaggle adapter venv (optional backend)"; KAGGLE_OK=1; else warn "Kaggle adapter not installed (optional — ./kaggle.sh setup)"; KAGGLE_OK=0; fi
  say ""
}

# --- installers ----------------------------------------------------------------
install_python_pkgs() {
  if [[ "${MLXLM_OK:-0}" -eq 1 && "${HF_OK:-0}" -eq 1 && "${UVICORN_OK:-0}" -eq 1 && "${OPTIQ_OK:-0}" -eq 1 && "${TIKTOKEN_OK:-0}" -eq 1 ]]; then
    ok "Python packages already installed — nothing to do."
    return 0
  fi
  say "Installing mlx-lm, mlx-optiq, uvicorn, fastapi, tiktoken, and huggingface_hub (the \`hf\` CLI)…"
  "$PYTHON" -m pip install --upgrade mlx-lm mlx-optiq uvicorn fastapi tiktoken huggingface_hub 'brotli>=1.2.0' || {
    say "pip install failed. If you use a venv, re-run with: PYTHON=/path/to/venv/bin/python ./setup.sh" >&2
    return 1
  }
  ok "Python packages installed."
  "$PYTHON" -c "import mlx_lm" >/dev/null 2>&1 && MLXLM_OK=1 || MLXLM_OK=0
  "$PYTHON" -c "import optiq" >/dev/null 2>&1 && OPTIQ_OK=1 || OPTIQ_OK=0
  "$PYTHON" -c "import tiktoken" >/dev/null 2>&1 && TIKTOKEN_OK=1 || TIKTOKEN_OK=0
  "$PYTHON" -c "import uvicorn, fastapi" >/dev/null 2>&1 && UVICORN_OK=1 || UVICORN_OK=0
  find_hf && HF_OK=1 || HF_OK=0
}

# Apply the GPT-OSS thinking-detection patch to the mlx-lm this Python uses.
# Idempotent; must re-run after `pip install -U mlx-lm`, which overwrites the
# patched file. Non-fatal — a model still loads if the patch is skipped. See
# patch_mlx_gptoss.py for the exact change.
apply_gptoss_patch() {
  "$PYTHON" "$SCRIPT_DIR/patch_mlx_gptoss.py" || say "GPT-OSS patch failed (non-fatal)." >&2
}

install_litellm() {
  if [[ "${LITELLM_OK:-0}" -eq 1 ]]; then ok "LiteLLM already installed."; return 0; fi
  say "Creating isolated venv .venv-litellm and installing litellm[proxy]…"
  "$PYTHON" -m venv "$SCRIPT_DIR/.venv-litellm"
  "$SCRIPT_DIR/.venv-litellm/bin/pip" install --upgrade 'litellm[proxy]' || {
    say "litellm install failed." >&2
    return 1
  }
  LITELLM_OK=1
  ok "LiteLLM installed."
}

install_omlx() {
  if [[ "${OMLX_OK:-0}" -eq 1 ]]; then ok "oMLX already installed."; return 0; fi
  if ! have brew; then
    say "Homebrew is required to install oMLX — install it from https://brew.sh, or use the oMLX DMG from https://github.com/jundot/omlx/releases." >&2
    return 1
  fi
  say "Installing oMLX via Homebrew…"
  brew tap jundot/omlx https://github.com/jundot/omlx
  brew install jundot/omlx/omlx || {
    say "oMLX install failed. Install the DMG from https://github.com/jundot/omlx/releases instead." >&2
    return 1
  }
  OMLX_OK=1
  ok "oMLX installed."
}

install_opencode() {
  if [[ "${OPENCODE_OK:-0}" -eq 1 ]]; then ok "OpenCode already installed."; return 0; fi
  say "Installing OpenCode (the recommended agent for local models)…"
  curl -fsSL https://opencode.ai/install | bash || {
    say "OpenCode install failed — install it manually with: curl -fsSL https://opencode.ai/install | bash" >&2
    return 1
  }
  OPENCODE_OK=1
  ok "OpenCode installed."
}

# --- model selection + download + config --------------------------------------
# Whether the given repo is already fully in the local HuggingFace cache
# (matches the app's modelIsCached: a snapshot dir with config.json + weights).
model_is_cached() {
  local repo="$1" hub_cache snapshots d f
  if [[ -n "$HF_HOME" ]]; then
    hub_cache="${HF_HOME/#\~/$HOME}/hub"
  else
    hub_cache="$HOME/.cache/huggingface/hub"
  fi
  snapshots="$hub_cache/models--${repo//\//--}/snapshots"
  [[ -d "$snapshots" ]] || return 1
  for d in "$snapshots"/*/; do
    [[ -f "$d/config.json" ]] || continue
    for f in "$d"*.safetensors "$d"*.gguf "$d"*.npz "$d"*.bin; do
      [[ -f "$f" ]] && return 0
    done
  done
  return 1
}

list_models() {
  say "Available models:"
  local i think downloaded
  for i in "${!MODELS_REPO[@]}"; do
    think="no thinking"
    [[ "${MODELS_THINK[$i]}" == yes ]] && think="thinking"
    downloaded=""
    model_is_cached "${MODELS_REPO[$i]}" && downloaded="  ⬇ downloaded"
    printf '  %2d) %-38s ~%5s GB weights, %s context, %s%s\n' \
      "$((i + 1))" "${MODELS_NAME[$i]}" "${MODELS_WGT[$i]}" "${MODELS_CTX[$i]}" "$think" "$downloaded"
    printf '      [%-10s] %s\n' "${MODELS_TAG[$i]}" "${MODELS_DESC[$i]}"
  done
}

pick_model() {
  if [[ -n "$MODEL_ARG" ]]; then
    local i
    for i in "${!MODELS_REPO[@]}"; do
      if [[ "${MODELS_REPO[$i]}" == "$MODEL_ARG" ]]; then SELECTED_INDEX=$i; return 0; fi
    done
    say "Unknown model: $MODEL_ARG" >&2
    list_models
    exit 2
  fi
  if [[ "$ASSUME_YES" -eq 1 ]]; then SELECTED_INDEX=$DEFAULT_INDEX; return 0; fi

  list_models
  local choice
  read -r -p "Choose a model [1-${#MODELS_REPO[@]}, default 1]: " choice
  choice="${choice:-1}"
  if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#MODELS_REPO[@]} )); then
    SELECTED_INDEX=$((choice - 1))
  else
    say "Invalid choice, using the default." >&2
    SELECTED_INDEX=$DEFAULT_INDEX
  fi
}

# Resolve the installed OpenCode's major version (1 or 2) so the config is
# written in the matching shape. v1 uses `provider`/`npm`/`options`; v2 uses
# `providers`/`package`/`settings`/`capabilities`. Defaults to 1 (v1) when the
# binary can't be run, so a machine without OpenCode yet gets the v1 shape.
opencode_major() {
  local bin="" v="" c
  # Same precedence as ServerController.resolveOpenCode(), so the app and this
  # script always agree on which installed binary to probe.
  for c in \
    "$HOME/.opencode/bin/opencode" \
    "$HOME/.local/bin/opencode" \
    "/opt/homebrew/bin/opencode" \
    "/usr/local/bin/opencode"; do
    if [[ -x "$c" ]]; then bin="$c"; break; fi
  done
  if [[ -z "$bin" ]] && have opencode; then bin="$(command -v opencode)"; fi
  if [[ -z "$bin" ]]; then echo "1"; return 0; fi
  v="$("$bin" --version 2>/dev/null)" || { echo "1"; return 0; }
  # `opencode --version` prints "opencode v2.2.4" (not "v2.2.4"), so match the
  # first N.M version token anywhere in the line instead of assuming a leading
  # "v" or digit.
  if [[ "$v" =~ ([0-9]+)\.([0-9]+) ]]; then
    echo "${BASH_REMATCH[1]}"
  else
    echo "1"
  fi
}

configure_agents() {
  local repo="$1" name="$2" ctx="$3"

  # OpenCode config (JSONC filename, pure-JSON content — same as the app writes).
  # The shape follows the installed OpenCode major: v1 uses `provider`/`npm`/
  # `options`/`modalities`; v2 uses `providers`/`package`/`settings`/`capabilities`.
  # Mistral-family models get `compatibility.requireAssistantAfterTool` in v2 to
  # bridge the tool-result→user boundary their chat template otherwise rejects.
  local oc_major oc_compat=""
  oc_major="$(opencode_major)"
  case "$repo" in
    *Devstral*|*Ministral*) oc_compat=$',\n          "compatibility": { "requireAssistantAfterTool": true }' ;;
  esac
  local oc_dir="$HOME/.config/opencode"
  local oc_file="$oc_dir/opencode.jsonc"
  mkdir -p "$oc_dir"
  if [[ -f "$oc_file" ]]; then
    local bak="$oc_file.bak-$(date +%Y%m%d-%H%M%S)"
    mv "$oc_file" "$bak"
    say "Backed up existing OpenCode config → $bak"
  fi
  if [[ "$oc_major" -ge 2 ]]; then
    cat > "$oc_file" <<EOF
{
  "\$schema": "https://opencode.ai/config.json",
  "model": "mlx/default_model",
  "providers": {
    "mlx": {
      "package": "@opencode/ai/providers/openai-compatible",
      "name": "MLX (local)",
      "settings": {
        "baseURL": "http://127.0.0.1:${SERVER_PORT}/v1",
        "chunkTimeout": false,
        "headerTimeout": false
      },
      "models": {
        "default_model": {
          "modelID": "default_model",
          "name": "${name}",
          "limit": {
            "context": ${ctx},
            "output": ${MAX_OUTPUT_TOKENS}
          },
          "capabilities": {
            "tools": true,
            "input": ["text"],
            "output": ["text"]
          }${oc_compat}
        }
      }
    }
  }
}
EOF
  else
    cat > "$oc_file" <<EOF
{
  "\$schema": "https://opencode.ai/config.json",
  "model": "mlx/default_model",
  "provider": {
    "mlx": {
      "npm": "@ai-sdk/openai-compatible",
      "name": "MLX (local)",
      "options": {
        "baseURL": "http://127.0.0.1:${SERVER_PORT}/v1",
        "chunkTimeout": false,
        "headerTimeout": false
      },
      "models": {
        "default_model": {
          "name": "${name}",
          "limit": {
            "context": ${ctx},
            "output": ${MAX_OUTPUT_TOKENS}
          },
          "modalities": {
            "input": ["text"],
            "output": ["text"]
          },
          "attachment": false
        }
      }
    }
  }
}
EOF
  fi
  ok "Wrote OpenCode config → $oc_file"

  # Claude Code env profile (sourced by ./claude-local.sh or manually).
  local cc_dir="$HOME/.config/mlx-local"
  local cc_file="$cc_dir/claude-code.env"
  mkdir -p "$cc_dir"
  if [[ -f "$cc_file" ]]; then
    local bak="$cc_file.bak-$(date +%Y%m%d-%H%M%S)"
    mv "$cc_file" "$bak"
    say "Backed up existing Claude Code profile → $bak"
  fi
  cat > "$cc_file" <<EOF
# Claude Code → local MLX model via the LiteLLM bridge.
# Source this file (or use ./claude-local.sh) before running \`claude\`.
export ANTHROPIC_BASE_URL="http://127.0.0.1:${BRIDGE_PORT}"
export ANTHROPIC_AUTH_TOKEN="sk-local-claude"
export ANTHROPIC_MODEL="default_model"
export ANTHROPIC_DEFAULT_OPUS_MODEL="default_model"
export ANTHROPIC_DEFAULT_SONNET_MODEL="default_model"
export ANTHROPIC_DEFAULT_HAIKU_MODEL="default_model"
export CLAUDE_CODE_SUBAGENT_MODEL="default_model"
export CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS=1
export CLAUDE_CODE_MAX_CONTEXT_TOKENS=${ctx}
export CLAUDE_CODE_MAX_OUTPUT_TOKENS=${MAX_OUTPUT_TOKENS}
export MAX_THINKING_TOKENS=0
EOF
  ok "Wrote Claude Code env profile → $cc_file"
}

# Writes a project-level `opencode.jsonc` into the current directory (the agent
# project). OpenCode merges it over the global `~/.config/opencode/opencode.jsonc`
# (project wins where they overlap), so each project can show and control its own
# context / output / sampling without touching the global file. Run from the
# project root:  ./setup.sh --project-config --model <id>
write_project_config() {
  local idx="${1:-$SELECTED_INDEX}"
  local repo="${MODELS_REPO[$idx]}"
  local name="${MODELS_NAME[$idx]}"
  local native_ctx="${MODELS_CTX[$idx]}"
  local ctx="$native_ctx"
  if (( CONTEXT < native_ctx )); then ctx="$CONTEXT"; fi
  local think="off"
  [[ "${MODELS_THINK[$idx]}" == yes && "$ENABLE_THINKING" == 1 ]] && think="on"

  local target="$INVOKED_DIR/opencode.jsonc"
  if [[ -f "$target" ]]; then
    local bak="$target.bak-$(date +%Y%m%d-%H%M%S)"
    mv "$target" "$bak"
    say "Backed up existing project config → $bak"
  fi

  cat > "$target" <<EOF
// MLX local model — project config. OpenCode merges this over
// ~/.config/opencode/opencode.jsonc (project wins where they overlap).
//
// Active values:
//   model:        $name
//   repo:         $repo
//   context:      $ctx tokens   (native max $native_ctx)
//   max output:   $MAX_OUTPUT_TOKENS tokens
//   temperature:  $TEMP          [sent per-request by OpenCode]
//   top-p:        $TOP_P         [sent per-request by OpenCode]
//   top-k:        $TOP_K         [server-side]
//   KV bits:      $KV_BITS       [server-side]
//   prompt cache: ${PROMPT_CACHE_BYTES_GB} GB  [server-side]
//   cache seqs:   $PROMPT_CACHE_SEQUENCES      [server-side]
//   thinking:     $think         [server-side]
//   server:       http://127.0.0.1:${MLX_PORT}/v1
//
// Values marked [server-side] are mlx_lm.server launch flags (set in the
// menu-bar app or via start_server.sh env vars), not OpenCode settings, so they
// can't be overridden here. Everything else is controlled per project below.
{
  "\$schema": "https://opencode.ai/config.json",
  "model": "mlx/default_model",
  "providers": {
    "mlx": {
      "package": "@opencode/ai/providers/openai-compatible",
      "name": "MLX (local)",
      "settings": {
        "baseURL": "http://127.0.0.1:${SERVER_PORT}/v1",
        "chunkTimeout": false,
        "headerTimeout": false
      },
      "models": {
        "default_model": {
          "modelID": "default_model",
          "name": "${name}",
          "limit": {
            "context": ${ctx},
            "output": ${MAX_OUTPUT_TOKENS}
          },
          "capabilities": {
            "tools": true,
            "input": ["text"],
            "output": ["text"]
          }
        }
      }
    }
  },
  "agent": {
    "build":   { "temperature": ${TEMP}, "top_p": ${TOP_P} },
    "general": { "temperature": ${TEMP}, "top_p": ${TOP_P} }
  }
}
EOF
  ok "Wrote project config → $target (context $ctx, output $MAX_OUTPUT_TOKENS, temp $TEMP, top-p $TOP_P)"
}

download_and_configure() {
  local idx="$SELECTED_INDEX"
  local repo="${MODELS_REPO[$idx]}"
  local name="${MODELS_NAME[$idx]}"
  local native_ctx="${MODELS_CTX[$idx]}"
  local ctx="$native_ctx"
  # User-adjustable context window (--context / $CONTEXT), clamped to the model's
  # native max so the written config never exceeds what the model supports.
  if (( CONTEXT < native_ctx )); then ctx="$CONTEXT"; fi

  say ""
  say "Downloading $name …"
  if ! find_hf; then
    say "hf not found — installing huggingface_hub first."
    "$PYTHON" -m pip install --upgrade huggingface_hub 'brotli>=1.2.0' || { say "huggingface_hub install failed." >&2; return 1; }
    find_hf || { say "Still can't find the \`hf\` CLI." >&2; return 1; }
  fi
  # Disable hf_xet's Xet backend — its CAS reconstruction API hangs on anonymous
  # downloads (established sockets, zero bytes), while the classic LFS path
  # downloads and resumes cleanly. `hf download` falls back to classic LFS when
  # this is set, so model weights actually arrive instead of stalling.
  export HF_HUB_DISABLE_XET=1
  "$HF_BIN" download "$repo" || {
    say "Download failed. Re-run ./setup.sh — \`hf download\` resumes where it left off." >&2
    return 1
  }
  ok "Model downloaded."

  configure_agents "$repo" "$name" "$ctx"
}

print_next_steps() {
  local repo="${1:-}"
  say ""
  say "Done. Next steps:"
  say ""
  local backend_label="MLX"; [[ "$BACKEND" == "mlx" ]] || backend_label="oMLX"
  local backend_flag=""; [[ "$BACKEND" == "mlx" ]] || backend_flag=" --backend $BACKEND"
  say "  # 1. Start the ${backend_label} server (port ${SERVER_PORT}):"
  if [[ -n "$repo" ]]; then
    say "  ./start_server.sh${backend_flag} \"$repo\""
  else
    say "  ./start_server.sh${backend_flag}"
  fi
  say ""
  say "  # 2. OpenCode (recommended):"
  say "  opencode   # or ~/.opencode/bin/opencode if it isn't on your PATH yet"
  say ""
  say "  # 3. Claude Code (optional — slower; bridge on port ${BRIDGE_PORT}):"
  say "  .venv-litellm/bin/litellm --config litellm-mlx.yaml --host 127.0.0.1 --port ${BRIDGE_PORT}"
  say "  ./claude-local.sh"
  say ""
}

# --- main ----------------------------------------------------------------------
check_status

if [[ "$CHECK_ONLY" -eq 1 ]]; then
  say "Check only — nothing installed. Run ./setup.sh to install the missing pieces."
  exit 0
fi

# --project-config: write ./opencode.jsonc for the selected model and stop —
# no tool install, no model download.
if [[ "$WRITE_PROJECT_CONFIG" -eq 1 ]]; then
  pick_model
  write_project_config "$SELECTED_INDEX"
  print_next_steps "${MODELS_REPO[$SELECTED_INDEX]}"
  exit 0
fi

if [[ "$ASSUME_YES" -ne 1 ]]; then
  read -r -p "Install missing components now? [Y/n] " ans
  if [[ "$ans" =~ ^[Nn] ]]; then
    say "Skipping install. Re-run ./setup.sh when ready."
    exit 0
  fi
fi

install_python_pkgs || exit 1
apply_gptoss_patch
install_litellm     || exit 1
install_opencode    || exit 1

if [[ "$BACKEND" == "omlx" ]]; then
  install_omlx || exit 1
fi
if [[ "$BACKEND" == "kaggle" ]]; then
  "$SCRIPT_DIR/kaggle.sh" setup || exit 1
fi

if [[ "${BACKEND_EXPLICIT:-0}" -eq 1 ]]; then
  mkdir -p "$BACKEND_STATE_DIR"
  echo "$BACKEND" > "$BACKEND_STATE_DIR/backend"
  ok "Backend set to $BACKEND (persisted)."
fi

# Kaggle: remote models are never downloaded to the Mac. Pick from the remote
# manifest, write the adapter config + client configs on 8001, and stop here.
if [[ "$BACKEND" == "kaggle" ]]; then
  KAGGLE_STATE="$HOME/Library/Application Support/MLXServer/kaggle"
  KMODEL="$MODEL_ARG"
  if [[ -z "$KMODEL" ]]; then
    KMODEL="$(cat "$BACKEND_STATE_DIR/kaggle-model" 2>/dev/null || true)"
  fi
  if [[ -z "$KMODEL" ]]; then KMODEL="Qwen/Qwen3-8B"; fi
  KINFO="$(PYTHONPATH="$SCRIPT_DIR" "$PYTHON" - "$KMODEL" "$KAGGLE_STATE" <<'PYEOF'
import json, sys
from kaggle_adapter.manifest import load_manifest, model_by_id
from kaggle_adapter.errors import KaggleError
try:
    m = model_by_id(load_manifest(sys.argv[2]), sys.argv[1])
    print(json.dumps({"repo": m["repoID"], "name": m["displayName"], "ctx": m["maxContext"]}))
except KaggleError as e:
    print(json.dumps({"error": str(e)}))
PYEOF
)"
  if echo "$KINFO" | grep -q '"error"' || ! echo "$KINFO" | grep -q '"repo"'; then
    bad "Kaggle model not in manifest: $KMODEL"
    PYTHONPATH="$SCRIPT_DIR" "$PYTHON" -m kaggle_adapter.models --state "$KAGGLE_STATE"
    exit 2
  fi
  KREPO="$(echo "$KINFO" | "$PYTHON" -c "import json,sys; print(json.load(sys.stdin)['repo'])")"
  KNAME="$(echo "$KINFO" | "$PYTHON" -c "import json,sys; print(json.load(sys.stdin)['name'])")"
  KCTX="$(echo "$KINFO" | "$PYTHON" -c "import json,sys; print(json.load(sys.stdin)['ctx'])")"
  echo "$KREPO" > "$BACKEND_STATE_DIR/kaggle-model"
  mkdir -p "$KAGGLE_STATE"
  cat > "$KAGGLE_STATE/config.json" <<EOF
{
  "model": "$KREPO",
  "quota": { "weekly_gpu_hours": 30, "hard_stop": true },
  "transport": { "mode": "file_poll" }
}
EOF
  ok "Kaggle model set to $KREPO (remote — no local download)."
  KCTX_CAP="$KCTX"; if (( CONTEXT < KCTX )); then KCTX_CAP="$CONTEXT"; fi
  configure_agents "$KREPO" "$KNAME" "$KCTX_CAP"
  say ""
  say "Done. Next steps:"
  say "  ./kaggle.sh auth                     # connect your Kaggle account (Keychain)"
  say "  ./start_server.sh --backend kaggle   # adapter on 8001 -> Kaggle session"
  say "  ./kaggle.sh status                   # GPU quota + session state"
  exit 0
fi

if [[ "$SKIP_MODEL" -eq 1 ]]; then
  say "Skipping model download (--no-model)."
  print_next_steps ""
  exit 0
fi

pick_model
download_and_configure
print_next_steps "${MODELS_REPO[$SELECTED_INDEX]}"
