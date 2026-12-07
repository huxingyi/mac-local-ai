#!/bin/bash
# Tries several server settings one after another and reports the speed of each.
# For each setting: start the server, wait until it is ready, send one warm-up request,
# then 3 timed requests, stop the server. Takes ~2-3 minutes per setting.
#
#   ./scripts/bench-configs.sh            text-only settings (VISION=0)
#   ONLY=2 ./scripts/bench-configs.sh     just one setting (0 = first)
#   VISION=1 ./scripts/bench-configs.sh   same settings with image support on
#
# Prereq: stop any running server first (port 8080 must be free). May ask for your password
# (changing the GPU memory limit). At the end the limit is put back to the default in start-server.sh.
set -uo pipefail
cd "$(dirname "$0")/.."
URL="http://127.0.0.1:8080"
VISION="${VISION:-0}"
RUNS="${RUNS:-3}"
mkdir -p bench
if [ "$VISION" = "0" ]; then DEF_WIRED=$(sed -n 's/^WIRED_TEXT=\([0-9]*\)/\1/p' scripts/start-server.sh)
else DEF_WIRED=$(sed -n 's/^WIRED_VISION=\([0-9]*\)/\1/p' scripts/start-server.sh); fi
if curl -sf -m 2 "$URL/health" >/dev/null; then echo "A server is already running on 8080. Stop it first (Ctrl+C in its tab)."; exit 1; fi

# name | env settings
# Rounds 1-3 (bench/) set the defaults: MTP off, GPU limit 12.5 GB, 1536 MB kept free for the vision projector.
# Speeds vary by ~2-4 tok/s between runs of the same setting, so re-run before trusting a small difference.
if [ "$VISION" = "0" ]; then
CONFIGS=(
  "default (MTP off, 25K, GPU 12.5 GB)|"
  "context 16K|CTX=16384"
)
else
CONFIGS=(
  "default (GPU 12.5 GB, keep 1536 MB free)|"
  "keep 2048 MB free|FIT_TARGET=2048"
  "keep 1024 MB free|FIT_TARGET=1024"
  "context 16K|CTX=16384"
)
fi
[ -n "${ONLY:-}" ] && CONFIGS=("${CONFIGS[@]:$ONLY:1}")

measure() {
  /usr/bin/python3 - "$URL" "$RUNS" "$VISION" <<'PY'
import json, sys, time, struct, zlib, base64, urllib.request
url, runs, vision = sys.argv[1], int(sys.argv[2]), sys.argv[3] != "0"
def ask(prompt, n=200):
    body = {"model": "qwen4-35b-a3b", "max_tokens": n, "reasoning_effort": "low",
            "messages": [{"role": "user", "content": prompt}]}
    req = urllib.request.Request(url + "/v1/chat/completions", data=json.dumps(body).encode(),
                                 headers={"Content-Type": "application/json"})
    return json.load(urllib.request.urlopen(req, timeout=900)).get("timings", {})
ask("Say hi.", 20)                                  # warm-up
gen, pp = [], []
prompts = ["Write a Python function that merges two sorted lists. Code only.",
           "Write a JavaScript debounce function with a short comment. Code only.",
           "Write a C# Unity script that rotates an object around the Y axis. Code only."]
for i in range(runs):
    t = ask(prompts[i % len(prompts)])
    gen.append(t.get("predicted_per_second", 0)); pp.append(t.get("prompt_per_second", 0))
img = "-"
if vision:
    # A 1600x1000 screenshot-sized test picture (gradient with stripes), to check images still fit in memory.
    w, h = 1600, 1000
    rows = b"".join(b"\x00" + bytes(((x * 255 // w) if (y // 40) % 2 else (y * 255 // h), (x ^ y) & 255, 128) [i % 3] for x in range(w) for i in range(3)) for y in range(h))
    chunk = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")
    body = {"model": "qwen4-35b-a3b", "max_tokens": 60, "reasoning_effort": "off", "messages": [{"role": "user", "content": [
        {"type": "text", "text": "Describe this image in one sentence."},
        {"type": "image_url", "image_url": {"url": "data:image/png;base64," + base64.b64encode(png).decode()}}]}]}
    t0 = time.time()
    try:
        req = urllib.request.Request(url + "/v1/chat/completions", data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
        json.load(urllib.request.urlopen(req, timeout=900)); img = f"{time.time() - t0:.1f}s"
    except Exception as e:
        img = "FAILED"
print(f"{sum(gen)/len(gen):.1f} {sum(pp)/len(pp):.1f} {img}")
PY
}

stop_server() {
  kill "$1" 2>/dev/null; for _ in $(seq 60); do kill -0 "$1" 2>/dev/null || break; sleep 1; done
  kill -9 "$1" 2>/dev/null; sleep 3
}

RESULTS=()
for c in "${CONFIGS[@]}"; do
  name="${c%%|*}"; envs="${c#*|}"
  log="bench/config-$(echo "$name" | tr -c 'A-Za-z0-9' '_').log"
  printf '\n== %s  (VISION=%s %s)\n' "$name" "$VISION" "$envs"
  want=$(printf '%s\n' $envs | sed -n 's/^WIRED_MB=//p'); want="${want:-$DEF_WIRED}"
  if [ "$(sysctl -n iogpu.wired_limit_mb 2>/dev/null || echo 0)" != "$want" ]; then
    echo "   (changing the GPU memory limit needs your password)"; sudo -v
  fi
  env VISION="$VISION" $envs ./scripts/start-server.sh > "$log" 2>&1 < /dev/null &
  pid=$!
  up=0
  for _ in $(seq 300); do
    curl -sf -m 2 "$URL/health" >/dev/null && { up=1; break; }
    kill -0 "$pid" 2>/dev/null || break; sleep 1
  done
  if [ "$up" != 1 ]; then
    echo "   failed to start (see $log)"; tail -5 "$log" | sed 's/^/   /'
    RESULTS+=("$name|failed|-|-"); stop_server "$pid"; continue
  fi
  read -r g p im < <(measure || echo "0 0 FAILED")
  kill -0 "$pid" 2>/dev/null || im="FAILED (server crashed)"
  echo "   generation: $g tok/s | prompt reading: $p tok/s | image: $im"
  RESULTS+=("$name|$g|$p|$im")
  stop_server "$pid"
done

# Put the GPU memory limit back to start-server.sh's default.
if [ -n "$DEF_WIRED" ] && [ "$(sysctl -n iogpu.wired_limit_mb 2>/dev/null || echo 0)" != "$DEF_WIRED" ]; then sudo sysctl iogpu.wired_limit_mb="$DEF_WIRED" >/dev/null; fi

{
  echo; echo "# Speed by setting ($(date '+%Y-%m-%d %H:%M'), VISION=$VISION, $RUNS runs each after a warm-up)"
  echo
  echo "| Setting | Generation tok/s | Prompt reading tok/s | Image (1600x1000) |"
  echo "|---|---|---|---|"
  for r in "${RESULTS[@]}"; do IFS='|' read -r n g p im <<<"$r"; echo "| $n | $g | $p | $im |"; done
} | tee -a "bench/configs-vision$VISION.md"
echo
echo "Added to bench/configs-vision$VISION.md"
