#!/bin/bash
# Downloads Qwen4-35B-A3B GSQ-RCO GGUF files from ISTA-DASLab and verifies SHA-256 against Hugging Face.
# Three files: the LLM (QUANT, default IQ2_S), the n-gram table it needs (NGRAM, default Q8_0)
# and the vision projector (mmproj, skipped with VISION=0).
#   ./scripts/download-model.sh                  all three
#   ONLY=llm|ngram|mmproj ./scripts/download-model.sh   just one
set -euo pipefail
cd "$(dirname "$0")/.."
QUANT="${QUANT:-GSQ-RCO-IQ2_S}"      # alternatives: GSQ-RCO-Q2_K_XL, GSQ-RCO-Q3_K_XXS (scalar), GSQ-RCO-IQ3_XXS, GSQ-RCO-IQ3_S, GSQ-RCO-Q3_K
NGRAM="${NGRAM:-ngram-Q8_0}"         # ngram-BF16 is the repo's recommendation (41 GB); Q8_0 (22 GB) suits 16 GB Macs
REPO="ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF"

free_gb=$(df -g . | awk 'NR==2{print $4}')
echo "Free disk: ${free_gb} GB"

info=$(curl -sfL "https://huggingface.co/api/models/$REPO/tree/main?recursive=true")
fsize() { stat -f%z "$1" 2>/dev/null || stat -c%s "$1"; }

# fetch <kind> <match>: find the file in the repo whose path contains <match> and download it
fetch() {
  local kind=$1 match=$2 FILE SHA SIZE
  read -r FILE SHA SIZE < <(printf '%s' "$info" | /usr/bin/python3 -c "
import sys, json
kind, q = sys.argv[1], sys.argv[2]
for f in json.load(sys.stdin):
    p = f.get('path', '')
    if not p.endswith('.gguf'): continue
    if kind == 'llm' and q in p and '00001-of' in p and 'mmproj' not in p and 'ngram' not in p.split('/')[-1] \
       or kind == 'ngram' and p.startswith('ngram/') and q in p \
       or kind == 'mmproj' and 'mmproj' in p:
        print(p, f.get('lfs', {}).get('oid', ''), f.get('size', 0)); break
" "$kind" "$match")
  [ -n "${FILE:-}" ] || { echo "Could not find $kind ($match) in $REPO"; exit 1; }
  echo "$kind: $FILE ($((SIZE/1024/1024)) MB)"
  [ "$free_gb" -ge $(( SIZE/1024/1024/1024 + 3 )) ] || [ -f "models/$(basename "$FILE")" ] || { echo "Not enough free disk for $FILE. Clear space first."; exit 1; }

  mkdir -p models
  local OUT="models/$(basename "$FILE")" PART
  PART="$OUT.part"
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
  llm)    fetch llm "$QUANT" ;;
  ngram)  fetch ngram "$NGRAM" ;;
  mmproj) fetch mmproj mmproj ;;
  all)    fetch llm "$QUANT"; fetch ngram "$NGRAM"; [ "${VISION:-1}" != "0" ] && fetch mmproj mmproj; true ;;
  *) echo "ONLY must be llm, ngram or mmproj"; exit 1 ;;
esac
