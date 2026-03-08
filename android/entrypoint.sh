#!/bin/bash
set -e

# -- STK Android Build (runs inside Docker container) --
#
# Expected mounts:
#   /mnt/stk-code      STK source (read-only)
#   /mnt/stk-assets    STK assets (read-only)
#   /mnt/karts          Custom karts (read-only, optional)
#   /build/deps-cache  Persistent volume for compiled deps
#   /build/assets-cache Persistent volume for generated assets
#   /output            Where the final APK is written

# Interactive shell mode: if first argument is "shell", drop into bash
if [ "${1:-}" = "shell" ]; then
    echo "Entering interactive shell..."
    exec /bin/bash
fi

echo "=== STK Android Build ==="
echo "Architecture: $COMPILE_ARCH"
echo "Build type:   $BUILD_TYPE"

# Version must match the stamp file in data/ (supertuxkart.1.5)
export PROJECT_VERSION="1.5"
export PROJECT_CODE="1"

# Ensure signing vars are exported for make.sh (passed via docker -e)
export BUILD_TYPE="${BUILD_TYPE:-debug}"
export STK_KEYSTORE="${STK_KEYSTORE:-}"
export STK_STOREPASS="${STK_STOREPASS:-}"
export STK_ALIAS="${STK_ALIAS:-}"

# Use JOBS env var if set, otherwise default to nproc
JOBS="${JOBS:-$(nproc)}"

if [ "$BUILD_TYPE" = "release" ]; then
    echo "Release signing:"
    echo "  Keystore: $STK_KEYSTORE"
    echo "  Alias:    $STK_ALIAS"
    if [ ! -f "$STK_KEYSTORE" ]; then
        echo "Error: Keystore file not found at $STK_KEYSTORE"
        exit 1
    fi
fi

# -------------------------------------------------
# 0. PRE-FLIGHT CHECKS
# -------------------------------------------------
for mount in /mnt/stk-code /mnt/stk-assets; do
    if [ ! -d "$mount" ]; then
        echo "Error: $mount is not mounted. Run via build.sh."
        exit 1
    fi
done

# Map COMPILE_ARCH to ABI name
case "$COMPILE_ARCH" in
    aarch64) ABI_NAME="arm64-v8a" ;;
    armv7)   ABI_NAME="armeabi-v7a" ;;
    x86_64)  ABI_NAME="x86_64" ;;
    x86)     ABI_NAME="x86" ;;
    *)
        echo "Error: Unknown COMPILE_ARCH '$COMPILE_ARCH' (expected aarch64, armv7, x86_64, or x86)"
        exit 1
        ;;
esac

# -------------------------------------------------
# 1. COPY SOURCE TREE + INJECT KARTS
# -------------------------------------------------
echo "[1/5] Copying source tree..."
mkdir -p /build

if [ ! -d /build/stk-code ]; then
    cp -a /mnt/stk-code /build/stk-code
else
    echo "  -> /build/stk-code exists, refreshing..."
    rm -rf /build/stk-code
    cp -a /mnt/stk-code /build/stk-code
fi

if [ ! -d /build/stk-assets ]; then
    cp -a /mnt/stk-assets /build/stk-assets
else
    echo "  -> /build/stk-assets exists, refreshing..."
    rm -rf /build/stk-assets
    cp -a /mnt/stk-assets /build/stk-assets
fi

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

        # Compute kart hash for cache invalidation
        KART_HASH=$( (cat /mnt/karts/.kartlist; find /build/stk-assets/karts/ -maxdepth 2 -name "kart.xml" 2>/dev/null | sort | xargs cat 2>/dev/null) | sha256sum | cut -d' ' -f1)
    else
        echo "  -> /mnt/karts mounted but no .kartlist found, skipping custom karts"
    fi
else
    echo "  -> No custom karts mounted"
fi

# -------------------------------------------------
# 2. PREPARE ANDROID DEPENDENCIES
# -------------------------------------------------
echo "[2/5] Extracting Android dependencies..."
DEP_ARCHIVE="/opt/stk-deps/dependencies-android-src.tar.xz"

mkdir -p /build/stk-code/lib

# The tar.xz extracts flat (./curl/, ./freetype/, etc.) into lib/
# Use a stamp file to avoid re-extracting on every run
if [ ! -f /build/stk-code/lib/.deps-extracted ]; then
    echo "  -> Extracting $DEP_ARCHIVE..."
    tar -xf "$DEP_ARCHIVE" -C /build/stk-code/lib/
    touch /build/stk-code/lib/.deps-extracted
else
    echo "  -> Dependencies already extracted"
fi

# The tar.xz is built with `submodules: true` (not recursive), so the nested
# linkernsbypass submodule inside libadrenotools is missing. Overlay the
# properly cloned version from /opt/stk-deps/libadrenotools/.
echo "  -> Overlaying complete libadrenotools (with linkernsbypass submodule)..."
rm -rf /build/stk-code/lib/libadrenotools
cp -a /opt/stk-deps/libadrenotools /build/stk-code/lib/libadrenotools

# Mesa (Adreno Vulkan driver) is Qualcomm-only -- not needed for most devices.
# Skip it with a stamp file. libadrenotools is still needed because SDL2
# links against it regardless of GPU vendor.
echo "  -> Skipping mesa build (Adreno-only)..."
DEPS_ABI="/build/stk-code/android/deps-${ABI_NAME}"
mkdir -p "$DEPS_ABI"
mkdir -p "/build/stk-code/android/mesa/${ABI_NAME}"
touch "$DEPS_ABI/mesa.stamp"

# Replace upstream make_deps.sh with our pre-patched version if available.
# This is a modified copy of STK 1.5's script with:
#   - cp -a instead of git clone for libadrenotools (submodules already present)
if [ -f /mnt/make_deps_stk15/make_deps_stk15.sh ]; then
    echo "  -> Installing pre-patched make_deps_stk15.sh..."
    cp /mnt/make_deps_stk15/make_deps_stk15.sh /build/stk-code/android/make_deps.sh
    chmod +x /build/stk-code/android/make_deps.sh
fi

# -------------------------------------------------
# 3. GENERATE ASSETS (cached in /build/assets-cache)
# -------------------------------------------------
cd /build/stk-code/android

# Check if the cached assets are still valid by comparing the cache key
CACHE_KEY="${KART_HASH}"
CACHED_KEY=""
if [ -f /build/assets-cache/cache_key.txt ]; then
    CACHED_KEY=$(cat /build/assets-cache/cache_key.txt)
fi

CACHE_VALID=false
if [ -d /build/assets-cache/assets ] && [ -f /build/assets-cache/assets/has_assets.txt ]; then
    if [ "$CACHED_KEY" = "$CACHE_KEY" ]; then
        CACHE_VALID=true
    else
        echo "  -> Cache key changed (karts), asset cache invalidated"
    fi
fi

if [ "$CACHE_VALID" = true ]; then
    echo "[3/5] Restoring cached assets (cache key matches)..."
    cp -a /build/assets-cache/assets /build/stk-code/android/assets
else
    echo "[3/5] Generating Android assets (this is slow, but only runs once)..."

    # STK's generate_assets.sh expects stk-assets alongside stk-code
    if [ ! -e /build/stk-code/../stk-assets ]; then
        ln -sf /build/stk-assets /build/stk-assets
    fi

    export ASSETS_DIR=/build/stk-assets

    # Replace upstream generate_assets.sh with parallelised version if available.
    if [ -f /mnt/generate_assets_parallel/generate_assets_parallel.sh ]; then
        echo "  -> Installing parallelised generate_assets.sh..."
        cp /mnt/generate_assets_parallel/generate_assets_parallel.sh \
           /build/stk-code/android/generate_assets.sh
        chmod +x /build/stk-code/android/generate_assets.sh
    fi

    ./generate_assets.sh

    # Cache for next time
    echo "  -> Caching generated assets..."
    rm -rf /build/assets-cache/assets
    cp -a /build/stk-code/android/assets /build/assets-cache/assets
    echo "$CACHE_KEY" > /build/assets-cache/cache_key.txt
fi

# -------------------------------------------------
# 4. COMPILE DEPENDENCIES & STK
# -------------------------------------------------
echo "[4/5] Compiling..."

# Restore cached deps if available
if [ -d /build/deps-cache/obj ] && [ "$(ls -A /build/deps-cache/obj 2>/dev/null)" ]; then
    echo "  -> Restoring cached compiled dependencies..."
    mkdir -p "/build/stk-code/android/deps-${ABI_NAME}"
    cp -a /build/deps-cache/obj "/build/stk-code/android/deps-${ABI_NAME}/"
fi

# Build third-party dependencies (openal, curl, mbedtls, etc.)
chmod +x make_deps.sh 2>/dev/null || true
echo "  -> Building dependencies (this takes ~30 min on first run)..."
if ! ./make_deps.sh; then
    echo "Error: make_deps.sh failed"
    exit 1
fi

# Cache the compiled deps for next time
echo "  -> Caching compiled dependencies..."
mkdir -p /build/deps-cache
if [ -d "/build/stk-code/android/deps-${ABI_NAME}/obj" ]; then
    cp -a "/build/stk-code/android/deps-${ABI_NAME}/obj" /build/deps-cache/
fi

# Build STK itself
chmod +x make.sh 2>/dev/null || true
echo "  -> Building SuperTuxKart..."
if ! ./make.sh -j"$JOBS"; then
    echo "Error: make.sh failed"
    exit 1
fi

# -------------------------------------------------
# 5. EXTRACT APK
# -------------------------------------------------
echo "[5/5] Extracting APK..."
mkdir -p /output

# Find the built APK -- location varies by build type
APK=$(find /build/stk-code/android/build -name "*.apk" -type f | head -1)

if [ -z "$APK" ]; then
    echo "Error: No APK found after build!"
    echo "Build directory contents:"
    find /build/stk-code/android/build -name "*.apk" -o -name "*.aab" 2>/dev/null || echo "(empty)"
    exit 1
fi

cp "$APK" /output/supertuxkart.apk
APK_SIZE=$(du -h /output/supertuxkart.apk | cut -f1)

echo ""
echo "=== BUILD COMPLETE ==="
echo "APK: /output/supertuxkart.apk ($APK_SIZE)"
echo "Install: adb install android/output/supertuxkart.apk"
