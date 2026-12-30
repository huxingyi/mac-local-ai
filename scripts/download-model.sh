#!/bin/bash
# Downloads Qwen4-35B-A3B Dynamic v3.5 GGUF files from Unsloth and verifies SHA-256 against Hugging Face.
# Three files: the LLM (QUANT, default UD-IQ2_XS), the per-layer n-gram/engram table (NGRAM, default Q8_0)
# and the vision projector (mmproj-BF16, skipped with VISION=0).
#   ./scripts/download-model.sh                         all three
#   ONLY=llm|ngram|mmproj ./scripts/download-model.sh   just one
set -euo pipefail
cd "$(dirname "$0")/.."
QUANT="${QUANT:-UD-IQ2_XS}"          # alternatives: UD-IQ1_S, UD-IQ1_M, UD-IQ2_XXS, UD-IQ2_S, UD-IQ2_M, UD-Q2_K_XL, UD-IQ3_XXS, ...
NGRAM="${NGRAM:-Q8_0}"               # Q8_0 (20.3 GiB) is near-lossless; IQ4_NL (10.7 GiB) saves disk; Q5_1 and BF16 also exist
MMPROJ_PREC="${MMPROJ_PREC:-BF16}"   # BF16 (default), F16, or F32
REPO="unsloth/Qwen4-35B-A3B-GGUF"

free_gb=$(df -g . | awk 'NR==2{print $4}')
echo "Free disk: ${free_gb} GB"

info=$(curl -sfL "https://huggingface.co/api/models/$REPO/tree/main?recursive=true")
fsize() { stat -f%z "$1" 2>/dev/null || stat -c%s "$1"; }

# fetch <kind> <match>: find the file in the repo matching <kind>/<match> and download it
fetch() {
  local kind=$1 match=$2 FILE SHA SIZE
  read -r FILE SHA SIZE < <(printf '%s' "$info" | /usr/bin/python3 -c "
import sys, json
kind, q = sys.argv[1], sys.argv[2]
prec = q.removeprefix('engram-').removeprefix('ngram-')
for f in json.load(sys.stdin):
    p = f.get('path', '')
    if kind == 'llm' and p.startswith(q + '/') and '-00001-of-' in p and p.endswith('.gguf') \
       or kind == 'ngram' and p.startswith('engram/') and p.endswith(f'-engram-{prec}.gguf_file') \
       or kind == 'mmproj' and p == f'mmproj-{q}.gguf':
        print(p, f.get('lfs', {}).get('oid', ''), f.get('size', 0)); break
" "$kind" "$match")
  [ -n "${FILE:-}" ] || { echo "Could not find $kind ($match) in $REPO"; exit 1; }
  echo "$kind: $FILE ($((SIZE/1024/1024)) MB)"

  mkdir -p models
  local base; base=$(basename "$FILE")
  [[ "$base" == *.gguf_file ]] && base="${base%.gguf_file}.gguf"
  local OUT="models/$base" PART
  PART="$OUT.part"

  # Reuse compatible local files from earlier installs without re-downloading.
  if [ "$kind" = "ngram" ] && [ ! -f "$OUT" ] && [ -z "${FORCE:-}" ]; then
    local prec="${match#engram-}"; prec="${prec#ngram-}"
    local alt="models/Qwen4-35B-A3B-ngram-${prec}.gguf"
    if [ -f "$alt" ] && [ "$(fsize "$alt")" = "$SIZE" ]; then
      echo "  Already downloaded: $alt (size matches Hugging Face; skipping)"
      return 0
    fi
  fi
  if [ "$kind" = "mmproj" ] && [ ! -f "$OUT" ] && [ -z "${FORCE:-}" ]; then
    local alt; alt=$(ls models/mmproj-*"$match"*.gguf 2>/dev/null | head -1 || true)
    if [ -n "$alt" ]; then
      echo "  Already downloaded: $alt (keeping existing projector; use FORCE=1 ONLY=mmproj to replace)"
      return 0
    fi
  fi

  [ "$free_gb" -ge $(( SIZE/1024/1024/1024 + 3 )) ] || [ -f "$OUT" ] || { echo "Not enough free disk for $FILE. Clear space first."; exit 1; }

  if [ -f "$OUT" ] && [ -z "${FORCE:-}" ]; then
    if [ "$(fsize "$OUT")" = "$SIZE" ]; then
      echo "  Already downloaded: $OUT (size matches Hugging Face; skipping)"
    else
      echo "  Keeping existing $OUT ($(fsize "$OUT") bytes; Hugging Face now has $SIZE)."
      echo "  To replace it: FORCE=1 ONLY=$kind ./scripts/download-model.sh"
    fi
    return 0
  fi
  if [ -f "$PART" ] && { [ ! -f "$PART.size" ] || [ "$(cat "$PART.size")" != "$SIZE" ] || [ "$(fsize "$PART")" -gt "$SIZE" ]; }; then
    echo "  Discarding a partial download of a different upload"; rm -f "$PART"
  fi
  echo "$SIZE" > "$PART.size"
  curl -L -C - --fail --retry 5 --progress-bar -o "$PART" "https://huggingface.co/$REPO/resolve/main/$FILE"
  echo "  Verifying SHA-256..."
  local got; got=$(shasum -a 256 "$PART" | cut -d' ' -f1)
  if [ -n "$SHA" ] && [ "$got" != "$SHA" ]; then
    rm -f "$PART" "$PART.size"
    echo "MISMATCH: got $got expected $SHA. Deleted the download; re-run to try again."; exit 1
  fi
  mv -f "$PART" "$OUT"; rm -f "$PART.size"
  echo "  OK: $OUT matches Hugging Face checksum"
}

case "${ONLY:-all}" in
  llm)          fetch llm "$QUANT" ;;
  ngram|engram) fetch ngram "$NGRAM" ;;
  mmproj)       fetch mmproj "$MMPROJ_PREC" ;;
  all)          fetch llm "$QUANT"; fetch ngram "$NGRAM"; [ "${VISION:-1}" != "0" ] && fetch mmproj "$MMPROJ_PREC"; true ;;
  *) echo "ONLY must be llm, ngram or mmproj"; exit 1 ;;
esac
