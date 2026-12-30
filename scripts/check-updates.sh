#!/bin/bash
# Checks for newer llama.cpp builds, Pi releases and model files. Read-only.
# Exit 0 = up to date, 1 = update(s) available.
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="$(sed -n 's/^TAG="\(.*\)"/\1/p' scripts/setup.sh)"
PI_VERSION="$(sed -n 's/^PI_VERSION="\([^"]*\)".*/\1/p' scripts/setup.sh)"
QUANT="${QUANT:-UD-IQ2_XS}"
REPO="unsloth/Qwen4-35B-A3B-GGUF"
PKG="@earendil-works/pi-coding-agent"
PI_PREFIX="pi/node"

up=0
say()  { printf '%s\n' "$*"; }
new()  { up=1; say "  NEW: $*"; }
same() { say "  ok:  $*"; }
warn() { say "  skip: $* (network error or not installed)"; }

say "== llama.cpp (ggml-org build) =="
CUR_TAG="$(cat llama.cpp/.tag 2>/dev/null || echo unknown)"
say "  installed: ${CUR_TAG} (${TAG} pinned)"
# /releases/latest points to stable v1.x.y releases without macOS tarballs; nightly bNNNNN builds are prereleases.
read -r latest latest_sha < <(curl -sfL --max-time 20 "https://api.github.com/repos/ggml-org/llama.cpp/releases?per_page=15" | /usr/bin/python3 -c "
import sys, json, re
for r in json.load(sys.stdin):
    t = r.get('tag_name', '')
    if not re.match(r'^b[0-9]+$', t): continue
    want = f'llama-{t}-bin-macos-arm64.tar.gz'
    for a in r.get('assets', []):
        if a.get('name') == want:
            d = (a.get('digest') or '').removeprefix('sha256:')
            print(t, d); sys.exit(0)
" 2>/dev/null || true)
if [ -n "${latest:-}" ]; then
  [ "$latest" = "$CUR_TAG" ] && same "ggml-org/llama.cpp $CUR_TAG (latest)" \
    || new "ggml-org/llama.cpp $latest (pinned: $TAG) — bump TAG/SHA256 in setup.sh${latest_sha:+ (sha256: $latest_sha)}"
  [ "$TAG" != "$latest" ] && say "    note: setup.sh also pins $TAG; GitHub latest nightly is $latest"
else
  warn "GitHub API"
fi

say "== Pi ($PKG) =="
installed="$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$PI_PREFIX/node_modules/$PKG/package.json" 2>/dev/null | head -1)"
say "  installed: ${installed:-not installed} (pinned: $PI_VERSION)"
latest_pi="$(npm view "$PKG" version 2>/dev/null)"
if [ -n "$latest_pi" ]; then
  if [ "$latest_pi" != "$PI_VERSION" ]; then
    new "Pi $latest_pi is out (pinned: $PI_VERSION) — bump PI_VERSION in setup.sh"
  elif [ "$installed" != "$PI_VERSION" ]; then
    new "Pi $PI_VERSION is pinned but ${installed:-nothing} is installed — run ./scripts/setup.sh"
  else
    same "Pi $latest_pi (latest)"
  fi
else
  warn "npm registry"
fi

say "== Model ($REPO) =="
cur_file="$(ls models/*-"$QUANT"-00001-of-*.gguf 2>/dev/null | head -1)"
say "  current quant: $QUANT"
info="$(curl -sfL --max-time 30 "https://huggingface.co/api/models/$REPO/tree/main?recursive=true" 2>/dev/null)"
if [ -n "$info" ]; then
  found="$(printf '%s' "$info" | /usr/bin/python3 -c "
import sys, json
q = sys.argv[1]
path = None
for f in json.load(sys.stdin):
    p = f.get('path', '')
    if p.startswith(q + '/') and '-00001-of-' in p and p.endswith('.gguf'): path = p; break
print(path or '')" "$QUANT" 2>/dev/null)"
  if [ -n "$found" ]; then
    same "$QUANT present in repo: $found"
    sha="$(printf '%s' "$info" | /usr/bin/python3 -c "
import sys, json
target = sys.argv[1]
for f in json.load(sys.stdin):
    if f.get('path', '') == target: print(f.get('lfs', {}).get('oid', '')); break" "$found" 2>/dev/null)"
    if [ -n "$sha" ] && [ -n "$cur_file" ]; then
      got="$(shasum -a 256 "$cur_file" | cut -d' ' -f1)"
      if [ "$got" = "$sha" ]; then
        same "$cur_file matches HF checksum ($got)"
      else
        new "model file hash mismatch (got $got, HF has $sha) — re-run download-model.sh"
      fi
    elif [ -n "$cur_file" ]; then
      warn "no SHA in HF response for $found"
    else
      new "$QUANT model file not found in models/"
    fi
  else
    new "$QUANT not found in $REPO — check the file list in download-model.sh"
  fi
  new_quants="$(printf '%s' "$info" | /usr/bin/python3 -c "
import sys, json, re
names = [f.get('path','') for f in json.load(sys.stdin)]
q = sorted({m.group(1) for n in names for m in [re.search(r'^([^/]+)/Qwen4-35B-A3B-\1-00001-of-', n)] if m})
print(', '.join(q))" 2>/dev/null)"
  same "available quants: ${new_quants:-unknown}"
else
  warn "Hugging Face API"
fi

say ""
if [ "$up" = 1 ]; then
  say "Updates available. To apply: bump the pin(s) in setup.sh, then ./scripts/setup.sh"
  exit 1
fi
say "Everything is current."
