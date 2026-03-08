# STK Emscripten/WebAssembly Toolchain
#
# Cross-compiles SuperTuxKart for the browser using Emscripten.
# STK source code and assets are NOT baked in — they are mounted at
# runtime via Docker volumes.  See build.sh for usage.

FROM emscripten/emsdk:latest

ENV DEBIAN_FRONTEND=noninteractive

# ── System packages (asset processing + build tools) ──
RUN apt-get update && apt-get install -y --no-install-recommends \
    rsync \
    imagemagick \
    pngquant \
    optipng \
    advancecomp \
    vorbis-tools \
    opus-tools \
    libjpeg-progs \
    bsdmainutils \
    zstd \
    autoconf \
    automake \
    libtool \
    pkg-config \
    ragel \
    && rm -rf /var/lib/apt/lists/*

# ── Pre-build Emscripten SDL2 ports ──
# This caches the Emscripten-provided SDL2 ports so the first cmake
# configure doesn't block on downloading them.
RUN embuilder build sdl2 sdl2_ttf sdl2_image

# ── Copy Emscripten source patches ──
# These are engine source overlays required for Emscripten/WebGL
# compatibility (audio codec support, texture handling, etc.)
COPY src-patches/ /patches/src-patches/

# ── Copy build scripts ──
COPY entrypoint.sh build_deps.sh pack_assets.sh patch_js.py /scripts/
COPY fragments/ /scripts/fragments/
RUN chmod +x /scripts/entrypoint.sh /scripts/build_deps.sh /scripts/pack_assets.sh

ENTRYPOINT ["/scripts/entrypoint.sh"]
