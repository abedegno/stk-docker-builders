# STK Docker Builders

Docker-based cross-compilation for [SuperTuxKart](https://supertuxkart.net/) 1.5 on **Android**, **Windows**, and **WebAssembly (Emscripten)**.

Each platform uses a self-contained Docker image with all toolchains and dependencies pre-installed. Build STK from source with a single command — no manual toolchain setup required.

## Quick Start

```bash
# 1. Clone STK source + assets (~5 GB one-time download)
./build.sh clone

# 2. Build for your target platform
./build.sh android                    # ARM64 debug APK
./build.sh windows                    # x86_64 debug exe
./build.sh emscripten                 # WebAssembly (low quality)
```

## Prerequisites

- [Docker](https://www.docker.com/) installed and running
- ~10 GB free disk space (STK source + Docker images)
- Git (for cloning STK)

> **Note (Apple Silicon):** The Android build runs under QEMU emulation (`linux/amd64`) because the Android NDK toolchain is x86_64-only. Expect ~3-5x slower builds compared to native x86_64 Linux. Windows and Emscripten builds run natively.

## Platforms

### Android

Produces signed/unsigned APKs for ARM64, ARMv7, x86_64, and x86.

```bash
./build.sh android                          # ARM64 debug (default)
./build.sh android --arch armv7             # ARMv7 debug
./build.sh android --arch all               # All architectures
./build.sh android --arch aarch64 --release # ARM64 release (signed)
./build.sh android --shell                  # Interactive debug shell
```

**Output:** `android/output/supertuxkart-<arch>.apk`

**Release builds** require a signing keystore at `android/keystore/stk-release.jks`. The build script prints generation instructions if it's missing.

**Toolchain:** Android SDK 35, NDK 28.1, Ubuntu 22.04 (amd64)

### Windows

Cross-compiles Windows executables using [llvm-mingw](https://github.com/mstorsjo/llvm-mingw).

```bash
./build.sh windows                          # x86_64 debug (default)
./build.sh windows --arch aarch64           # ARM64
./build.sh windows --arch all               # Both architectures
./build.sh windows --release                # Release build
./build.sh windows --shell                  # Interactive debug shell
```

**Output:** `windows/output/<arch>/supertuxkart.exe` (with DLLs and game data)

**Toolchain:** llvm-mingw 20251216, Ubuntu 22.04

### Emscripten (WebAssembly)

Compiles STK to WebAssembly with a deployable web shell. Includes Opus audio re-encoding, zstd-compressed asset archives, and chunked progressive loading.

```bash
./build.sh emscripten                       # Low quality (default, smallest)
./build.sh emscripten --quality mid         # Medium quality textures
./build.sh emscripten --quality high        # Full quality textures
./build.sh emscripten --quality all         # All quality tiers
./build.sh emscripten --shell               # Interactive debug shell
```

**Output:** `emscripten/output/web/` (serve with `python3 run_server.py`)

The web shell includes `coi-serviceworker.js` for `SharedArrayBuffer` support on hosts that don't set COOP/COEP headers (like GitHub Pages).

**Toolchain:** Emscripten (latest), Ubuntu-based

## Common Options

All platforms support:

| Flag | Description |
|------|-------------|
| `--shell` | Drop into an interactive bash shell inside the build container |
| `--clean` | Remove cached build artifacts and rebuild from scratch |
| `--karts-dir <path>` | Mount a directory of custom karts (requires `.kartlist` file) |

## Custom Karts

To include custom karts, create a directory with a `.kartlist` file listing kart folder names (one per line, `#` comments supported):

```
# .kartlist
my_custom_kart
another_kart
# disabled_kart
```

Then pass it to any platform build:

```bash
./build.sh android --karts-dir /path/to/karts
./build.sh emscripten --karts-dir /path/to/karts
```

## Using Existing STK Source

If you already have STK checked out, skip `./build.sh clone` and point to your existing directories:

```bash
STK_CODE_DIR=~/stk-code STK_ASSETS_DIR=~/stk-assets ./build.sh android
```

## Environment Variables

| Variable | Description |
|----------|-------------|
| `JOBS` | Override parallel job count (default: all cores) |
| `STK_CODE_DIR` | Path to existing stk-code checkout |
| `STK_ASSETS_DIR` | Path to existing stk-assets checkout |

## Build Caching

Each platform uses Docker volumes to cache compiled dependencies and generated assets between builds. First builds are slow (30-60 min depending on platform), but subsequent builds reuse the cache and complete much faster.

| Volume | Contents |
|--------|----------|
| `stk-android-deps-<arch>` | Compiled Android native libraries (per-architecture) |
| `stk-android-assets` | Generated Android game assets |
| `stk-windows-deps` | Windows build cache |
| `stk-windows-assets` | Windows asset cache |
| `stk-emscripten-deps` | Compiled WASM libraries |
| `stk-emscripten-assets` | Packed game asset archives |

Use `--clean` to rebuild from scratch.

## Project Structure

```
stk-docker-builders/
├── build.sh                    # Top-level: clone STK + dispatch to platform
├── README.md
├── android/
│   ├── Dockerfile              # SDK/NDK toolchain image
│   ├── build.sh                # Host-side wrapper
│   ├── entrypoint.sh           # In-container build orchestration
│   ├── make_deps_stk15.sh      # Pre-patched dependency builder (optional)
│   └── generate_assets_parallel.sh  # Parallel asset generation (optional)
├── windows/
│   ├── Dockerfile              # llvm-mingw toolchain image
│   ├── build.sh                # Host-side wrapper
│   └── entrypoint.sh           # In-container build orchestration
└── emscripten/
    ├── Dockerfile              # Emscripten toolchain image
    ├── build.sh                # Host-side wrapper
    ├── entrypoint.sh           # In-container build orchestration
    ├── build_deps.sh           # WASM library compilation
    ├── pack_assets.sh          # Asset pipeline (Opus, zstd, chunking)
    ├── patch_js.py             # Post-build JS fixes
    ├── fragments/              # WebGL/WebSocket JS patches
    ├── src-patches/            # Emscripten source overlays (baked into image)
    └── web/                    # Deployable web shell
```

## Acknowledgements

- [SuperTuxKart](https://supertuxkart.net/) — the game itself
- [ading2210's Emscripten port](https://github.com/nichoconut/nichoconut.github.io) — prior art for browser builds
- [llvm-mingw](https://github.com/mstorsjo/llvm-mingw) — Windows cross-compilation toolchain
