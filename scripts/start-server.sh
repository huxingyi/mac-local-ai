#!/bin/bash
# Starts llama-server with Qwen4-35B-A3B (Unsloth Dynamic v3.5, 2-bit UD-IQ2_XS) tuned for a 16 GB Apple Silicon Mac. Leave this terminal open.
#   CTX=16384 ./scripts/start-server.sh       smaller context if memory is tight (default 25600)
#   MTP=1 ./scripts/start-server.sh           turn on the built-in draft layer (was slower on 16 GB; off by default)
#   VISION=1 ./scripts/start-server.sh        load the vision projector and read images; default is text only
#   QUANT=UD-IQ2_S ./scripts/start-server.sh  another quant from unsloth/Qwen4-35B-A3B-GGUF (downloaded if missing)
#   CACHE_RAM=512 ./scripts/start-server.sh   RAM prompt cache in MB (default 0 to avoid swapping on 16 GB)
set -euo pipefail
cd "$(dirname "$0")/.."
QUANT="${QUANT:-UD-IQ2_XS}"
NGRAM="${NGRAM:-Q8_0}"
NGRAM_PREC="${NGRAM#engram-}"; NGRAM_PREC="${NGRAM_PREC#ngram-}"
find_model() { ls models/*-"$QUANT"-00001-of-*.gguf 2>/dev/null | head -1 || true; }
MODEL=$(find_model)
if [ -z "$MODEL" ]; then
  echo "$QUANT not downloaded yet; fetching it (checksum-verified)"
  ONLY=llm QUANT="$QUANT" ./scripts/download-model.sh
  MODEL=$(find_model)
fi
# The n-gram/engram table is the model's second shard; it is shared by every quant and read from disk on demand.
find_ngram() { ls models/*-engram-"$NGRAM_PREC".gguf* models/*-ngram-"$NGRAM_PREC".gguf* 2>/dev/null | head -1 || true; }
NGRAM_FILE=$(find_ngram)
if [ -z "$NGRAM_FILE" ]; then
  echo "n-gram table ($NGRAM_PREC) not downloaded yet; fetching it (checksum-verified)"
  ONLY=ngram NGRAM="$NGRAM" ./scripts/download-model.sh
  NGRAM_FILE=$(find_ngram)
fi
CTX="${CTX:-25600}"
# GPU memory limit in MB; 0 = macOS default (~10.7 GB on 16 GB). 12.5 GB was fastest in bench/ with and
# without images. Needs your password when it changes (once per boot).
WIRED_TEXT=12800
WIRED_VISION=12800
if [ "${VISION:-0}" = "0" ]; then WIRED_MB="${WIRED_MB:-$WIRED_TEXT}"; else WIRED_MB="${WIRED_MB:-$WIRED_VISION}"; fi
UBATCH="${UBATCH:-512}"           # smaller (e.g. 128) shrinks working memory so longer contexts fit
CACHE_RAM="${CACHE_RAM:-0}"       # disables llama-server's default 8 GB RAM prompt cache (avoids swap on 16 GB; active slot KV stays on GPU)
IMAGE_MAX_TOKENS="${IMAGE_MAX_TOKENS:-1024}"   # caps tokens per image; big Retina screenshots otherwise take thousands
# Vision projector runs on the GPU (default). MMPROJ_GPU=0 moves it to the CPU (slower images, more GPU room for the model).
MMPROJ_GPU="${MMPROJ_GPU:-1}"
# GPU memory --fit leaves free (MB). Metal needs ~1024 MB of headroom on 16 GB (512 MB throttled text-only from
# 20.5 to 14.9 tok/s and OOMed with MTP/vision). Newer llama.cpp builds (b13683+) automatically add mmproj's
# worst-case memory (~1001 MB for Qwen4 BF16) on top of --fit-target, so 1024 works for both VISION=0 and VISION=1.
FIT_TARGET="${FIT_TARGET:-1024}"
# MTP: the model ships a draft layer that guesses the next tokens; the main model checks them in one pass.
# Off by default: on 16 GB it cost more memory than it saved (14.4 vs 19.9 tok/s in bench/configs-vision0.md).
_MTP_ARGS=()
[ "${MTP:-0}" != "0" ] && _MTP_ARGS=(--spec-type draft-mtp --spec-draft-n-max "${MTP_DRAFT:-2}")
MMPROJ=""
if [ "${VISION:-0}" != "0" ]; then
  MMPROJ=$(ls models/mmproj-*.gguf 2>/dev/null | head -1 || true)
  if [ -z "$MMPROJ" ]; then
    echo "Vision projector not downloaded; fetching it (checksum-verified)"
    ONLY=mmproj ./scripts/download-model.sh
    MMPROJ=$(ls models/mmproj-*.gguf | head -1)
  fi
fi
echo "Model: $MODEL + $NGRAM_FILE | context: $CTX | micro-batch: $UBATCH | GPU memory limit: $WIRED_MB MB | fit margin: $FIT_TARGET MB | cache-ram: $CACHE_RAM MB | vision: ${MMPROJ:-off} (GPU: $MMPROJ_GPU) | MTP: ${MTP:-0}"
_MMPROJ_ARGS=()
[ -n "$MMPROJ" ] && _MMPROJ_ARGS=(--mmproj "$MMPROJ" --image-max-tokens "$IMAGE_MAX_TOKENS")
[ -n "$MMPROJ" ] && [ "$MMPROJ_GPU" = "0" ] && _MMPROJ_ARGS+=(--no-mmproj-offload)

# GPU memory limit (resets on reboot). 0 = macOS default.
cur=$(sysctl -n iogpu.wired_limit_mb 2>/dev/null || echo 0)
if [ "$cur" != "$WIRED_MB" ]; then echo "Setting GPU memory limit to $WIRED_MB MB (0 = macOS default; needs your password)"; sudo sysctl iogpu.wired_limit_mb="$WIRED_MB"; fi

xattr -dr com.apple.quarantine llama.cpp 2>/dev/null || true

# Tell pi.sh and verify.sh whether this server reads images.
if [ -n "$MMPROJ" ]; then echo 1 > .server-vision; else echo 0 > .server-vision; fi

# --fit picks how many layers/experts go on the GPU.
exec ./llama.cpp/llama-server \
  --model "$MODEL" \
  --ple "$NGRAM_FILE" \
  --alias qwen4-35b-a3b \
  --jinja \
  --reasoning-effort high \
  --ctx-size "$CTX" \
  --ubatch-size "$UBATCH" \
  --fit on --fit-ctx 16384 --fit-target "$FIT_TARGET" \
  --parallel 1 \
  --flash-attn auto \
  --cache-type-k q8_0 --cache-type-v q8_0 \
  --cache-ram "$CACHE_RAM" \
  --temp 1.0 --top-p 0.95 --top-k 20 --min-p 0.0 \
  --host 127.0.0.1 --port 8080 ${_MMPROJ_ARGS[@]+"${_MMPROJ_ARGS[@]}"} ${_MTP_ARGS[@]+"${_MTP_ARGS[@]}"}
