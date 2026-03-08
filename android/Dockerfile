# STK Android Build Toolchain
#
# This image contains the Android SDK, NDK, and all system dependencies
# needed to cross-compile SuperTuxKart for Android (aarch64/armv7/x86_64/x86).
#
# The NDK toolchain and Android build-tools (AAPT2) from sdkmanager are
# x86_64 Linux binaries only, so we must run the container as amd64
# (QEMU-emulated on Apple Silicon).
#
# STK source code and assets are NOT baked in -- they are mounted at
# runtime via docker volumes. See build.sh for usage.

FROM --platform=linux/amd64 ubuntu:22.04

ENV DEBIAN_FRONTEND=noninteractive

# -- System packages ----------------------------------------------------------
RUN apt-get update && apt-get install -y --no-install-recommends \
    autoconf \
    automake \
    make \
    cmake \
    python3 \
    git \
    openjdk-17-jdk-headless \
    imagemagick \
    vorbis-tools \
    pngquant \
    optipng \
    advancecomp \
    libjpeg-progs \
    xz-utils \
    wget \
    unzip \
    bsdmainutils \
    meson \
    pkg-config \
    ccache \
    python3-mako \
    flex \
    bison \
    libelf-dev \
    glslang-tools \
    ca-certificates \
    rsync \
    && rm -rf /var/lib/apt/lists/*

# -- Android SDK --------------------------------------------------------------
ENV ANDROID_HOME=/opt/android-sdk
ENV SDK_PATH=$ANDROID_HOME
ENV PATH="${ANDROID_HOME}/cmdline-tools/latest/bin:${ANDROID_HOME}/platform-tools:${PATH}"

RUN mkdir -p ${ANDROID_HOME}/cmdline-tools \
    && cd /tmp \
    && wget -q https://dl.google.com/android/repository/commandlinetools-linux-11076708_latest.zip \
    && unzip -q commandlinetools-linux-11076708_latest.zip \
    && mv cmdline-tools ${ANDROID_HOME}/cmdline-tools/latest \
    && rm commandlinetools-linux-11076708_latest.zip

# Accept licenses and install SDK components
# STK 1.5's make.sh sets STK_TARGET_ANDROID_SDK=35 which overrides compile_sdk_version,
# so we need platform 35. Build-tools 35.0.0 keeps COMPILE_SDK_VERSION consistent.
RUN yes | sdkmanager --licenses > /dev/null 2>&1 \
    && sdkmanager \
        "platforms;android-35" \
        "build-tools;35.0.0" \
        "platform-tools"

# -- Android NDK 28 -----------------------------------------------------------
# STK 1.5 make_deps.sh is "Tested with NDK 28.1.13356709"
RUN sdkmanager "ndk;28.1.13356709"

# -- STK Android dependencies (pre-compiled sources) --------------------------
# Downloaded once, cached in this layer
# "preview" includes shaderc which STK 1.5 requires; the 1.4 archive does not
RUN mkdir -p /opt/stk-deps \
    && cd /opt/stk-deps \
    && wget -q https://github.com/supertuxkart/dependencies/releases/download/preview/dependencies-android-src.tar.xz \
    && echo "Dependencies archive downloaded"

# -- libadrenotools (with linkernsbypass submodule) ----------------------------
# The tar.xz is built with `submodules: true` (not recursive), so the nested
# linkernsbypass submodule is missing. Clone it separately with its submodule.
# SDL2 links against libadrenotools+linkernsbypass on arm64-v8a regardless of GPU.
RUN cd /opt/stk-deps \
    && git clone --depth=1 https://github.com/bylaws/libadrenotools.git \
    && cd libadrenotools \
    && git submodule update --init --recursive \
    && echo "libadrenotools cloned with submodules"

# -- Build environment ---------------------------------------------------------
# STK's make_deps.sh appends STK_NDK_VERSION to NDK_PATH,
# so NDK_PATH must be the parent dir (not the full versioned path).
ENV NDK_PATH=${ANDROID_HOME}/ndk
ENV STK_NDK_VERSION=28.1.13356709
# COMPILE_ARCH is set at runtime via docker run -e (default: aarch64)
ENV COMPILE_ARCH=aarch64
ENV BUILD_TYPE=debug

COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

ENTRYPOINT ["/entrypoint.sh"]
