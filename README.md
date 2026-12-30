# Qwen4 35B-A3B on a 16 GB MacBook

Local setup for [Qwen4-35B-A3B](https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF) on an Apple Silicon Mac
with 16 GB of memory: a llama.cpp server, the 2-bit Unsloth Dynamic v3.5 GGUF (`UD-IQ2_XS`) with its engram (n-gram) table and vision
projector, and the [Pi](https://pi.dev) coding agent tuned for a small context window. Reads text and images.

(This repo used to run Inkling 2 Mini; it now runs Qwen4.)

This repo holds scripts and config only. The model files (~34 GB in total), llama.cpp and Pi are downloaded
again by `scripts/setup.sh`, each pinned to a version and checksum-verified.

## Recover from scratch

    git clone https://github.com/huxingyi/mac-local-ai.git ~/Workspaces/mac-local-ai
    cd ~/Workspaces/mac-local-ai
    ./scripts/setup.sh                        # llama.cpp + model + Pi; safe to re-run

Needs: Apple Silicon Mac, ~40 GB free disk, Node.js 22.19+ (nvm is used if present).

## Run

    ./scripts/start-server.sh                 # tab 1; asks for sudo once per boot to raise the GPU memory limit to 12.5 GB
    ./scripts/verify.sh                       # tab 2, optional: health, speed, tool-call and vision test
    cd pi-playground && ../scripts/pi.sh      # tab 2: Pi in the scratch folder

## Model files (in `models/`)

| File | Size | Role |
|---|---|---|
| `Qwen4-35B-A3B-UD-IQ2_XS-00001-of-00002.gguf` | 12.1 GiB (13.0 GB) | The model (2-bit Unsloth Dynamic v3.5) |
| `Qwen4-35B-A3B-engram-Q8_0.gguf` | 20.3 GiB (21.8 GB) | The model's second shard (per-layer n-gram/engram table), shared by every quant; passed with `--ple` and read from disk on demand, so it doesn't need RAM (`NGRAM=IQ4_NL` downloads a 10.7 GiB / 11.5 GB alternative) |
| `mmproj-BF16.gguf` | 0.9 GB | Vision projector, runs on the GPU |

## Options

| Command | Effect |
|---|---|
| `CTX=16384 ./scripts/start-server.sh` | Tighter context, faster and lighter on 16 GB (default is 25600) |
| `MTP=1 ./scripts/start-server.sh` | Turns on MTP speculative decoding (the model's own draft layer). Off by default: slower on 16 GB |
| `MMPROJ_GPU=0 ./scripts/start-server.sh` | Runs the vision projector on the CPU (slower images, more GPU room for the model). Default: GPU when `VISION=1` |
| `WIRED_MB=0 ./scripts/start-server.sh` | GPU memory limit back to the macOS default (~10.7 GB). Default 12800 MB (fastest in `bench/`) |
| `FIT_TARGET=1024 ./scripts/start-server.sh` | Extra GPU memory `--fit` leaves free (default 1024 MB; `b13683+` adds `mmproj` memory automatically on top) |
| `CACHE_RAM=512 ./scripts/start-server.sh` | System RAM cap for llama-server's prompt cache (default `0` to prevent swapping on 16 GB; active slot KV stays on GPU) |
| `QUANT=UD-IQ2_S ./scripts/start-server.sh` | Use (and download) another quant in `unsloth/Qwen4-35B-A3B-GGUF` (e.g. `UD-IQ1_M`, `UD-IQ2_XXS`, `UD-IQ2_S`, `UD-IQ2_M`, `UD-Q2_K_XL`, `UD-IQ3_XXS`); `UD-IQ2_XS` stays the default. Larger quants are tight on 16 GB |
| `VISION=1 ./scripts/start-server.sh` | Enables image input via the vision projector (default `VISION=0` text-only, more GPU room for the model). `pi.sh` and `verify.sh` follow whichever the server was started with |
| `IMAGE_MAX_TOKENS=2048 ./scripts/start-server.sh` | More detail per image (default 1024). Higher is slower and uses more context |
| `WORKDIR=~/code/app ./scripts/pi.sh` | Run Pi on another folder |
| `SANDBOX=1 ./scripts/pi.sh` | macOS sandbox: shell commands can't write outside the work folder |
| `PI_MAX_TOOL_CHARS=4000 ./scripts/pi.sh` | Tighter cap on each tool result |
| `TRIM_START=0.8 TRIM_TARGET=0.3 ./scripts/pi.sh` | When context trimming starts and how far it cuts (default 0.70 → 0.30); `TRIM_OFF=1` disables it |

## What's here

| Path | Purpose |
|---|---|
| `scripts/setup.sh` | Rebuilds llama.cpp (ggml-org build `b13683`), the model files and Pi `1.11.0` |
| `scripts/start-server.sh` | `llama-server` on 127.0.0.1:8080, tuned for 16 GB |
| `scripts/download-model.sh` | Downloads the model, engram table and vision projector from `unsloth/Qwen4-35B-A3B-GGUF` and verifies SHA-256; `VISION=0` skips the projector, `ONLY=llm\|ngram\|mmproj` fetches one |
| `scripts/verify.sh` | Smoke test (text, tool call, image) |
| `scripts/bench-configs.sh` | Tries several server settings (MTP, context, GPU limit) and reports the speed of each; results in `bench/` |
| `scripts/bench-context.sh` | Measures context sizes with the real server and Pi; results in `bench/` |
| `scripts/pi.sh` | Launches Pi; syncs its context window and compaction to the server's `n_ctx` |
| `pi/agent/models.json` | Local endpoint (text + image), sampling, thinking level mapped to `reasoning_effort` (off/low/high/xhigh) |
| `pi/agent/settings.json` | Defaults (thinking: low) and compaction scaled to the context |
| `pi/agent/APPEND_SYSTEM.md` | Rules that keep reads, searches and command output small |
| `pi/agent/extensions/workdir-guard.ts` | Blocks write/edit outside the work folder |
| `pi/agent/extensions/output-cap.ts` | Cuts any tool result over 6,000 characters |
| `pi/agent/extensions/output-room.ts` | Lets replies use the room really left in the window; Pi otherwise holds back 4,096 tokens, cutting replies short past ~12K |
| `pi/agent/extensions/context-trim.ts` | Past 70% of the window, replaces old tool output, long tool arguments and old thinking with one-line notes (no model call) |

Not tracked: `models/`, `llama.cpp/`, `vendor/`, `pi/node/`, and Pi's `auth.json`, `sessions/` and caches.

Note: `scripts/pi.sh` rewrites `contextWindow` in `models.json` and `compaction` in `settings.json`
to match the running server, so those files show as changed after you use a different `CTX`.
Run `git checkout pi/agent` before committing if you don't want to keep that.
