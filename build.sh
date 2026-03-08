#!/bin/bash
set -e

# ── STK Docker Builders ──
#
# Top-level script that clones STK source/assets (if needed)
# and dispatches to the platform-specific build script.
#
# Usage:
#   ./build.sh clone                              # Clone STK source + assets (one-time)
#   ./build.sh android [options]                   # Build Android APK
#   ./build.sh windows [options]                   # Build Windows exe
#   ./build.sh emscripten [options]                # Build WebAssembly
#
# See ./build.sh help for full usage.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

STK_CODE_REPO="https://github.com/supertuxkart/stk-code.git"
STK_ASSETS_REPO="https://github.com/supertuxkart/stk-assets.git"
STK_VERSION="1.5"

show_help() {
    cat <<'EOF'
STK Docker Builders — Cross-compile SuperTuxKart for any platform

USAGE
  ./build.sh <command> [options]

COMMANDS
  clone                   Clone STK source + assets (~5 GB, one-time setup)
  android [options]       Build Android APK
  windows [options]       Build Windows executable
  emscripten [options]    Build WebAssembly for browser

  help                    Show this message

ANDROID OPTIONS
  --arch <arch>           aarch64 (default), armv7, x86_64, x86, or all
  --release               Build release APK (requires signing keystore)
  --shell                 Interactive shell inside build container
  --clean                 Remove cached compiled dependencies
  --clean-assets          Remove cached generated assets
  --karts-dir <path>      Include custom karts from directory

WINDOWS OPTIONS
  --arch <arch>           x86_64 (default), aarch64, or all
  --release               Build release (optimised)
  --shell                 Interactive shell inside build container
  --clean                 Remove cached build files
  --karts-dir <path>      Include custom karts from directory

EMSCRIPTEN OPTIONS
  --quality <level>       low (default), mid, high, or all
  --shell                 Interactive shell inside build container
  --clean                 Remove cached build files
  --karts-dir <path>      Include custom karts from directory

ENVIRONMENT VARIABLES
  JOBS                    Override parallel job count (default: nproc)
  STK_CODE_DIR            Use existing stk-code checkout instead of cloning
  STK_ASSETS_DIR          Use existing stk-assets checkout instead of cloning

EXAMPLES
  # First-time setup
  ./build.sh clone

  # Build for Android (ARM64, debug)
  ./build.sh android

  # Build release for all Android architectures
  ./build.sh android --arch all --release

  # Build for Windows
  ./build.sh windows --arch x86_64

  # Build for browser (low quality assets, smallest download)
  ./build.sh emscripten --quality low

  # Use existing STK source
  STK_CODE_DIR=~/stk-code STK_ASSETS_DIR=~/stk-assets ./build.sh android
EOF
}

clone_stk() {
    echo "=== Cloning SuperTuxKart $STK_VERSION ==="

    if [ -d "$SCRIPT_DIR/stk-code" ]; then
        echo "stk-code/ already exists. Delete it first to re-clone."
    else
        echo "[1/2] Cloning stk-code (tag $STK_VERSION)..."
        git clone --depth 1 --branch "$STK_VERSION" "$STK_CODE_REPO" "$SCRIPT_DIR/stk-code"
        echo "  -> Done"
    fi

    if [ -d "$SCRIPT_DIR/stk-assets" ]; then
        echo "stk-assets/ already exists. Delete it first to re-clone."
    else
        echo "[2/2] Cloning stk-assets (~4 GB, this takes a while)..."
        git clone --depth 1 "$STK_ASSETS_REPO" "$SCRIPT_DIR/stk-assets"
        echo "  -> Done"
    fi

    echo ""
    echo "=== Clone complete ==="
    echo "You can now build: ./build.sh android | windows | emscripten"
}

# Allow overriding source locations via environment variables.
# If STK_CODE_DIR / STK_ASSETS_DIR are set, symlink them into place
# so the platform build scripts can find them at ../stk-code.
setup_source_links() {
    if [ -n "${STK_CODE_DIR:-}" ]; then
        if [ ! -d "$STK_CODE_DIR" ]; then
            echo "Error: STK_CODE_DIR=$STK_CODE_DIR does not exist"
            exit 1
        fi
        if [ ! -e "$SCRIPT_DIR/stk-code" ]; then
            ln -s "$(cd "$STK_CODE_DIR" && pwd)" "$SCRIPT_DIR/stk-code"
            echo "Using STK source: $STK_CODE_DIR"
        fi
    fi

    if [ -n "${STK_ASSETS_DIR:-}" ]; then
        if [ ! -d "$STK_ASSETS_DIR" ]; then
            echo "Error: STK_ASSETS_DIR=$STK_ASSETS_DIR does not exist"
            exit 1
        fi
        if [ ! -e "$SCRIPT_DIR/stk-assets" ]; then
            ln -s "$(cd "$STK_ASSETS_DIR" && pwd)" "$SCRIPT_DIR/stk-assets"
            echo "Using STK assets: $STK_ASSETS_DIR"
        fi
    fi
}

# Main dispatch
COMMAND="${1:-help}"

case "$COMMAND" in
    clone)
        clone_stk
        ;;
    android|windows|emscripten)
        shift
        setup_source_links
        exec "$SCRIPT_DIR/$COMMAND/build.sh" "$@"
        ;;
    help|--help|-h)
        show_help
        ;;
    *)
        echo "Unknown command: $COMMAND"
        echo "Run './build.sh help' for usage."
        exit 1
        ;;
esac
