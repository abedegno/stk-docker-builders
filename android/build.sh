#!/bin/bash
set -e

# -- STK Android Builder (host-side wrapper) --
#
# Builds the Docker toolchain image (cached after first run),
# then runs the cross-compilation with local source mounted.
#
# Prerequisites:
#   - Docker installed and running
#   - stk-code/ and stk-assets/ present relative to PROJECT_ROOT
#
# Usage:
#   ./android/build.sh                                # Debug ARM64 APK (default)
#   ./android/build.sh --arch armv7                   # Debug ARMv7 APK
#   ./android/build.sh --arch x86_64                  # Debug x86_64 APK
#   ./android/build.sh --release                      # Release ARM64 APK (optimised, signed)
#   ./android/build.sh --arch armv7 --release         # Release ARMv7 APK
#   ./android/build.sh --shell                        # Interactive shell in build container
#   ./android/build.sh --karts-dir ../karts           # Include custom karts
#   ./android/build.sh --clean                        # Rebuild deps from scratch (keeps asset cache)
#   ./android/build.sh --clean-assets                 # Rebuild assets from scratch
#
# Output:
#   android/output/supertuxkart-<arch>.apk

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$SCRIPT_DIR/.."

# -------------------------------------------------
# LOG SETUP -- tee all output to a timestamped log file
# -------------------------------------------------
mkdir -p "$SCRIPT_DIR/output"
LOG_FILE="$SCRIPT_DIR/output/build-$(date +%Y%m%d-%H%M%S).log"
exec > >(tee -a "$LOG_FILE") 2>&1
echo "Log: $LOG_FILE"

echo "=== STK Android Builder ==="

# -------------------------------------------------
# 0. PARSE ARGUMENTS
# -------------------------------------------------
CLEAN_DEPS=false
CLEAN_ASSETS=false
COMPILE_ARCH="aarch64"
BUILD_TYPE="debug"
SHELL_MODE=false
KARTS_DIR=""
while [[ $# -gt 0 ]]; do
    case $1 in
        --clean)
            CLEAN_DEPS=true
            shift
            ;;
        --clean-assets)
            CLEAN_ASSETS=true
            shift
            ;;
        --arch)
            COMPILE_ARCH="$2"
            shift 2
            ;;
        --release)
            BUILD_TYPE="release"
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
            echo "Usage: $0 [--arch aarch64|armv7|x86_64|x86|all] [--release] [--shell] [--clean] [--clean-assets] [--karts-dir <path>]"
            exit 1
            ;;
    esac
done

# Validate architecture
case "$COMPILE_ARCH" in
    aarch64|armv7|x86_64|x86|all) ;;
    *)
        echo "Error: --arch must be 'aarch64', 'armv7', 'x86_64', 'x86', or 'all' (got '$COMPILE_ARCH')"
        exit 1
        ;;
esac

# Handle --arch all by recursively calling ourselves for each architecture
if [ "$COMPILE_ARCH" = "all" ]; then
    EXTRA_ARGS=()
    [ "$CLEAN_DEPS" = true ] && EXTRA_ARGS+=(--clean)
    [ "$CLEAN_ASSETS" = true ] && EXTRA_ARGS+=(--clean-assets)
    [ "$BUILD_TYPE" = "release" ] && EXTRA_ARGS+=(--release)
    [ -n "$KARTS_DIR" ] && EXTRA_ARGS+=(--karts-dir "$KARTS_DIR")

    for arch in aarch64 armv7 x86_64 x86; do
        echo ""
        echo "========================================"
        echo "  Building for $arch"
        echo "========================================"
        "$0" --arch "$arch" "${EXTRA_ARGS[@]}"
    done
    echo ""
    echo "=== All architectures built ==="
    exit 0
fi

echo "Target architecture: $COMPILE_ARCH"
echo "Build type:          $BUILD_TYPE"

# -------------------------------------------------
# 0b. RELEASE SIGNING SETUP
# -------------------------------------------------
KEYSTORE_DIR="$SCRIPT_DIR/keystore"
KEYSTORE_FILE="$KEYSTORE_DIR/stk-release.jks"
STK_STOREPASS="stk12345"
STK_ALIAS="stk-release"

if [ "$BUILD_TYPE" = "release" ]; then
    if [ ! -f "$KEYSTORE_FILE" ]; then
        echo "Error: Signing keystore not found at $KEYSTORE_FILE"
        echo "Generate one with:"
        echo "  keytool -genkey -v -keystore $KEYSTORE_FILE \\"
        echo "    -keyalg RSA -keysize 2048 -validity 10000 \\"
        echo "    -alias $STK_ALIAS -storepass $STK_STOREPASS \\"
        echo '    -dname "CN=STK, O=Dev, C=US"'
        exit 1
    fi
    echo "Signing keystore:   $KEYSTORE_FILE"
fi

# -------------------------------------------------
# 1. PRE-FLIGHT CHECKS
# -------------------------------------------------
if ! command -v docker &> /dev/null; then
    echo "Error: Docker is not installed or not in PATH"
    exit 1
fi

if [ ! -d "$PROJECT_ROOT/stk-code" ]; then
    echo "Error: stk-code/ not found at $PROJECT_ROOT/stk-code"
    exit 1
fi

if [ ! -d "$PROJECT_ROOT/stk-assets" ]; then
    echo "Error: stk-assets/ not found at $PROJECT_ROOT/stk-assets"
    exit 1
fi

if [ -n "$KARTS_DIR" ] && [ ! -d "$KARTS_DIR" ]; then
    echo "Error: --karts-dir path not found: $KARTS_DIR"
    exit 1
fi

# -------------------------------------------------
# 2. BUILD TOOLCHAIN IMAGE (cached after first run)
# -------------------------------------------------
IMAGE_NAME="stk-android-toolchain"
echo "[*] Building toolchain image '$IMAGE_NAME'..."
# NDK and build-tools from sdkmanager are x86_64 only -- must build/run as amd64
docker build --platform linux/amd64 -f "$SCRIPT_DIR/Dockerfile" -t "$IMAGE_NAME" "$SCRIPT_DIR"

# -------------------------------------------------
# 3. CREATE PERSISTENT VOLUME FOR COMPILED DEPS
# -------------------------------------------------
# Per-arch cache volumes so architectures don't clobber each other
DEPS_VOLUME="stk-android-deps-${COMPILE_ARCH}"
ASSETS_VOLUME="stk-android-assets"

# Stop and remove any containers using a given volume, then delete the volume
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

if [ "$CLEAN_DEPS" = true ]; then
    echo "[*] --clean: removing cached compiled dependencies..."
    cleanup_volume "$DEPS_VOLUME"
fi

if [ "$CLEAN_ASSETS" = true ]; then
    echo "[*] --clean-assets: removing cached assets..."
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
[ -n "$KARTS_DIR" ] && echo "    karts:      $KARTS_DIR"
echo ""

# Build the docker run command with conditional mounts
DOCKER_RUN_ARGS=(
    --rm --platform linux/amd64
    -e "COMPILE_ARCH=$COMPILE_ARCH"
    -e "BUILD_TYPE=$BUILD_TYPE"
    -e "JOBS=${JOBS:-}"
    -v "$PROJECT_ROOT/stk-code:/mnt/stk-code:ro"
    -v "$PROJECT_ROOT/stk-assets:/mnt/stk-assets:ro"
    -v "$DEPS_VOLUME:/build/deps-cache"
    -v "$ASSETS_VOLUME:/build/assets-cache"
    -v "$SCRIPT_DIR/output:/output"
)

# Conditionally mount karts directory
if [ -n "$KARTS_DIR" ]; then
    DOCKER_RUN_ARGS+=(-v "$KARTS_DIR:/mnt/karts:ro")
fi

# Mount helper scripts if they exist
if [ -f "$SCRIPT_DIR/generate_assets_parallel.sh" ]; then
    DOCKER_RUN_ARGS+=(-v "$SCRIPT_DIR/generate_assets_parallel.sh:/mnt/generate_assets_parallel/generate_assets_parallel.sh:ro")
fi
if [ -f "$SCRIPT_DIR/make_deps_stk15.sh" ]; then
    DOCKER_RUN_ARGS+=(-v "$SCRIPT_DIR/make_deps_stk15.sh:/mnt/make_deps_stk15/make_deps_stk15.sh:ro")
fi

if [ "$BUILD_TYPE" = "release" ]; then
    DOCKER_RUN_ARGS+=(
        -v "$KEYSTORE_DIR:/build/keystore:ro"
        -e "STK_KEYSTORE=/build/keystore/stk-release.jks"
        -e "STK_STOREPASS=$STK_STOREPASS"
        -e "STK_ALIAS=$STK_ALIAS"
    )
fi

if [ "$SHELL_MODE" = true ]; then
    echo "[*] Launching interactive shell..."
    DOCKER_RUN_ARGS+=(-it --entrypoint /bin/bash)
    docker run "${DOCKER_RUN_ARGS[@]}" "$IMAGE_NAME"
    exit 0
fi

docker run "${DOCKER_RUN_ARGS[@]}" "$IMAGE_NAME"

# -------------------------------------------------
# 6. RENAME APK WITH ARCHITECTURE SUFFIX
# -------------------------------------------------
APK_NAME="supertuxkart-${COMPILE_ARCH}.apk"
if [ -f "$SCRIPT_DIR/output/supertuxkart.apk" ]; then
    mv "$SCRIPT_DIR/output/supertuxkart.apk" "$SCRIPT_DIR/output/$APK_NAME"
fi

# -------------------------------------------------
# 7. DONE
# -------------------------------------------------
echo ""
echo "=== APK ready ==="
echo "  File: android/output/$APK_NAME"
echo "  Size: $(du -h "$SCRIPT_DIR/output/$APK_NAME" | cut -f1)"
echo ""
echo "Install on device:"
echo "  adb install android/output/$APK_NAME"
echo ""
echo "Or over network:"
echo "  adb connect <device-ip>"
echo "  adb install android/output/$APK_NAME"
