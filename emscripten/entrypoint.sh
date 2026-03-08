#!/bin/bash
set -e

# ── STK Emscripten Build (runs inside Docker container) ──
#
# Usage:  entrypoint.sh [shell]
#
# Expected mounts (set by build.sh):
#   /mnt/stk-code         STK 1.5 source (read-only)
#   /mnt/stk-assets       STK assets (read-only)
#   /mnt/karts            Custom kart assets (read-only, optional)
#   /mnt/web              Web shell files (read-only)
#   /build/deps-cache     Persistent volume for compiled WASM dependencies
#   /build/assets-cache   Persistent volume for packed game assets
#   /output               Where the final web directory is written
#
# Baked into image:
#   /patches/src-patches  Emscripten-specific source patches

JOBS="${JOBS:-$(nproc)}"
ASSET_QUALITY="${ASSET_QUALITY:-low}"

# -------------------------------------------------
# 0. PARSE ARGUMENTS
# -------------------------------------------------
TARGET="${1:-build}"

if [ "$TARGET" = "shell" ]; then
    echo "=== STK Emscripten Build Shell ==="
    echo "Emscripten: $(emcc --version | head -1)"
    echo "Mounts: /mnt/stk-code, /mnt/stk-assets"
    exec bash
fi

echo "=== STK Emscripten Build ==="
echo "Emscripten: $(emcc --version | head -1)"
echo "Jobs:       $JOBS"
echo "Quality:    $ASSET_QUALITY"
echo ""

# -------------------------------------------------
# PRE-FLIGHT CHECKS
# -------------------------------------------------
for mount in /mnt/stk-code /mnt/stk-assets /mnt/web; do
    if [ ! -d "$mount" ]; then
        echo "Error: $mount is not mounted. Run via './emscripten/build.sh'."
        exit 1
    fi
done

# -------------------------------------------------
# 1. COPY SOURCE INTO WRITABLE BUILD DIRECTORY + INJECT KARTS
# -------------------------------------------------
echo "[1/5] Copying source tree..."
mkdir -p /build

if [ -d /build/stk-code ]; then
    echo "  -> Refreshing /build/stk-code..."
    rm -rf /build/stk-code
fi
cp -a /mnt/stk-code /build/stk-code
rm -rf /build/stk-code/cmake_build  # Remove host cmake cache if present

if [ -d /build/stk-assets ]; then
    echo "  -> Refreshing /build/stk-assets..."
    rm -rf /build/stk-assets
fi
cp -a /mnt/stk-assets /build/stk-assets

# Inject custom karts (only if /mnt/karts is mounted)
KART_HASH="none"
if [ -d /mnt/karts ]; then
    KARTLIST="/mnt/karts/.kartlist"
    if [ -f "$KARTLIST" ]; then
        KART_COUNT=0
        while IFS= read -r line || [ -n "$line" ]; do
            line=$(echo "$line" | sed 's/#.*//' | xargs)  # strip comments + whitespace
            [ -z "$line" ] && continue
            if [ -d "/mnt/karts/$line" ]; then
                rsync -a --exclude='blender/' "/mnt/karts/$line/" "/build/stk-assets/karts/$line/"
                KART_COUNT=$((KART_COUNT + 1))
                echo "  -> $line"
            else
                echo "  -> WARNING: $line listed in .kartlist but directory not found"
            fi
        done < "$KARTLIST"
        echo "  -> Injected $KART_COUNT custom karts"
    else
        echo "  -> No .kartlist found in /mnt/karts, skipping custom karts"
    fi

    # Compute kart hash for cache invalidation (kartlist contents + kart.xml files)
    if [ -f /mnt/karts/.kartlist ]; then
        KART_HASH=$( (cat /mnt/karts/.kartlist; find /build/stk-assets/karts/ -maxdepth 2 -name "kart.xml" 2>/dev/null | sort | xargs cat 2>/dev/null) | sha256sum | cut -d' ' -f1)
    fi
else
    echo "  -> No /mnt/karts mounted, skipping custom karts"
fi

# -------------------------------------------------
# 2. APPLY EMSCRIPTEN SOURCE PATCHES
# -------------------------------------------------
echo "[2/5] Applying Emscripten source patches..."
if [ -d /patches/src-patches/src ]; then
    cp -rvf /patches/src-patches/src/* /build/stk-code/src/ 2>&1 | tail -5
fi
if [ -d /patches/src-patches/lib ]; then
    cp -rvf /patches/src-patches/lib/* /build/stk-code/lib/ 2>&1 | tail -5
fi
if [ -f /patches/src-patches/CMakeLists.txt ]; then
    cp -vf /patches/src-patches/CMakeLists.txt /build/stk-code/CMakeLists.txt
fi
echo "  -> Emscripten patches applied ($(find /patches/src-patches -type f ! -name '.DS_Store' | wc -l) files)"

# -------------------------------------------------
# 3. BUILD WASM DEPENDENCIES (cached in /build/deps-cache)
# -------------------------------------------------
echo "[3/5] Building Emscripten dependencies..."
PREFIX="/build/deps-cache/prefix"

if [ -d "$PREFIX/lib" ] && [ -f "$PREFIX/lib/libcurl.a" ]; then
    echo "  -> Using cached dependencies from $PREFIX"
    # Rebuild harfbuzz with FreeType support if needed
    if [ ! -f "$PREFIX/lib/.harfbuzz_ft_built" ]; then
        echo "  -> Rebuilding harfbuzz with FreeType support..."
        /scripts/build_deps.sh "$PREFIX"
    fi
else
    echo "  -> Compiling dependencies (first run, ~10-15 min)..."
    /scripts/build_deps.sh "$PREFIX"
fi

# Ensure Emscripten SDL2 port is built with pthread support
# Clear any cached non-threaded SDL2 port and let emcc rebuild with -pthread
echo "  -> Ensuring SDL2 threaded port..."
embuilder build sdl2-mt 2>/dev/null || embuilder build sdl2 --force 2>/dev/null || true

# -------------------------------------------------
# 4. COMPILE STK WITH EMSCRIPTEN
# -------------------------------------------------
echo "[4/5] Compiling SuperTuxKart with Emscripten..."
BUILD_DIR="/build/stk-code/cmake_build"
mkdir -p "$BUILD_DIR"
cd "$BUILD_DIR"

# Symlink prefix into source tree so CMakeLists.txt can find it
ln -sfn "$PREFIX" /build/stk-code/emscripten_prefix

echo "  -> CMake configure..."
emcmake cmake /build/stk-code \
    -DNO_SHADERC=on \
    -DBUILD_RECORDER=0 \
    -DPTHREAD_LIBRARY="" \
    -DCMAKE_BUILD_TYPE=Release

echo "  -> Building with $JOBS parallel jobs..."
emmake make -j"$JOBS"

echo "  -> Applying JS patches..."
python3 /scripts/patch_js.py /scripts/fragments "$BUILD_DIR/bin/supertuxkart.js"

# -------------------------------------------------
# 5. PACK ASSETS AND BUNDLE OUTPUT
# -------------------------------------------------
echo "[5/5] Packing assets and bundling output..."
WEB_DIR="/output/web"
mkdir -p "$WEB_DIR/game"

# Copy compiled WASM/JS files
cp "$BUILD_DIR"/bin/supertuxkart.* "$WEB_DIR/game/"

# Pack assets (cached by kart hash + pack script hash)
PACK_HASH=$(sha256sum /scripts/pack_assets.sh | cut -d' ' -f1)
CACHE_KEY="${KART_HASH}_${PACK_HASH}"
CACHED_KEY=""
if [ -f /build/assets-cache/cache_key.txt ]; then
    CACHED_KEY=$(cat /build/assets-cache/cache_key.txt)
fi

pack_quality() {
    local quality="$1"
    local texture_size="$2"
    local out_base="$WEB_DIR/game/data_${quality}"

    if [ -f "/build/assets-cache/data_${quality}_core.tar.zst.manifest" ] && \
       [ -f "/build/assets-cache/data_${quality}_tracks.tar.zst.manifest" ] && \
       [ "$CACHED_KEY" = "$CACHE_KEY" ]; then
        echo "  -> Restoring cached $quality assets..."
        cp /build/assets-cache/data_${quality}_core.tar.zst.* "$WEB_DIR/game/" 2>/dev/null || true
        cp /build/assets-cache/data_${quality}_tracks.tar.zst.* "$WEB_DIR/game/" 2>/dev/null || true
    else
        echo "  -> Packing $quality assets (texture size: ${texture_size}px)..."
        /scripts/pack_assets.sh /build/stk-assets /build/stk-code "$out_base" "$texture_size"
        # Cache for next time
        cp "$WEB_DIR"/game/data_${quality}_core.tar.zst.* /build/assets-cache/ 2>/dev/null || true
        cp "$WEB_DIR"/game/data_${quality}_tracks.tar.zst.* /build/assets-cache/ 2>/dev/null || true
    fi
}

case "$ASSET_QUALITY" in
    low)  pack_quality "low" 256 ;;
    mid)  pack_quality "mid" 512 ;;
    high) pack_quality "high" 1024 ;;
    all)
        pack_quality "low" 256
        pack_quality "mid" 512
        pack_quality "high" 1024
        ;;
esac

echo "$CACHE_KEY" > /build/assets-cache/cache_key.txt

# Copy web shell files
cp /mnt/web/* "$WEB_DIR/" 2>/dev/null || true

echo ""
echo "=== BUILD COMPLETE ==="
echo "  Output: /output/web/"
echo "  Serve:  cd emscripten/output/web && python3 run_server.py"
echo ""
