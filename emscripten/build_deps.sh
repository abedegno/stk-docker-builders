#!/bin/bash
set -e
set -x

# ── Build C library dependencies with Emscripten ──
#
# Compiles ogg, vorbis, opus, opusfile, openssl, zlib, curl,
# libjpeg-turbo, libpng, freetype, and harfbuzz as static WASM libraries.
#
# Usage: build_deps.sh <prefix_dir>
#
# Output: Static .a libraries and headers in <prefix_dir>/

CORE_COUNT="$(nproc)"
PREFIX="${1:?Usage: build_deps.sh <prefix_dir>}"
BUILD_DIR="$(mktemp -d /tmp/deps-build-XXXXXX)"
INCLUDE="$PREFIX/include"
LIB="$PREFIX/lib"

mkdir -p "$PREFIX" "$BUILD_DIR"

export PKG_CONFIG_PATH="$LIB/pkgconfig"
export CFLAGS="-fwasm-exceptions -sSUPPORT_LONGJMP=wasm -pthread"
export CPPFLAGS="-fwasm-exceptions -sSUPPORT_LONGJMP=wasm -pthread"
export LDFLAGS="-fwasm-exceptions -sSUPPORT_LONGJMP=wasm -pthread"

clone_repo() {
    local url="$1"
    local tag="$2"
    local path="$3"
    if [ ! -d "$path" ]; then
        git clone "$url" -b "$tag" --depth=1 "$path"
    fi
}

# ── ogg ──────────────────────────────────────────
build_ogg() {
    local SRC_DIR="$BUILD_DIR/ogg"
    clone_repo "https://github.com/xiph/ogg" v1.3.5 "$SRC_DIR"
    cd "$SRC_DIR"
    ./autogen.sh
    emconfigure ./configure --host=none-linux --prefix="$PREFIX" --disable-shared
    emmake make -j"$CORE_COUNT"
    make install
}

# ── vorbis ───────────────────────────────────────
build_vorbis() {
    local SRC_DIR="$BUILD_DIR/vorbis"
    clone_repo "https://github.com/xiph/vorbis" v1.3.7 "$SRC_DIR"
    cd "$SRC_DIR"
    ./autogen.sh
    emconfigure ./configure --host=none-linux --prefix="$PREFIX" --with-ogg="$PREFIX" --disable-shared
    emmake make -j"$CORE_COUNT"
    make install
}

# ── opus ─────────────────────────────────────────
build_opus() {
    local SRC_DIR="$BUILD_DIR/opus"
    clone_repo "https://github.com/xiph/opus" v1.5.2 "$SRC_DIR"
    cd "$SRC_DIR"
    mkdir -p build && cd build
    emcmake cmake -G"Unix Makefiles" .. -DCMAKE_INSTALL_PREFIX:PATH="$PREFIX" \
        -DBUILD_SHARED_LIBS=OFF -DOPUS_STACK_PROTECTOR=OFF
    emmake make -j"$CORE_COUNT"
    make install
}

# ── opusfile ────────────────────────────────────
build_opusfile() {
    local SRC_DIR="$BUILD_DIR/opusfile"
    clone_repo "https://github.com/xiph/opusfile" v0.12 "$SRC_DIR"
    cd "$SRC_DIR"
    ./autogen.sh
    emconfigure ./configure --host=none-linux --prefix="$PREFIX" --disable-shared \
        --disable-http \
        DEPS_CFLAGS="-I$INCLUDE -I$INCLUDE/opus" DEPS_LIBS="-L$LIB -logg -lopus"
    emmake make -j"$CORE_COUNT"
    make install
}

# ── openssl ──────────────────────────────────────
build_openssl() {
    local SRC_DIR="$BUILD_DIR/openssl"
    clone_repo "https://github.com/openssl/openssl" openssl-3.3.0 "$SRC_DIR"
    cd "$SRC_DIR"
    emconfigure ./Configure linux-x32 -no-asm -static -no-afalgeng -no-dso \
        -DOPENSSL_SYS_NETWARE -DSIG_DFL=0 -DSIG_IGN=0 -DHAVE_FORK=0 \
        -DOPENSSL_NO_AFALGENG=1 -DOPENSSL_NO_SPEED=1 -DOPENSSL_NO_DYNAMIC_ENGINE -DDLOPEN_FLAG=0
    sed -i 's|^CROSS_COMPILE.*$|CROSS_COMPILE=|g' Makefile
    emmake make -j"$CORE_COUNT" build_generated libssl.a libcrypto.a
    cp -r include/openssl "$INCLUDE/"
    cp libcrypto.a libssl.a "$LIB/"
}

# ── zlib ─────────────────────────────────────────
build_zlib() {
    local SRC_DIR="$BUILD_DIR/zlib"
    clone_repo "https://github.com/madler/zlib" v1.3.1 "$SRC_DIR"
    cd "$SRC_DIR"
    emconfigure ./configure --prefix="$PREFIX" --static
    emmake make -j"$CORE_COUNT"
    make install
}

# ── curl ─────────────────────────────────────────
build_curl() {
    local SRC_DIR="$BUILD_DIR/curl"
    clone_repo "https://github.com/curl/curl" curl-8_8_0 "$SRC_DIR"
    cd "$SRC_DIR"
    autoreconf -fi
    emconfigure ./configure --host none-linux --prefix="$PREFIX" \
        --with-ssl="$PREFIX" --with-zlib="$PREFIX" \
        --disable-shared --disable-threaded-resolver \
        --without-libpsl --disable-netrc --disable-ipv6 \
        --disable-tftp --disable-ntlm-wb
    emmake make -j"$CORE_COUNT"
    make install
}

# ── libjpeg-turbo ────────────────────────────────
build_jpeg() {
    local SRC_DIR="$BUILD_DIR/jpeg"
    clone_repo "https://github.com/libjpeg-turbo/libjpeg-turbo" 3.0.3 "$SRC_DIR"
    cd "$SRC_DIR"
    mkdir -p build && cd build
    emcmake cmake -G"Unix Makefiles" -DCMAKE_INSTALL_PREFIX:PATH="$PREFIX" -DWITH_SIMD=0 -DENABLE_SHARED=0 ..
    emmake make -j"$CORE_COUNT"
    make install
}

# ── libpng ───────────────────────────────────────
build_png() {
    local SRC_DIR="$BUILD_DIR/png"
    clone_repo "https://github.com/pnggroup/libpng" v1.6.43 "$SRC_DIR"
    cd "$SRC_DIR"
    emconfigure ./configure --host none-linux --prefix="$PREFIX" --disable-shared \
        CPPFLAGS="$CPPFLAGS -I$INCLUDE" LDFLAGS="$LDFLAGS -L$LIB"
    emmake make -j"$CORE_COUNT"
    make install
}

# ── freetype (built twice: once without harfbuzz, once with) ──
build_freetype() {
    local with_harfbuzz="$1"
    local SRC_DIR="$BUILD_DIR/freetype"
    clone_repo "https://github.com/freetype/freetype" VER-2-13-2 "$SRC_DIR"
    cd "$SRC_DIR"
    rm -rf build && mkdir -p build && cd build

    if [ ! "$with_harfbuzz" ]; then
        emcmake cmake .. -DCMAKE_INSTALL_PREFIX:PATH="$PREFIX" \
            -DZLIB_LIBRARY="$LIB/libz.a" -DZLIB_INCLUDE_DIR="$INCLUDE" \
            -DPNG_LIBRARY="$LIB/libpng.a" -DPNG_PNG_INCLUDE_DIR="$INCLUDE"
    else
        emcmake cmake .. -DCMAKE_INSTALL_PREFIX:PATH="$PREFIX" \
            -DZLIB_LIBRARY="$LIB/libz.a" -DZLIB_INCLUDE_DIR="$INCLUDE" \
            -DPNG_LIBRARY="$LIB/libpng.a" -DPNG_PNG_INCLUDE_DIR="$INCLUDE" \
            -DHarfBuzz_LIBRARY="$LIB/libharfbuzz.a" -DHarfBuzz_INCLUDE_DIR="$INCLUDE/harfbuzz/" \
            -DFT_REQUIRE_HARFBUZZ=TRUE
    fi
    emmake make -j"$CORE_COUNT"
    make install
}

# ── harfbuzz ─────────────────────────────────────
build_harfbuzz() {
    local SRC_DIR="$BUILD_DIR/harfbuzz"
    clone_repo "https://github.com/harfbuzz/harfbuzz" 8.5.0 "$SRC_DIR"
    cd "$SRC_DIR"
    NOCONFIGURE=1 ./autogen.sh
    emconfigure ./configure --host=none-linux --prefix="$PREFIX" --disable-shared \
        PKG_CONFIG_PATH="$LIB/pkgconfig" \
        FREETYPE_CFLAGS="-I$INCLUDE/freetype2 -I$INCLUDE" \
        FREETYPE_LIBS="-L$LIB -lfreetype -lpng16 -lz"
    emmake make -j"$CORE_COUNT"
    make install
}

# ── Build all (skip already-built) ───────────────
echo "=== Building Emscripten dependencies ==="
echo "PREFIX: $PREFIX"

[ -d "$INCLUDE/ogg" ]       || build_ogg
[ -d "$INCLUDE/vorbis" ]    || build_vorbis
[ -d "$INCLUDE/opus" ]      || build_opus
[ -f "$LIB/libopusfile.a" ] || build_opusfile
[ -d "$INCLUDE/openssl" ]   || build_openssl
[ -f "$INCLUDE/zlib.h" ]    || build_zlib
[ -d "$INCLUDE/curl" ]      || build_curl
[ -f "$INCLUDE/turbojpeg.h" ] || build_jpeg
[ -f "$INCLUDE/png.h" ]     || build_png
[ -d "$INCLUDE/freetype2" ] || build_freetype

if [ ! -f "$LIB/.harfbuzz_ft_built" ]; then
    # Build (or rebuild) harfbuzz with FreeType support
    rm -rf "$INCLUDE/harfbuzz" "$LIB/libharfbuzz"*
    build_harfbuzz
    # Rebuild freetype with harfbuzz support
    rm -rf "$INCLUDE/freetype2"
    build_freetype true
    touch "$LIB/.harfbuzz_ft_built"
fi

echo "=== Dependencies built successfully ==="
echo "  Headers: $INCLUDE"
echo "  Libs:    $LIB"

# Clean up build directory
rm -rf "$BUILD_DIR"
