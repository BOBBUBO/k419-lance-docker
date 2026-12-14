#!/usr/bin/env bash
#
# Build the lancelot (Redmi 9 / MT6768) kernel in Docker.
#
# Usage:
#   ./docker/run.sh                 # build image (if needed) + compile
#   SKIP_IMAGE_BUILD=1 ./docker/run.sh
#   KERNEL_SRC=/path/to/kernel ./docker/run.sh
#   MAKE_ANY_KERNEL=0 ./docker/run.sh
#
set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
DOCKER_DIR="$ROOT_DIR/docker"

: "${IMAGE:=local/lancelot-kernel-builder:17.0}"
: "${KERNEL_SRC:=$ROOT_DIR/kernel_xiaomi_mt6768}"
: "${OUT_DIR:=$DOCKER_DIR/out}"
: "${CACHE_DIR:=$DOCKER_DIR/.cache}"
: "${KERNEL_REPO:=https://github.com/MrShockWAVEog/shockwave_kernel_xiaomi_mt6768}"
: "${KERNEL_BRANCH:=17.0}"
: "${DEVICE:=lancelot}"
: "${JOBS:=$(nproc)}"
: "${USE_CCACHE:=0}"
: "${MAKE_ANY_KERNEL:=1}"
: "${ENABLE_KERNELSU:=1}"
: "${KSU_REQUIRED:=1}"
: "${DROIDSPACES_SUPPORT:=0}"
: "${DROIDSPACES_STRICT:=1}"
: "${CLEAN_BUILD:=0}"
: "${CONFIG_ONLY:=0}"
: "${COPY_VMLINUX:=0}"
: "${SKIP_IMAGE_BUILD:=0}"
: "${CONTAINER_ENGINE:=auto}"
: "${ANYKERNEL_NAME:=}"
: "${ANYKERNEL_SRC:=}"
: "${TELEGRAM_UPLOAD:=0}"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
log() { printf '\n==> %s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }

# ---------------------------------------------------------------------------
# Container engine (Docker preferred, Podman fallback)
# ---------------------------------------------------------------------------
if [ "$CONTAINER_ENGINE" != "auto" ]; then
    case "$CONTAINER_ENGINE" in
        docker|podman)
            command -v "$CONTAINER_ENGINE" >/dev/null 2>&1 \
                || die "requested engine not installed: $CONTAINER_ENGINE"
            "$CONTAINER_ENGINE" info >/dev/null 2>&1 \
                || die "requested engine is not usable: $CONTAINER_ENGINE"
            ENGINE="$CONTAINER_ENGINE"
            ;;
        *)
            die "CONTAINER_ENGINE must be docker, podman or auto"
            ;;
    esac
elif command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
    ENGINE=docker
elif command -v podman >/dev/null 2>&1 && podman info >/dev/null 2>&1; then
    ENGINE=podman
else
    die "no usable Docker/Podman daemon found (docker group membership? podman socket?)"
fi
log "Container engine: $ENGINE"

# ---------------------------------------------------------------------------
# Kernel source (local checkout, or a cached clone)
# ---------------------------------------------------------------------------
if [ ! -f "$KERNEL_SRC/Makefile" ]; then
    KERNEL_SRC="$CACHE_DIR/kernel-$KERNEL_BRANCH"
    if [ ! -d "$KERNEL_SRC/.git" ]; then
        log "Local kernel tree not found, cloning $KERNEL_REPO ($KERNEL_BRANCH)"
        mkdir -p "$CACHE_DIR"
        rm -rf "$KERNEL_SRC"
        git clone --depth=1 --branch "$KERNEL_BRANCH" "$KERNEL_REPO" "$KERNEL_SRC"
    fi
fi
KERNEL_SRC="$(cd "$KERNEL_SRC" && pwd)"
[ -f "$KERNEL_SRC/Makefile" ] || die "no kernel source at $KERNEL_SRC"

mkdir -p "$OUT_DIR" "$CACHE_DIR/ccache"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"

# ---------------------------------------------------------------------------
# Build the image
# ---------------------------------------------------------------------------
if [ "$SKIP_IMAGE_BUILD" != "1" ]; then
    build_args=()
    if [ -n "${CLANG_URL:-}" ]; then
        build_args+=(--build-arg "CLANG_URL=$CLANG_URL")
    fi
    log "Building image $IMAGE"
    "$ENGINE" build -f "$DOCKER_DIR/Dockerfile" -t "$IMAGE" "${build_args[@]}" "$DOCKER_DIR"
fi

# ---------------------------------------------------------------------------
# Run
# ---------------------------------------------------------------------------
run_args=(--rm)
if [ -t 0 ] && [ -t 1 ]; then
    run_args+=(-i -t)
fi

# Keep generated files owned by the invoking user.
if [ "$ENGINE" = "docker" ]; then
    run_args+=(--user "$(id -u):$(id -g)")
else
    run_args+=(--userns=keep-id)
fi

# Avoid relabelling the whole kernel tree on SELinux hosts.
if command -v getenforce >/dev/null 2>&1 && [ "$(getenforce)" = "Enforcing" ]; then
    run_args+=(--security-opt label=disable)
fi

run_args+=(
    -e "HOME=/tmp"
    -e "DEVICE=$DEVICE"
    -e "KERNEL_REPO=$KERNEL_REPO"
    -e "KERNEL_BRANCH=$KERNEL_BRANCH"
    -e "JOBS=$JOBS"
    -e "USE_CCACHE=$USE_CCACHE"
    -e "MAKE_ANY_KERNEL=$MAKE_ANY_KERNEL"
    -e "ENABLE_KERNELSU=$ENABLE_KERNELSU"
    -e "KSU_REQUIRED=$KSU_REQUIRED"
    -e "DROIDSPACES_SUPPORT=$DROIDSPACES_SUPPORT"
    -e "DROIDSPACES_STRICT=$DROIDSPACES_STRICT"
    -e "CLEAN_BUILD=$CLEAN_BUILD"
    -e "CONFIG_ONLY=$CONFIG_ONLY"
    -e "COPY_VMLINUX=$COPY_VMLINUX"
    -e "ANYKERNEL_NAME=$ANYKERNEL_NAME"
    -e "ANYKERNEL_SRC=$ANYKERNEL_SRC"
    -v "$KERNEL_SRC:/kernel"
    -v "$OUT_DIR:/out"
    -v "$CACHE_DIR/ccache:/ccache"
)
if [ -n "${EXTRA_CMDS:-}" ]; then
    run_args+=(-e "EXTRA_CMDS=$EXTRA_CMDS")
fi
if [ -n "${KSU_SETUP_SOURCE:-}" ]; then
    run_args+=(-e "KSU_SETUP_SOURCE=$KSU_SETUP_SOURCE")
fi
if [ -n "${KSU_SETUP_TAG:-}" ]; then
    run_args+=(-e "KSU_SETUP_TAG=$KSU_SETUP_TAG")
fi
if [ -n "${DROIDSPACES_FRAGMENT:-}" ]; then
    [ -f "$DROIDSPACES_FRAGMENT" ] || die "Droidspaces fragment not found: $DROIDSPACES_FRAGMENT"
    DROIDSPACES_FRAGMENT="$(realpath "$DROIDSPACES_FRAGMENT")"
    run_args+=(
        -v "$DROIDSPACES_FRAGMENT:/droidspaces.config:ro"
        -e "DROIDSPACES_FRAGMENT=/droidspaces.config"
    )
fi
if [ -n "${ANYKERNEL_SRC:-}" ]; then
    [ -d "$ANYKERNEL_SRC" ] || die "AnyKernel3 source not found: $ANYKERNEL_SRC"
    ANYKERNEL_SRC="$(realpath "$ANYKERNEL_SRC")"
    run_args+=(
        -v "$ANYKERNEL_SRC:/anykernel3-src:ro"
        -e "ANYKERNEL_SRC=/anykernel3-src"
    )
fi

log "Kernel source: $KERNEL_SRC"
log "Output:        $OUT_DIR"

set +e
"$ENGINE" run "${run_args[@]}" "$IMAGE"
EXIT_CODE=$?
set -e

# ---------------------------------------------------------------------------
# Telegram upload (host side: uses ./docker/.env and ./docker/.venv)
# ---------------------------------------------------------------------------
if [ "$TELEGRAM_UPLOAD" = "1" ]; then
    if [ -d "$OUT_DIR/artifacts" ] && [ -f "$OUT_DIR/artifacts/SHA256SUMS" ]; then
        log "Uploading artifacts to Telegram"
        if [ -x "$DOCKER_DIR/.venv/bin/python" ] \
           && [ -f "$DOCKER_DIR/upload_telegram.py" ]; then
            "$DOCKER_DIR/.venv/bin/python" "$DOCKER_DIR/upload_telegram.py" \
                --env "$DOCKER_DIR/.env" \
                --artifacts "$OUT_DIR/artifacts" \
                || warn "Telegram upload failed"
        else
            warn "Telegram upload requested but .venv/upload_telegram.py is missing"
        fi
    else
        warn "Telegram upload requested but no artifacts found in $OUT_DIR/artifacts"
    fi
fi

exit "$EXIT_CODE"
