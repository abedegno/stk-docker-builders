#!/bin/bash
set -e

# ── STK Windows Build (runs inside Docker container) ──
#
# Configuration via environment variables (set by build.sh):
#   COMPILE_ARCH   x86_64 | aarch64 | all   (default: x86_64)
#   BUILD_TYPE     Debug | Release           (default: Debug)
#   SHELL_MODE     true | false              (default: false)
#   JOBS           parallel job count        (default: nproc)
#
# Expected mounts (set by build.sh):
#   /mnt/stk-code      STK source (read-only)
#   /mnt/stk-assets    STK assets (read-only)
#   /mnt/karts         Custom karts (read-only, optional)
#   /build/deps-cache  Persistent volume for dependency cache
#   /build/assets-cache Persistent volume for asset cache
#   /output            Where the final binaries are written

LLVM_PREFIX="${LLVM_MINGW_DIR:-/opt/llvm-mingw}"
JOBS="${JOBS:-$(nproc)}"
COMPILE_ARCH="${COMPILE_ARCH:-x86_64}"
BUILD_TYPE="${BUILD_TYPE:-Debug}"
SHELL_MODE="${SHELL_MODE:-false}"

# -------------------------------------------------
# Handle shell mode
# -------------------------------------------------
if [ "$SHELL_MODE" = "true" ]; then
    echo "=== STK Windows Build Shell ==="
    echo "llvm-mingw: $LLVM_PREFIX"
    echo "Mounts: /mnt/stk-code, /mnt/stk-assets"
    [ -d /mnt/karts ] && echo "        /mnt/karts"
    exec bash
fi

# -------------------------------------------------
# Handle --arch all (recursive)
# -------------------------------------------------
if [ "$COMPILE_ARCH" = "all" ]; then
    echo "=== Building all Windows architectures ==="
    COMPILE_ARCH=x86_64 BUILD_TYPE="$BUILD_TYPE" JOBS="$JOBS" "$0"
    COMPILE_ARCH=aarch64 BUILD_TYPE="$BUILD_TYPE" JOBS="$JOBS" "$0"
    exit 0
fi

# -------------------------------------------------
# Validate target
# -------------------------------------------------
if [ "$COMPILE_ARCH" != "x86_64" ] && [ "$COMPILE_ARCH" != "aarch64" ]; then
    echo "Error: Unknown COMPILE_ARCH '$COMPILE_ARCH'"
    echo "Set COMPILE_ARCH to x86_64, aarch64, or all"
    exit 1
fi

echo "=== STK Windows Build ==="
echo "Target:     Windows $COMPILE_ARCH"
echo "Build type: $BUILD_TYPE"
echo "Toolchain:  llvm-mingw ($LLVM_PREFIX)"
echo "Jobs:       $JOBS"
echo ""

# -------------------------------------------------
# Pre-flight checks
# -------------------------------------------------
for mount in /mnt/stk-code /mnt/stk-assets; do
    if [ ! -d "$mount" ]; then
        echo "Error: $mount is not mounted. Run via './windows/build.sh'."
        exit 1
    fi
done

DEP_ARCHIVE="/opt/stk-deps/dependencies-win-${COMPILE_ARCH}.zip"
if [ ! -f "$DEP_ARCHIVE" ]; then
    echo "Error: Dependency archive not found: $DEP_ARCHIVE"
    exit 1
fi

# -------------------------------------------------
# Step 1. Copy source tree + inject karts
# -------------------------------------------------
echo "[1/4] Copying source tree..."
mkdir -p /build

if [ -d /build/stk-code ]; then
    echo "  -> Refreshing /build/stk-code..."
    rm -rf /build/stk-code
fi
cp -a /mnt/stk-code /build/stk-code

if [ -d /build/stk-assets ]; then
    echo "  -> Refreshing /build/stk-assets..."
    rm -rf /build/stk-assets
fi
cp -a /mnt/stk-assets /build/stk-assets

# Inject custom karts (only if /mnt/karts is mounted)
if [ -d /mnt/karts ]; then
    echo "  -> Injecting custom karts..."
    KARTLIST="/mnt/karts/.kartlist"
    if [ -f "$KARTLIST" ]; then
        KART_COUNT=0
        while IFS= read -r line || [ -n "$line" ]; do
            line=$(echo "$line" | sed 's/#.*//' | xargs)  # strip comments + whitespace
            [ -z "$line" ] && continue
            if [ -d "/mnt/karts/$line" ]; then
                rsync -a --exclude='blender/' "/mnt/karts/$line/" "/build/stk-assets/karts/$line/"
                KART_COUNT=$((KART_COUNT + 1))
                echo "     $line"
            else
                echo "     WARNING: $line listed in .kartlist but directory not found"
            fi
        done < "$KARTLIST"
        echo "  -> Injected $KART_COUNT custom karts"
    else
        echo "  -> No .kartlist found in /mnt/karts, skipping"
    fi
else
    echo "  -> No /mnt/karts mounted, skipping custom karts"
fi

# -------------------------------------------------
# Step 2. Extract Windows dependencies
# -------------------------------------------------
echo "[2/4] Extracting Windows dependencies for $COMPILE_ARCH..."
DEPS_DIR="/build/stk-code/dependencies-win-${COMPILE_ARCH}"

if [ ! -d "$DEPS_DIR" ]; then
    unzip -q "$DEP_ARCHIVE" -d /build/stk-code/
    echo "  -> Extracted to $DEPS_DIR"
else
    echo "  -> Dependencies already extracted"
fi

# -------------------------------------------------
# Step 3. Configure + compile STK
# -------------------------------------------------
echo "[3/4] Compiling SuperTuxKart for Windows $COMPILE_ARCH ($BUILD_TYPE)..."
BUILD_DIR="/build/stk-code/cmake_build_win_${COMPILE_ARCH}"
mkdir -p "$BUILD_DIR"
cd "$BUILD_DIR"

# Configure
echo "  -> CMake configure..."
cmake .. -G Ninja \
    -DCMAKE_TOOLCHAIN_FILE=../cmake/Toolchain-llvm-mingw.cmake \
    -DCMAKE_BUILD_TYPE="${BUILD_TYPE}" \
    -DLLVM_ARCH="${COMPILE_ARCH}" \
    -DLLVM_PREFIX="${LLVM_PREFIX}" \
    -DBUILD_RECORDER=OFF \
    -DSERVER_ONLY=OFF

# Build
echo "  -> Building with $JOBS parallel jobs..."
ninja -j"$JOBS"

# -------------------------------------------------
# Step 4. Bundle output (exe + DLLs + data)
# -------------------------------------------------
echo "[4/4] Bundling output..."
OUT_DIR="/output/${COMPILE_ARCH}"
mkdir -p "$OUT_DIR"

# Copy the executable
if [ -f bin/supertuxkart.exe ]; then
    cp bin/supertuxkart.exe "$OUT_DIR/"
elif [ -f bin/Release/supertuxkart.exe ]; then
    cp bin/Release/supertuxkart.exe "$OUT_DIR/"
else
    EXE=$(find . -name "supertuxkart.exe" -type f | head -1)
    if [ -z "$EXE" ]; then
        echo "Error: supertuxkart.exe not found after build!"
        find . -name "*.exe" -type f 2>/dev/null || echo "(no .exe files found)"
        exit 1
    fi
    cp "$EXE" "$OUT_DIR/"
fi

# Copy dependency DLLs
if [ -d "$DEPS_DIR/bin" ]; then
    echo "  -> Copying dependency DLLs..."
    cp "$DEPS_DIR"/bin/*.dll "$OUT_DIR/" 2>/dev/null || true
fi

# Copy game data (stk-assets) alongside the exe
if [ -d /build/stk-assets/tracks ]; then
    echo "  -> Copying game data..."
    # STK expects data/ in the same directory or parent of the exe
    rsync -a --quiet /build/stk-assets/ "$OUT_DIR/data/" 2>/dev/null || \
        cp -a /build/stk-assets "$OUT_DIR/data"
fi

# Copy stk-code data (GUI, shaders, etc.)
if [ -d /build/stk-code/data ]; then
    echo "  -> Copying engine data..."
    rsync -a --quiet /build/stk-code/data/ "$OUT_DIR/data/" 2>/dev/null || \
        cp -a /build/stk-code/data/* "$OUT_DIR/data/"
fi

EXE_SIZE=$(du -h "$OUT_DIR/supertuxkart.exe" | cut -f1)
echo ""
echo "=== BUILD COMPLETE ==="
echo "  Target:     Windows $COMPILE_ARCH"
echo "  Build type: $BUILD_TYPE"
echo "  Exe:        output/${COMPILE_ARCH}/supertuxkart.exe ($EXE_SIZE)"
echo "  DLLs:       $(ls "$OUT_DIR"/*.dll 2>/dev/null | wc -l) files"
echo ""
