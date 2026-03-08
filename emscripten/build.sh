#!/bin/bash
set -e

# ── STK Emscripten Builder (host-side wrapper) ──
#
# Builds the Docker toolchain image (cached after first run),
# then runs the cross-compilation with local source mounted.
#
# Prerequisites:
#   - Docker installed and running
#   - stk-code/ and stk-assets/ present (run ./scripts/build.sh first)
#
# Usage:
#   ./emscripten/build.sh                          # Build (low quality assets)
#   ./emscripten/build.sh --quality mid             # Medium quality textures
#   ./emscripten/build.sh --quality all             # All quality tiers
#   ./emscripten/build.sh --karts-dir /path/to/karts  # Include custom karts
#   ./emscripten/build.sh --shell                   # Interactive bash inside container
#   ./emscripten/build.sh --clean                   # Remove build cache, rebuild from scratch
#
# Output:
#   emscripten/output/web/    (deployable web directory)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$SCRIPT_DIR/.."

# -------------------------------------------------
# LOG SETUP — tee all output to a timestamped log file
# -------------------------------------------------
mkdir -p "$SCRIPT_DIR/output"
LOG_FILE="$SCRIPT_DIR/output/build-$(date +%Y%m%d-%H%M%S).log"
exec > >(tee -a "$LOG_FILE") 2>&1
echo "Log: $LOG_FILE"

echo "=== STK Emscripten Builder ==="

# -------------------------------------------------
# 0. PARSE ARGUMENTS
# -------------------------------------------------
CLEAN_BUILD=false
ASSET_QUALITY="low"
SHELL_MODE=false
KARTS_DIR=""
while [[ $# -gt 0 ]]; do
    case $1 in
        --clean)
            CLEAN_BUILD=true
            shift
            ;;
        --quality)
            ASSET_QUALITY="$2"
            shift 2
            ;;
        --shell)
            SHELL_MODE=true
            shift
            ;;
        --karts-dir)
            KARTS_DIR="$2"
            shift 2
            ;;
        *)
            echo "Unknown option: $1"
            echo "Usage: $0 [--quality low|mid|high|all] [--karts-dir <path>] [--shell] [--clean]"
            exit 1
            ;;
    esac
done

if [ "$SHELL_MODE" = false ] && [ "$ASSET_QUALITY" != "low" ] && [ "$ASSET_QUALITY" != "mid" ] && [ "$ASSET_QUALITY" != "high" ] && [ "$ASSET_QUALITY" != "all" ]; then
    echo "Error: --quality must be 'low', 'mid', 'high', or 'all' (got '$ASSET_QUALITY')"
    exit 1
fi

echo "Asset quality: $ASSET_QUALITY"

# -------------------------------------------------
# 1. PRE-FLIGHT CHECKS
# -------------------------------------------------
if ! command -v docker &> /dev/null; then
    echo "Error: Docker is not installed or not in PATH"
    exit 1
fi

if [ ! -d "$PROJECT_ROOT/stk-code" ]; then
    echo "Error: stk-code/ not found."
    echo "  Run ./scripts/build.sh first to clone STK source."
    exit 1
fi

if [ ! -d "$PROJECT_ROOT/stk-assets" ]; then
    echo "Error: stk-assets/ not found."
    echo "  Run ./scripts/build.sh first to checkout STK assets."
    exit 1
fi

if [ -n "$KARTS_DIR" ] && [ ! -d "$KARTS_DIR" ]; then
    echo "Error: --karts-dir '$KARTS_DIR' does not exist."
    exit 1
fi

# -------------------------------------------------
# 2. BUILD TOOLCHAIN IMAGE (cached after first run)
# -------------------------------------------------
IMAGE_NAME="stk-emscripten-toolchain"
echo "[*] Building toolchain image '$IMAGE_NAME'..."
docker build -f "$SCRIPT_DIR/Dockerfile" -t "$IMAGE_NAME" "$SCRIPT_DIR"

# -------------------------------------------------
# 3. CREATE PERSISTENT VOLUMES FOR BUILD CACHE
# -------------------------------------------------
DEPS_VOLUME="stk-emscripten-deps"
ASSETS_VOLUME="stk-emscripten-assets"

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
echo "[*] Using cache volumes: deps=$DEPS_VOLUME, assets=$ASSETS_VOLUME"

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
if [ -n "$KARTS_DIR" ]; then
    echo "    karts:      $KARTS_DIR"
fi
echo ""

DOCKER_RUN_ARGS=(
    --rm
    -e "JOBS=${JOBS:-}"
    -e "ASSET_QUALITY=$ASSET_QUALITY"
    -v "$PROJECT_ROOT/stk-code:/mnt/stk-code:ro"
    -v "$PROJECT_ROOT/stk-assets:/mnt/stk-assets:ro"
    -v "$SCRIPT_DIR/web:/mnt/web:ro"
    -v "$DEPS_VOLUME:/build/deps-cache"
    -v "$ASSETS_VOLUME:/build/assets-cache"
    -v "$SCRIPT_DIR/output:/output"
)

# Conditionally mount karts directory
if [ -n "$KARTS_DIR" ]; then
    DOCKER_RUN_ARGS+=(-v "$KARTS_DIR:/mnt/karts:ro")
fi

if [ "$SHELL_MODE" = true ]; then
    docker run -it "${DOCKER_RUN_ARGS[@]}" "$IMAGE_NAME" shell
else
    docker run "${DOCKER_RUN_ARGS[@]}" "$IMAGE_NAME"
fi

# -------------------------------------------------
# 6. DONE
# -------------------------------------------------
if [ "$SHELL_MODE" = false ]; then
    # Package for GitHub Release upload
    echo "[*] Packaging game-web.tar.gz for release..."
    tar czf "$SCRIPT_DIR/output/game-web.tar.gz" -C "$SCRIPT_DIR/output/web" .
    echo ""
    echo "=== Emscripten build ready ==="
    echo "  Output: emscripten/output/web/"
    echo "  Release: emscripten/output/game-web.tar.gz"
    echo ""
    echo "Serve locally (with required CORS headers):"
    echo "  cd emscripten/output/web && python3 run_server.py"
    echo ""
    echo "Deploy to GitHub Pages:"
    echo "  gh release create v1.x.x emscripten/output/game-web.tar.gz"
    echo ""
    echo "Then open http://localhost:8000 in your browser."
fi
