#
# Reproduces the kernel build environment from k419_build_action's
# .github/workflows/build-kernel.yml, pinned to the toolchain used by
# config-xxksu.env (AOSP clang r639965).
#
# Build context: this directory.
#
FROM ubuntu:24.04

ARG DEBIAN_FRONTEND=noninteractive
ARG CLANG_URL="https://github.com/MrShockWAVEog/Google-Clang-Mirror/releases/download/clang-r639965-aosp/clang.tar.gz"

ENV LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    PATH=/opt/clang/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# Package list mirrors the "Setup kernel build environment" step of the GH
# action (Ubuntu 24.04 runner), plus a few small tools used by this wrapper.
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
        bc \
        bison \
        build-essential \
        ca-certificates \
        ccache \
        cpio \
        curl \
        file \
        flex \
        g++ \
        g++-multilib \
        gcc \
        gcc-multilib \
        git \
        git-lfs \
        gnupg \
        gperf \
        imagemagick \
        lib32ncurses-dev \
        lib32readline-dev \
        lib32z1-dev \
        libelf-dev \
        libncurses-dev \
        libsdl1.2-dev \
        libssl-dev \
        libtinfo6 \
        libwxgtk3.2-dev \
        libxml2-utils \
        lz4 \
        lzop \
        pngcrush \
        python3 \
        rsync \
        schedtool \
        squashfs-tools \
        unzip \
        wget \
        xsltproc \
        xz-utils \
        zip \
        zlib1g-dev \
        zstd \
 && rm -rf /var/lib/apt/lists/*

# AOSP clang prebuilt used by config-xxksu.env. The tarball is self-contained
# (bin/, lib/, lib64/, ...) and extracts directly into /opt/clang.
RUN mkdir -p /opt/clang \
 && curl -fL --retry 5 --retry-delay 3 --connect-timeout 30 \
        -o /tmp/clang.tar.gz "${CLANG_URL}" \
 && tar -C /opt/clang -xzf /tmp/clang.tar.gz \
 && rm -f /tmp/clang.tar.gz \
 && test -x /opt/clang/bin/clang \
 && clang --version

COPY configs/ /usr/local/share/kernel-configs/
COPY build-kernel.sh /usr/local/bin/build-kernel.sh
RUN chmod 0755 /usr/local/bin/build-kernel.sh \
 && mkdir -p /kernel /out /ccache

WORKDIR /kernel

ENTRYPOINT ["/usr/local/bin/build-kernel.sh"]
