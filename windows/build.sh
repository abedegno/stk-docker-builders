#!/bin/bash
set -e

# ── STK Windows Builder (host-side wrapper) ──
#
# Builds the Docker toolchain image (cached after first run),
# then runs the cross-compilation with local source mounted.
#
# Prerequisites:
#   - Docker installed and running
#   - stk-code/ and stk-assets/ present in the project root
#
# Usage:
#   ./windows/build.sh                          # Windows x86_64 Debug (default)
#   ./windows/build.sh --arch aarch64           # Windows ARM64
#   ./windows/build.sh --arch all               # Both architectures
#   ./windows/build.sh --release                # Release build
#   ./windows/build.sh --shell                  # Interactive bash inside container
#   ./windows/build.sh --clean                  # Remove build cache, rebuild from scratch
#   ./windows/build.sh --karts-dir ../karts     # Mount custom karts directory
#
# Output:
#   windows/output/<arch>/supertuxkart.exe  + DLLs + data/

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$SCRIPT_DIR/.."

# -------------------------------------------------
# LOG SETUP — tee all output to a timestamped log file
# -------------------------------------------------
mkdir -p "$SCRIPT_DIR/output"
LOG_FILE="$SCRIPT_DIR/output/build-$(date +%Y%m%d-%H%M%S).log"
exec > >(tee -a "$LOG_FILE") 2>&1
echo "Log: $LOG_FILE"

echo "=== STK Windows Builder ==="

# -------------------------------------------------
# 0. PARSE ARGUMENTS
# -------------------------------------------------
CLEAN_BUILD=false
COMPILE_ARCH="x86_64"
BUILD_TYPE="Debug"
SHELL_MODE=false
KARTS_DIR=""
while [[ $# -gt 0 ]]; do
    case $1 in
        --clean)
            CLEAN_BUILD=true
            shift
            ;;
        --arch)
            COMPILE_ARCH="$2"
            shift 2
            ;;
        --release)
            BUILD_TYPE="Release"
            shift
            ;;
        --shell)
            SHELL_MODE=true
            shift
            ;;
        --karts-dir)
            KARTS_DIR="$(cd "$2" && pwd)"
            shift 2
            ;;
        *)
            echo "Unknown option: $1"
            echo "Usage: $0 [--arch x86_64|aarch64|all] [--release] [--shell] [--clean] [--karts-dir <path>]"
            exit 1
            ;;
    esac
done

if [ "$SHELL_MODE" = false ] && [ "$COMPILE_ARCH" != "x86_64" ] && [ "$COMPILE_ARCH" != "aarch64" ] && [ "$COMPILE_ARCH" != "all" ]; then
    echo "Error: --arch must be 'x86_64', 'aarch64', or 'all' (got '$COMPILE_ARCH')"
    exit 1
fi

echo "Target architecture: $COMPILE_ARCH"
echo "Build type:          $BUILD_TYPE"

# -------------------------------------------------
# 1. PRE-FLIGHT CHECKS
# -------------------------------------------------
if ! command -v docker &> /dev/null; then
    echo "Error: Docker is not installed or not in PATH"
    exit 1
fi

if [ ! -d "$PROJECT_ROOT/stk-code" ]; then
    echo "Error: stk-code/ not found in project root."
    exit 1
fi

if [ ! -d "$PROJECT_ROOT/stk-assets" ]; then
    echo "Error: stk-assets/ not found in project root."
    exit 1
fi

if [ -n "$KARTS_DIR" ] && [ ! -d "$KARTS_DIR" ]; then
    echo "Error: Karts directory not found: $KARTS_DIR"
    exit 1
fi

# -------------------------------------------------
# 2. BUILD TOOLCHAIN IMAGE (cached after first run)
# -------------------------------------------------
IMAGE_NAME="stk-windows-toolchain"
echo "[*] Building toolchain image '$IMAGE_NAME'..."
# No --platform needed — runs natively on ARM64 (Apple Silicon)
docker build -f "$SCRIPT_DIR/Dockerfile" -t "$IMAGE_NAME" "$SCRIPT_DIR"

# -------------------------------------------------
# 3. CREATE PERSISTENT VOLUMES FOR BUILD CACHE
# -------------------------------------------------
DEPS_VOLUME="stk-windows-deps"
ASSETS_VOLUME="stk-windows-assets"

# Stop and remove any containers using a given volume, then delete it
cleanup_volume() {
    local vol="$1"
    local containers
    containers=$(docker ps -a --filter "volume=$vol" --format "{{.ID}}" 2>/dev/null)
    if [ -n "$containers" ]; then
        echo "  -> Removing stale containers using $vol..."
        echo "$containers" | xargs docker rm -f 2>/dev/null || true
    fi
    docker volume rm "$vol" 2>/dev/null || true
}

if [ "$CLEAN_BUILD" = true ]; then
    echo "[*] --clean: removing cached build files..."
    cleanup_volume "$DEPS_VOLUME"
    cleanup_volume "$ASSETS_VOLUME"
fi

docker volume create "$DEPS_VOLUME" 2>/dev/null || true
docker volume create "$ASSETS_VOLUME" 2>/dev/null || true
echo "[*] Using cache volumes: $DEPS_VOLUME, $ASSETS_VOLUME"

# -------------------------------------------------
# 4. CREATE OUTPUT DIRECTORY
# -------------------------------------------------
mkdir -p "$SCRIPT_DIR/output"

# -------------------------------------------------
# 5. RUN THE BUILD
# -------------------------------------------------
echo "[*] Starting build container..."
echo "    stk-code:   $PROJECT_ROOT/stk-code"
echo "    stk-assets: $PROJECT_ROOT/stk-assets"
[ -n "$KARTS_DIR" ] && echo "    karts:      $KARTS_DIR"
echo ""

DOCKER_RUN_ARGS=(
    --rm
    -e "COMPILE_ARCH=$COMPILE_ARCH"
    -e "BUILD_TYPE=$BUILD_TYPE"
    -e "JOBS=${JOBS:-}"
    -v "$PROJECT_ROOT/stk-code:/mnt/stk-code:ro"
    -v "$PROJECT_ROOT/stk-assets:/mnt/stk-assets:ro"
    -v "$DEPS_VOLUME:/build/deps-cache"
    -v "$ASSETS_VOLUME:/build/assets-cache"
    -v "$SCRIPT_DIR/output:/output"
)

# Mount karts only if --karts-dir was provided
if [ -n "$KARTS_DIR" ]; then
    DOCKER_RUN_ARGS+=(-v "$KARTS_DIR:/mnt/karts:ro")
fi

if [ "$SHELL_MODE" = true ]; then
    docker run -it "${DOCKER_RUN_ARGS[@]}" -e "SHELL_MODE=true" "$IMAGE_NAME"
else
    docker run "${DOCKER_RUN_ARGS[@]}" "$IMAGE_NAME"
fi

# -------------------------------------------------
# 6. DONE
# -------------------------------------------------
if [ "$SHELL_MODE" = false ]; then
    echo ""
    echo "=== Windows build ready ==="
    if [ "$COMPILE_ARCH" = "all" ]; then
        echo "  x86_64:  windows/output/x86_64/supertuxkart.exe"
        echo "  aarch64: windows/output/aarch64/supertuxkart.exe"
    else
        echo "  File: windows/output/${COMPILE_ARCH}/supertuxkart.exe"
        if [ -f "$SCRIPT_DIR/output/${COMPILE_ARCH}/supertuxkart.exe" ]; then
            echo "  Size: $(du -h "$SCRIPT_DIR/output/${COMPILE_ARCH}/supertuxkart.exe" | cut -f1)"
        fi
    fi
fi
