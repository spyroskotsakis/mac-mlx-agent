#!/usr/bin/env bash
# Start the local MLX-LM server (OpenAI-compatible) on port 8080.
# Usage: ./start_server.sh [model]
set -euo pipefail

# Default is the Qwen3.5-35B-A3B MoE, chosen for its reliable OpenCode/Xcode
# agent loop. It emits the `<tool_call>\n<function=…>` XML tool
# format that mlx_lm.server's qwen3_coder parser is built for, and its chat
# template carries an explicit "<IMPORTANT>: MUST be nested within <tool_call>"
# reminder, so structured tool calls come out reliably.
#
# For agentic use, two coder models are NOT reliable under OpenCode's long
# ~20-tool prompt: Qwen3-Coder-30B-A3B drops the <tool_call> wrapper (it is
# still offered, with an agent-capability warning in the picker, but don't use
# it for agents), and Qwen2.5-Coder-14B wrapped its call in <tools> instead of
# <tool_call> and was removed from the picker. Both come back as plain text and
# stall the agent loop.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODEL=""
BACKEND_ARG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --backend) BACKEND_ARG="${2:-mlx}"; shift 2 ;;
    *) MODEL="$1"; shift ;;
  esac
done
MODEL="${MODEL:-mlx-community/Qwen3.5-35B-A3B-4bit}"
PORT="${PORT:-8080}"
OMLX_PORT="${OMLX_PORT:-8000}"
# oMLX memory-guard tier (off/safe/balanced/aggressive). Balanced (oMLX's default)
# keeps ~8% of RAM free and refuses models that don't fit; aggressive keeps ~2% and
# compresses other apps' memory to fit a bigger model; off disables the guard.
MEMORY_GUARD="${MEMORY_GUARD:-balanced}"
BACKEND="${BACKEND_ARG:-$(cat "$HOME/.config/mac-mlx-agent/backend" 2>/dev/null || echo mlx)}"
# Normalize: mlx / omlx / omlx-m5 / kaggle are valid; anything else falls back to mlx.
case "$BACKEND" in
  mlx|omlx|omlx-m5|kaggle) ;;
  *) BACKEND="mlx" ;;
esac

# The server ships the same models as the menu-bar app (MLXServer/) and the
# `./setup.sh` picker — 84 total. Pass any of their ids to `./start_server.sh <id>`.
# The server reads each model's own max context from its config, so no context
# flag is needed here. Only the client needs a matching value (OpenCode's
# `limit.context`) — setup.sh (--context, default 32768) / the app's Context
# window setting write that for you; set it by hand only if you configure
# OpenCode without them. Thinking mode applies only to
# the Qwen3 family (see THINKING_MODELS below).

# Backend-aware banner: oMLX listens on 8000 and names models with "--";
# the Kaggle adapter listens on 8001 and serves the manifest under default_model.
if [[ "$BACKEND" == "mlx" ]]; then
  ACTIVE_PORT="$PORT"
  BACKEND_NAME="MLX"
  SMOKE_MODEL="default_model"
elif [[ "$BACKEND" == "kaggle" ]]; then
  ACTIVE_PORT=8001
  BACKEND_NAME="Kaggle"
  SMOKE_MODEL="default_model"
else
  ACTIVE_PORT="$OMLX_PORT"
  BACKEND_NAME="oMLX"
  SMOKE_MODEL="${MODEL//\//--}"
fi

echo "Starting ${BACKEND_NAME} server for: $MODEL"
echo "Listening on http://127.0.0.1:${ACTIVE_PORT}  (OpenAI API at /v1)"
echo "Smoke test:"
echo "  curl http://127.0.0.1:${ACTIVE_PORT}/v1/chat/completions \\"
echo "    -H 'Content-Type: application/json' \\"
echo "    -d '{\"model\":\"${SMOKE_MODEL}\",\"messages\":[{\"role\":\"user\",\"content\":\"Hello!\"}]}'"
echo

# Quantize the KV cache to 4 bits by default. Needed for the 35B-A3B MoE (its
# full-precision KV cache overflows Metal memory on Macs where the model and its
# KV cache don't both fit — "Insufficient Memory" -> "generation thread died").
# KV_BITS=8 trades RAM for quality; KV_BITS=2 saves the most RAM; KV_BITS=0 (or
# empty) runs a full-precision (16-bit) KV cache — only for small models on Macs
# with RAM to spare. Rotating-KV models (ROTATING_KV_MODELS) always skip it.
KV_BITS="${KV_BITS:-4}"

# Cap output at 8192 tokens. Agents spend tokens on reasoning before their tool
# call; lower caps truncate the tool call mid-generation ("No function provided"),
# which breaks OpenCode's agent loop. All Qwen3-family models here generate at
# most 32768 tokens per response — the same ceiling the app's Max tokens field
# enforces — so keep this at or below 32768.
MAX_TOKENS="${MAX_TOKENS:-8192}"

# Memory-safety caps, matching the app's safe default: serve one request at a
# time and bound the prompt cache, so a large model can't exhaust unified memory
# the way two agents prefilling together would. The app makes these
# user-configurable (Model settings → "Allow concurrent requests"); the terminal
# path keeps them fixed at the safe values. Override PROMPT_CACHE_BYTES_GB if
# your prompt is much larger than ~3 GB of 4-bit KV (e.g. Claude Code's ~85k
# system prompt wants ~2× the default).
PROMPT_CACHE_BYTES_GB="${PROMPT_CACHE_BYTES_GB:-6}"

# Number of distinct prompt/KV sequences the cache retains (--prompt-cache-size).
# 10 matches mlx-lm's own default; it's bounded by PROMPT_CACHE_BYTES_GB above.
PROMPT_CACHE_SEQUENCES="${PROMPT_CACHE_SEQUENCES:-10}"

# Sampling params. mlx_lm.server IGNORES the model's generation_config.json and
# defaults to GREEDY decoding (temp 0.0, top_p 1.0, top_k 0) with NO repetition
# penalty — the classic recipe for a repetition loop ("the same phrase forever").
# A modest temp (0.2) keeps output deterministic enough for reliable tool calls
# while breaking the greedy repetition loop. The MODEL (Qwen3.5, not the older
# Qwen3/2.5 coders) is what makes the tool-call FORMAT reliable — see the model
# note above. Raise TEMP toward ~1.0 for creative (non-agent) use.
TEMP="${TEMP:-0.2}"
TOP_P="${TOP_P:-0.8}"
TOP_K="${TOP_K:-20}"

# Thinking mode — the same toggle as the menu-bar app, default off. Only the
# Qwen3-family chat templates accept `enable_thinking`, so the flag is passed for
# those models only (see THINKING_MODELS below); for Coder / Ministral / Gemma /
# Llama / Devstral it's meaningless and is omitted. mlx-lm ≥ 0.32 keeps the answer
# clean either way: with thinking on it emits the reasoning in a separate
# `reasoning` field, so agents still see a clean answer. It just burns extra
# reasoning tokens per turn (slower + more KV cache), so it stays off.
ENABLE_THINKING="${ENABLE_THINKING:-false}"

# Models whose chat template accepts `enable_thinking` (the Qwen3 family, Qwen4,
# and the other thinking models listed here).
THINKING_MODELS=(
  "mlx-community/Qwen3.5-35B-A3B-4bit"
  "mlx-community/Qwen3.6-35B-A3B-4bit"
  "mlx-community/Qwen3.8-27B-4bit"
  "mlx-community/Qwen3-14B-4bit"
  "mlx-community/Qwen3.5-9B-4bit"
  "mlx-community/Qwen3.5-4B-4bit"
  "mlx-community/Qwen3.5-2B-4bit"
  "Foresee/Qwen3.8-9B-heretic-uncensored-5bit-MLX"
  "avan-ag/Qwen3.5-4B-Uncensored-MLX-4bit"
  "froggeric/Qwen3.6-35B-A3B-Uncensored-Heretic-MLX-4bit"
  "FrostWolfAI/Frost-Cyber-Mini-Uncensored-v1.1-MLX-8bit"
  "RolanDorisTech/Qwen3.8-4B-Distill-MLX-4bit"
  "RolanDorisTech/Qwen3.8-2B-Distill-MLX-4bit"
  "mlx-community/Qwen3.8-27B-Uncensored-OptiQ-4bit"
  "mlx-community/Qwen3.8-27B-OBLITERATED-OptiQ-4bit"
  "MK4-Research/LOREA-cyber-v5.5"
  "sahilchachra/Qwensploit-V2-9B-MXFP4"
  "peculiar-ragdoll/Cyber-Tiel-Coder-35B-A3B-MLX-oQ4e"
  "FrostWolfAI/Frost-Cyber-Mini-Uncensored-v1.1-MLX"
  "cmdhawk/Cyber-Ornith-1.5-9B-OBLITERATED-MLX-6bit"
  "sahilchachra/Qwensploit-V2-9B-MXFP8"
  "UraionLabs/Uraion-Cyber-V1.0-MLX-oQ4e"
  "TheCluster/Qwen3.5-2B-Uncensored-HauhauCS-Aggressive-MLX-bf16"
  "mlx-community/SmolLM3-3B-abliterated-bf16"
  "mlx-community/Apertus-8B-Instruct-2509-bf16"
  "ornith-ai/Ornith-1.5-35B-A3B-MLX-4bit"
  "mlx-community/GLM-4.7-Flash-4bit"
  "mlx-community/glm-4.7-flash-abliterated-8bit"
  "mlx-community/GLM-4.7-Flash-Derestricted-8bit-gs32"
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
)

supports_thinking() {
  local m
  for m in "${THINKING_MODELS[@]}"; do
    if [[ "$m" == "$MODEL" ]]; then
      return 0
    fi
  done
  return 1
}

# Models whose KV cache is mlx_lm's RotatingKVCache (Gemma 4, Ministral 3,
# Llama 3.2 and GPT-OSS's sliding-window layers). Rotating caches have no
# quantized form yet — passing --kv-bits raises "RotatingKVCache Quantization
# NYI" on the first request — so it's omitted for them and they run a
# full-precision cache.
ROTATING_KV_MODELS=(
  "mlx-community/gemma-4-12B-it-qat-4bit"
  "mlx-community/Ministral-3-8B-Instruct-2512-4bit"
  "mlx-community/gemma-4-e4b-it-4bit"
  "mlx-community/gemma-4-e2b-it-4bit"
  "mlx-community/Ministral-3-3B-Instruct-2512-4bit"
  "mlx-community/Llama-3.2-3B-Instruct-4bit"
  "mlx-community/gemma-4-26B-A4B-it-qat-4bit"
  "mlx-community/gemma-4-26b-a4b-it-4bit"
  "mlx-community/gpt-oss-120b-MXFP4-Q8"
  "mlx-community/gpt-oss-20b-MXFP4-Q8"
  "FrostWolfAI/Frost-Cyber-Mini-Uncensored-v1.1-MLX-8bit"
  "FrostWolfAI/Frost-Cyber-Mini-Uncensored-v1.1-MLX"
)

uses_rotating_kv() {
  local m
  for m in "${ROTATING_KV_MODELS[@]}"; do
    if [[ "$m" == "$MODEL" ]]; then
      return 0
    fi
  done
  return 1
}

# Mistral-family models whose chat template enforces strict user/assistant role
# alternation and raises "conversation roles must alternate" (a 404 through
# mlx_lm.server) on OpenCode's tool-call follow-ups. They're served with a
# lenient copy of the template instead — same [SYSTEM_PROMPT]/[INST]/[TOOL_CALLS]
# token format, alternation check removed. Keep in sync with
# `lenientMistralChatTemplate` in MLXServer/MLXServer/ServerController.swift.
MISTRAL_MODELS=(
  "mlx-community/Devstral-Small-2-24B-Instruct-2512-4bit"
  "mlx-community/Ministral-3-8B-Instruct-2512-4bit"
  "mlx-community/Ministral-3-3B-Instruct-2512-4bit"
)

uses_mistral_lenient_template() {
  local m
  for m in "${MISTRAL_MODELS[@]}"; do
    if [[ "$m" == "$MODEL" ]]; then
      return 0
    fi
  done
  return 1
}

# OptiQ-quantized models (mixed 4/8-bit per layer) carry an MTP sidecar that
# stock `mlx_lm.server` can't load. `import optiq` registers the architecture +
# sidecar, so these are launched through `python -c "import optiq; …"` instead of
# the `mlx_lm.server` console script (see the exec at the bottom).
OPTIQ_MODELS=(
  "mlx-community/Qwen3.8-27B-Uncensored-OptiQ-4bit"
  "mlx-community/Qwen3.8-27B-OBLITERATED-OptiQ-4bit"
)

uses_optiq() {
  local m
  for m in "${OPTIQ_MODELS[@]}"; do
    if [[ "$m" == "$MODEL" ]]; then
      return 0
    fi
  done
  return 1
}

# Qwen4 (model_type qwen4_moe) checkpoints. No released mlx-lm ships that
# architecture yet (upstream PR ml-explore/mlx-lm#2140 is still open), so on the
# MLX backend these launch through the vendored registration in mlx_qwen4/ —
# the same hand-off as OptiQ: register first, then mlx_lm.server.main(). oMLX
# (>= 0.8.5) runs them natively. Keep in sync with `requiresQwen4` in
# MLXServer/MLXServer/ServerController.swift.
QWEN4_MODELS=(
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
)

uses_qwen4() {
  local m
  for m in "${QWEN4_MODELS[@]}"; do
    if [[ "$m" == "$MODEL" ]]; then
      return 0
    fi
  done
  return 1
}

# Repos that ship a custom remote-code tokenizer (auto_map in
# tokenizer_config.json — the Qwen4 oQ-e/affine8 builds and some third-party
# converts). mlx_lm.server refuses to load them without --trust-remote-code,
# and the tokenizer needs the `tiktoken` package. Keep in sync with
# `requiresTrustRemoteCode` in MLXServer/MLXServer/ServerController.swift.
TRUST_REMOTE_CODE_MODELS=(
  "mlx-community/Qwen4-35B-A3B-oQ3e-mtp"
  "mlx-community/Qwen4-35B-A3B-oQ4e-mtp"
  "mlx-community/Qwen4-35B-A3B-oQ5e-mtp"
  "mlx-community/Qwen4-35B-A3B-oQ6e-mtp"
  "mlx-community/Qwen4-35B-A3B-oQ8e-mtp"
  "mlx-community/Qwen4-35B-A3B-affine8-mtp"
  "Chungulus/Qwen4-35B-A3B-Uncensored-MLX-4bit"
  "Shiftedx/Qwen4-35B-A3B-MLX-4bit-Abliterated"
  "benthecarman/Qwen4-35B-A3B-uncensored-MLX-4bit"
)

uses_trust_remote_code() {
  local m
  for m in "${TRUST_REMOTE_CODE_MODELS[@]}"; do
    if [[ "$m" == "$MODEL" ]]; then
      return 0
    fi
  done
  return 1
}

# The lenient template (see MISTRAL_MODELS above) is read into a variable and
# passed verbatim via --chat-template. It is the exact same template embedded as
# `lenientMistralChatTemplate` in MLXServer/MLXServer/ServerController.swift.
LENIENT_MISTRAL_TEMPLATE=''
if uses_mistral_lenient_template; then
  read -r -d '' LENIENT_MISTRAL_TEMPLATE <<'JINJA' || true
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
JINJA
fi

ARGS=(--model "$MODEL" --port "$PORT" --host "127.0.0.1" \
  --max-tokens "$MAX_TOKENS" \
  --temp "$TEMP" \
  --top-p "$TOP_P" \
  --top-k "$TOP_K" \
  --prompt-concurrency 1 \
  --decode-concurrency 1 \
  --prompt-cache-bytes "${PROMPT_CACHE_BYTES_GB}GB" \
  --prompt-cache-size "$PROMPT_CACHE_SEQUENCES")
if ! uses_rotating_kv && [[ -n "$KV_BITS" && "$KV_BITS" != "0" ]]; then
  ARGS+=(--kv-bits "$KV_BITS")
fi
if supports_thinking; then
  ARGS+=(--chat-template-args "{\"enable_thinking\":${ENABLE_THINKING}}")
fi
if uses_trust_remote_code; then
  ARGS+=(--trust-remote-code)
fi
if uses_mistral_lenient_template; then
  ARGS+=(--chat-template "$LENIENT_MISTRAL_TEMPLATE")
fi

# Disable hf_xet's Xet backend — its CAS reconstruction API hangs on anonymous
# downloads, so a model mlx_lm.server auto-downloads on first launch would stall
# at 0 bytes. The classic LFS path downloads and resumes cleanly instead.
export HF_HUB_DISABLE_XET=1

# MLX probes for MPI at import (distributed multi-node inference) and warns when
# it finds MPICH (Anaconda sometimes ships it) instead of Open MPI. This is a
# single-machine server, so disable the probe — no warning, no MPI.
export MLX_MPI_LIBNAME="/nonexistent/libmpi.dylib"

if [[ "$BACKEND" == "kaggle" ]]; then
  KAGGLE_STATE="$HOME/Library/Application Support/MLXServer/kaggle"
  KPY="$KAGGLE_STATE/venv/bin/python"
  [[ -x "$KPY" ]] || { echo "Kaggle runtime not installed. Run: ./kaggle.sh setup (or ./setup.sh --backend kaggle)" >&2; exit 1; }
  # Remote model: explicit arg > persisted choice > manifest baseline. The
  # local default model id is not a remote repo — treat it as "no argument".
  KMODEL="$MODEL"
  if [[ -z "$KMODEL" || "$KMODEL" == "mlx-community/Qwen3.5-35B-A3B-4bit" ]]; then
    KMODEL="$(cat "$HOME/.config/mac-mlx-agent/kaggle-model" 2>/dev/null || true)"
  fi
  [[ -n "$KMODEL" ]] || KMODEL="Qwen/Qwen3-8B"
  PYTHONPATH="$SCRIPT_DIR" "$KPY" - "$KMODEL" "$KAGGLE_STATE" <<'PYEOF' || exit 2
import json, sys
from kaggle_adapter.manifest import load_manifest, model_by_id
from kaggle_adapter.errors import KaggleError
from kaggle_adapter.paths import resolve_state_dir
try:
    m = model_by_id(load_manifest(sys.argv[2]), sys.argv[1])
except KaggleError as e:
    print(f"Kaggle model rejected: {e}", file=sys.stderr)
    sys.exit(2)
paths = resolve_state_dir(sys.argv[2])
paths.ensure()
cfg = {"model": m["repoID"], "quota": {"weekly_gpu_hours": 30, "hard_stop": True},
       "transport": {"mode": "file_poll"}}
paths.config_json.write_text(json.dumps(cfg, indent=2) + "\n")
print(f"Kaggle model: {m['repoID']} ({m['displayName']})")
PYEOF
  mkdir -p "$HOME/.config/mac-mlx-agent"
  echo "$KMODEL" > "$HOME/.config/mac-mlx-agent/kaggle-model"
  echo "GPU quota before start:"
  PYTHONPATH="$SCRIPT_DIR" "$KPY" -m kaggle_adapter.status --state "$KAGGLE_STATE" | sed -n '3,5p'
  PYTHONPATH="$KAGGLE_STATE/runtime" KAGGLE_STATE_DIR="$KAGGLE_STATE" \
    "$KPY" -m kaggle_adapter --port 8001 --state "$KAGGLE_STATE" &
  ADAPTER_PID=$!
  trap 'kill $ADAPTER_PID 2>/dev/null' INT TERM
  HEALTHY=0
  for _ in $(seq 1 600); do
    if curl -fsS --max-time 2 http://127.0.0.1:8001/v1/models >/dev/null 2>&1; then HEALTHY=1; break; fi
    kill -0 "$ADAPTER_PID" 2>/dev/null || { echo "Adapter exited early — see $KAGGLE_STATE/logs/adapter.log" >&2; exit 1; }
    sleep 1
  done
  [[ "$HEALTHY" == 1 ]] || { echo "Adapter did not become healthy on 8001." >&2; kill "$ADAPTER_PID" 2>/dev/null; exit 1; }
  echo "kaggle" > "$HOME/.config/mac-mlx-agent/backend"
  echo "Kaggle adapter healthy on http://127.0.0.1:8001 (backend persisted). Ctrl+C stops it."
  wait "$ADAPTER_PID"
  exit $?
fi

if [[ "$BACKEND" == "omlx" || "$BACKEND" == "omlx-m5" ]]; then
  OMLX_BIN="$(command -v omlx || echo "$HOME/.omlx/bin/omlx")"
  [[ -x "$OMLX_BIN" ]] || { echo "oMLX is not installed. Run: ./setup.sh --backend omlx (or brew install jundot/omlx/omlx)" >&2; exit 1; }
  # M5 gate: downgrade omlx-m5 to omlx on a non-M5 chip.
  if [[ "$BACKEND" == "omlx-m5" ]] && ! sysctl -n machdep.cpu.brand_string 2>/dev/null | grep -Eq '^Apple M5([[:space:]]|$)'; then
    echo "Not an M5 Mac — running plain omlx." >&2
    BACKEND="omlx"
  fi
  mkdir -p "$HOME/.config/mac-mlx-agent/omlx/models"
  # Qwen4 (qwen4_moe) support landed in oMLX 0.8.5; older versions can't load it.
  if uses_qwen4; then
    OMLX_VER="$("$OMLX_BIN" --version 2>/dev/null | awk '{print $NF}' | sed 's/[^0-9.].*//')"
    if [[ -n "$OMLX_VER" && "$(printf '%s\n' "0.8.5" "$OMLX_VER" | sort -V | head -n1)" != "0.8.5" ]]; then
      echo "Qwen4 needs oMLX 0.8.5 or newer (installed: $OMLX_VER)." >&2
      echo "Upgrade: brew install jundot/omlx/omlx, or the DMG from https://github.com/jundot/omlx/releases" >&2
      echo "(The MLX backend serves Qwen4 without oMLX: ./start_server.sh \"$MODEL\")" >&2
      exit 1
    fi
  fi
  exec env OMLX_BASE_PATH="$HOME/.config/mac-mlx-agent/omlx" \
    OMLX_API_KEY="sk-omlx-cli" \
    "$OMLX_BIN" serve --host 127.0.0.1 --port "$OMLX_PORT" \
    --model-dir "$HOME/.config/mac-mlx-agent/omlx/models" --headless \
    --paged-ssd-cache-max-size 20GB --memory-guard "$MEMORY_GUARD"
fi

if uses_optiq; then
  # Launch through the same Python interpreter that backs `mlx_lm.server` (read
  # from its shebang), with the registration import first — the model cards'
  # documented hand-off: `import optiq; from mlx_lm.server import main; main()`.
  MLX_SERVER_BIN="$(command -v mlx_lm.server)"
  MLX_PYTHON="$(head -1 "$MLX_SERVER_BIN" 2>/dev/null | sed 's/^#!//' | tr -d '[:space:]')"
  exec "${MLX_PYTHON:-python3}" -c "import optiq; from mlx_lm.server import main; main()" "${ARGS[@]}"
elif uses_qwen4; then
  # Same hand-off as OptiQ, registering the vendored Qwen4 architecture from
  # mlx_qwen4/ (repo root) in memory before the server starts. Nothing in
  # site-packages is modified; a future mlx-lm release with native qwen4_moe
  # support takes precedence automatically.
  MLX_SERVER_BIN="$(command -v mlx_lm.server)"
  MLX_PYTHON="$(head -1 "$MLX_SERVER_BIN" 2>/dev/null | sed 's/^#!//' | tr -d '[:space:]')"
  exec "${MLX_PYTHON:-python3}" -c "import sys; sys.path.insert(0, '$SCRIPT_DIR'); from mlx_qwen4 import register; register(); from mlx_lm.server import main; main()" "${ARGS[@]}"
else
  exec mlx_lm.server "${ARGS[@]}"
fi
