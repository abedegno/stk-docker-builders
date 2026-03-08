# STK Windows Cross-Compilation Toolchain
#
# Cross-compiles SuperTuxKart for Windows (x86_64 / aarch64) using
# llvm-mingw on an ARM64 Linux image.  Runs natively on Apple Silicon
# via Docker Desktop — no QEMU emulation needed.
#
# STK source code and assets are NOT baked in — they are mounted at
# runtime via Docker volumes.  See build.sh for usage.

FROM ubuntu:22.04

ENV DEBIAN_FRONTEND=noninteractive

# ── System packages ──────────────────────────────────────────
RUN apt-get update && apt-get install -y --no-install-recommends \
    cmake \
    ninja-build \
    make \
    pkg-config \
    wget \
    unzip \
    xz-utils \
    ca-certificates \
    git \
    python3 \
    && rm -rf /var/lib/apt/lists/*

# ── llvm-mingw toolchain (UCRT, aarch64 Linux host) ─────────
# A single toolchain that cross-compiles to all Windows targets:
# i686, x86_64, armv7, aarch64.  UCRT variant targets Windows 10+.
ENV LLVM_MINGW_TAG=20251216
ENV LLVM_MINGW_DIR=/opt/llvm-mingw

RUN cd /tmp \
    && wget -q https://github.com/mstorsjo/llvm-mingw/releases/download/${LLVM_MINGW_TAG}/llvm-mingw-${LLVM_MINGW_TAG}-ucrt-ubuntu-22.04-aarch64.tar.xz \
    && tar -xf llvm-mingw-*.tar.xz \
    && mv llvm-mingw-${LLVM_MINGW_TAG}-ucrt-ubuntu-22.04-aarch64 ${LLVM_MINGW_DIR} \
    && rm llvm-mingw-*.tar.xz

ENV PATH="${LLVM_MINGW_DIR}/bin:${PATH}"

# ── STK Windows dependency archives (pre-built) ─────────────
# Downloaded once, cached in this layer.  Both arches included
# so either target can be built without re-downloading.
RUN mkdir -p /opt/stk-deps \
    && cd /opt/stk-deps \
    && wget -q https://github.com/supertuxkart/dependencies/releases/download/preview/dependencies-win-x86_64.zip \
    && wget -q https://github.com/supertuxkart/dependencies/releases/download/preview/dependencies-win-aarch64.zip

# ── Entrypoint ───────────────────────────────────────────────
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

ENTRYPOINT ["/entrypoint.sh"]
