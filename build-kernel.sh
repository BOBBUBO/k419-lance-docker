#!/usr/bin/env bash
#
# In-container kernel build for the Xiaomi Redmi 9 (lancelot / MT6768).
#
# This is the Docker equivalent of the "lancelot" job in
# k419_build_action/.github/workflows/build-kernel.yml, using the branch
# and toolchain from config-xxksu.env:
#
#   - kernel:    MrShockWAVEog/shockwave_kernel_xiaomi_mt6768, branch 17.0
#   - config:    vendor/mt6768_defconfig + vendor/lancelot.config
#   - compiler:  AOSP clang r639965 (installed in the image)
#   - output:    arch/arm64/boot/Image.gz-dtb
#   - package:   AnyKernel3 (shockwave branch), flashable zip
#
set -euo pipefail

log() { printf '\n==> %s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------------------
# Configuration (override with -e VAR=value)
# ---------------------------------------------------------------------------
: "${DEVICE:=lancelot}"
: "${ARCH:=arm64}"
: "${KERNEL_REPO:=https://github.com/MrShockWAVEog/shockwave_kernel_xiaomi_mt6768}"
: "${KERNEL_BRANCH:=17.0}"
: "${KERNEL_DIR:=/kernel}"
: "${OUT_DIR:=/out}"
: "${JOBS:=$(nproc)}"

: "${USE_CCACHE:=0}"
: "${CLEAN_BUILD:=0}"
: "${CONFIG_ONLY:=0}"
: "${COPY_VMLINUX:=0}"

# Localversion / artifact naming overrides
: "${LOCALVERSION_OVERRIDE:=}"
: "${ANYKERNEL_NAME:=}"
: "${ENABLE_KERNELSU:=1}"
: "${KSU_SETUP_SOURCE:=https://raw.githubusercontent.com/MrShockWAVEog/KernelSU/shockwave/kernel/setup.sh}"
: "${KSU_SETUP_TAG:=shockwave}"
: "${KSU_REQUIRED:=1}"

: "${DROIDSPACES_SUPPORT:=0}"
: "${DROIDSPACES_STRICT:=1}"
: "${DROIDSPACES_FRAGMENT:=/usr/local/share/kernel-configs/droidspaces.config}"

: "${MAKE_ANY_KERNEL:=1}"
: "${ANYKERNEL_REPO:=https://github.com/MrShockWAVEog/AnyKernel3.git}"
: "${ANYKERNEL_BRANCH:=shockwave}"

# Matches EXTRA_CMDS in config-xxksu.env.
: "${EXTRA_CMDS:=LLVM=1 LLVM_IAS=1 CROSS_COMPILE=aarch64-linux-gnu- CROSS_COMPILE_ARM32=arm-linux-gnueabi- CROSS_COMPILE_COMPAT=arm-linux-gnueabi- CONFIG_NO_ERROR_ON_MISMATCH=y TARGET_BUILD_VARIANT=user}"

BASE_CONFIG_REL="arch/${ARCH}/configs/vendor/mt6768_defconfig"
DEVICE_CONFIG_REL="arch/${ARCH}/configs/vendor/${DEVICE}.config"

export KBUILD_BUILD_HOST="${KBUILD_BUILD_HOST:-docker}"
export KBUILD_BUILD_USER="${KBUILD_BUILD_USER:-builder}"
export LC_ALL=C.UTF-8

command -v clang >/dev/null 2>&1 || die "clang not found in PATH"
log "Toolchain: $(clang --version | head -n1)"

# ---------------------------------------------------------------------------
# Kernel source
# ---------------------------------------------------------------------------
if [ ! -f "$KERNEL_DIR/Makefile" ]; then
    if [ -d "$KERNEL_DIR/.git" ]; then
        die "$KERNEL_DIR looks like a git repo but has no Makefile"
    fi
    if [ -n "$(ls -A "$KERNEL_DIR" 2>/dev/null || true)" ]; then
        die "$KERNEL_DIR is not empty and is not a kernel tree"
    fi

    log "Cloning ${KERNEL_REPO} (${KERNEL_BRANCH})"
    git clone --depth=1 --branch "$KERNEL_BRANCH" "$KERNEL_REPO" "$KERNEL_DIR"
else
    log "Using existing kernel tree: $KERNEL_DIR"
fi

[ -f "$KERNEL_DIR/$BASE_CONFIG_REL" ] \
    || die "missing base config: $KERNEL_DIR/$BASE_CONFIG_REL"
[ -f "$KERNEL_DIR/$DEVICE_CONFIG_REL" ] \
    || die "missing device config: $KERNEL_DIR/$DEVICE_CONFIG_REL"

if git -C "$KERNEL_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    log "Kernel commit: $(git -C "$KERNEL_DIR" rev-parse --short HEAD) ($(git -C "$KERNEL_DIR" rev-parse --abbrev-ref HEAD))"
fi

# ---------------------------------------------------------------------------
# Output directory
# ---------------------------------------------------------------------------
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
ARTIFACT_DIR="$OUT_DIR/artifacts"
mkdir -p "$ARTIFACT_DIR"

if [ "$CLEAN_BUILD" = "1" ]; then
    log "Cleaning $OUT_DIR"
    find "$OUT_DIR" -mindepth 1 -maxdepth 1 ! -name artifacts -exec rm -rf {} +
fi

# ---------------------------------------------------------------------------
# Toolchain / make flags
# ---------------------------------------------------------------------------
MAKE_ARGS=(
    "ARCH=$ARCH"
    "O=$OUT_DIR"
    CC=clang
)
# shellcheck disable=SC2206  # intentional word splitting of EXTRA_CMDS
MAKE_ARGS+=(${EXTRA_CMDS})

if [ "$USE_CCACHE" = "1" ]; then
    export CCACHE_DIR="${CCACHE_DIR:-/ccache}"
    export CCACHE_COMPILERCHECK='%compiler% -dumpmachine; %compiler% -dumpversion'
    export CCACHE_NOHASHDIR=true
    export CCACHE_HARDLINK=true
    mkdir -p "$CCACHE_DIR"
    log "ccache enabled: $(ccache --version | head -n1), dir $CCACHE_DIR"
    MAKE_ARGS[2]="CC=ccache clang"
fi

# ---------------------------------------------------------------------------
# KernelSU setup (same as the workflow's "Setup KernelSU" step)
#
# The kernel tree ships the KSU hooks and SUSFS, but the KernelSU driver is
# added by its setup script as drivers/kernelsu -> KernelSU/kernel. Without
# this step CONFIG_KSU has no Kconfig entry and gets dropped by olddefconfig.
# ---------------------------------------------------------------------------
if [ "$ENABLE_KERNELSU" = "1" ]; then
    log "Setting up KernelSU (${KSU_SETUP_TAG})"
    cd "$KERNEL_DIR"
    curl -LSsf "$KSU_SETUP_SOURCE" | bash -s "$KSU_SETUP_TAG"
    [ -e "$KERNEL_DIR/drivers/kernelsu" ] \
        || die "KernelSU setup did not create drivers/kernelsu"
    if [ -d "$KERNEL_DIR/KernelSU/.git" ]; then
        log "KernelSU revision: $(git -C "$KERNEL_DIR/KernelSU" rev-list --count HEAD)"
    fi
else
    warn "KernelSU setup disabled (ENABLE_KERNELSU=0)"
fi

# ---------------------------------------------------------------------------
# Configure (same merge used by the GH workflow)
# ---------------------------------------------------------------------------
CONFIG_FRAGMENTS=("$BASE_CONFIG_REL" "$DEVICE_CONFIG_REL")

if [ "$DROIDSPACES_SUPPORT" = "1" ]; then
    [ -f "$DROIDSPACES_FRAGMENT" ] \
        || die "Droidspaces config fragment not found: $DROIDSPACES_FRAGMENT"
    CONFIG_FRAGMENTS+=("$DROIDSPACES_FRAGMENT")
    log "Droidspaces support: merging $(basename "$DROIDSPACES_FRAGMENT")"
fi

log "Merging configs: ${CONFIG_FRAGMENTS[*]}"
cd "$KERNEL_DIR"
./scripts/kconfig/merge_config.sh -m -O "$OUT_DIR" "${CONFIG_FRAGMENTS[@]}"

log "Resolving config with clang (olddefconfig)"
make "${MAKE_ARGS[@]}" olddefconfig

CONFIG_FILE="$OUT_DIR/.config"
[ -f "$CONFIG_FILE" ] || die "olddefconfig did not produce $CONFIG_FILE"

if [ "$KSU_REQUIRED" = "1" ] && [ "$ENABLE_KERNELSU" = "1" ]; then
    grep -qx 'CONFIG_KSU=y' "$CONFIG_FILE" \
        || die "CONFIG_KSU=y is missing from the resolved config (set KSU_REQUIRED=0 to ignore)"
    log "KernelSU: CONFIG_KSU=y"
fi

if [ "$DROIDSPACES_SUPPORT" = "1" ]; then
    DROIDSPACES_REQUIRED=(
        CONFIG_SYSCTL
        CONFIG_SYSVIPC
        CONFIG_POSIX_MQUEUE
        CONFIG_NAMESPACES
        CONFIG_PID_NS
        CONFIG_UTS_NS
        CONFIG_IPC_NS
        CONFIG_SECCOMP
        CONFIG_SECCOMP_FILTER
        CONFIG_CGROUPS
        CONFIG_CGROUP_DEVICE
        CONFIG_CGROUP_SCHED
        CONFIG_FAIR_GROUP_SCHED
        CONFIG_CGROUP_FREEZER
        CONFIG_CGROUP_NET_PRIO
        CONFIG_MEMCG
        CONFIG_CFS_BANDWIDTH
        CONFIG_CGROUP_PIDS
        CONFIG_CPUSETS
        CONFIG_CGROUP_CPUACCT
        CONFIG_DEVTMPFS
        CONFIG_OVERLAY_FS
        CONFIG_TMPFS_POSIX_ACL
        CONFIG_TMPFS_XATTR
        CONFIG_FW_LOADER
        CONFIG_FW_LOADER_USER_HELPER
        CONFIG_NET_NS
        CONFIG_VETH
        CONFIG_BRIDGE
        CONFIG_NETFILTER
        CONFIG_BRIDGE_NETFILTER
        CONFIG_NETFILTER_ADVANCED
        CONFIG_NF_CONNTRACK
        CONFIG_IP_NF_IPTABLES
        CONFIG_IP_NF_FILTER
        CONFIG_NF_NAT
        CONFIG_NF_TABLES
        CONFIG_IP_NF_TARGET_MASQUERADE
        CONFIG_NETFILTER_XT_TARGET_TCPMSS
        CONFIG_NETFILTER_XT_MATCH_ADDRTYPE
        CONFIG_NF_NAT_REDIRECT
        CONFIG_IP_ADVANCED_ROUTER
        CONFIG_IP_MULTIPLE_TABLES
        CONFIG_IPV6
        CONFIG_IPV6_MULTIPLE_TABLES
        CONFIG_IP6_NF_IPTABLES
        CONFIG_IP6_NF_FILTER
        CONFIG_IP6_NF_MANGLE
        CONFIG_IP6_NF_NAT
        CONFIG_IP6_NF_TARGET_MASQUERADE
        CONFIG_MACVLAN
        CONFIG_USER_NS
        CONFIG_BLK_DEV_LOOP
        CONFIG_EXT4_FS
        CONFIG_FUSE_FS
        CONFIG_TUN
    )

    DS_MISSING=()
    for opt in "${DROIDSPACES_REQUIRED[@]}"; do
        grep -qx "${opt}=y" "$CONFIG_FILE" || DS_MISSING+=("$opt")
    done

    if [ "${#DS_MISSING[@]}" -gt 0 ]; then
        if [ "$DROIDSPACES_STRICT" = "1" ]; then
            die "Droidspaces required options missing from .config: ${DS_MISSING[*]} (set DROIDSPACES_STRICT=0 to continue)"
        fi
        warn "Droidspaces required options missing: ${DS_MISSING[*]}"
    else
        log "Droidspaces: ${#DROIDSPACES_REQUIRED[@]} required options enabled"
    fi

    for opt in CONFIG_MEMCG_SWAP CONFIG_MEMCG_SWAP_ENABLED; do
        grep -qx "${opt}=y" "$CONFIG_FILE" || warn "Droidspaces recommended option not set: ${opt}"
    done
fi

if [ "$CONFIG_ONLY" = "1" ]; then
    log "CONFIG_ONLY=1: configuration resolved, skipping build"
    exit 0
fi

# ---------------------------------------------------------------------------
# Build
# ---------------------------------------------------------------------------
log "Building Image.gz-dtb with $JOBS jobs"
make -j"$JOBS" "${MAKE_ARGS[@]}" Image.gz-dtb

IMAGE="$OUT_DIR/arch/$ARCH/boot/Image.gz-dtb"
[ -f "$IMAGE" ] || die "build finished but $IMAGE is missing"

# ---------------------------------------------------------------------------
# Collect artifacts
# ---------------------------------------------------------------------------
LOCALVERSION="$(sed -n 's/^CONFIG_LOCALVERSION="\(.*\)"$/\1/p' "$CONFIG_FILE" | head -n1)"
LOCALVERSION="${LOCALVERSION#-}"
[ -n "$LOCALVERSION" ] || LOCALVERSION="CustomKernel"
# Allow overriding the localversion text (the part after "4.19.xxx-" in
# uname -r), e.g. LOCALVERSION=MyBuild.
: "${LOCALVERSION_OVERRIDE:=}"
[ -n "$LOCALVERSION_OVERRIDE" ] && LOCALVERSION="$LOCALVERSION_OVERRIDE"
LOCALVERSION="$(printf '%s' "$LOCALVERSION" | tr -cs 'A-Za-z0-9._-' '-')"

TAG="${LOCALVERSION}-${DEVICE}-$(date +%Y%m%d-%H%M)"
log "Artifacts: $TAG"

cp -f "$IMAGE" "$ARTIFACT_DIR/Image.gz-dtb-$TAG"
for extra in "System.map" ".config"; do
    if [ -f "$OUT_DIR/$extra" ]; then
        case "$extra" in
            .config) cp -f "$OUT_DIR/$extra" "$ARTIFACT_DIR/config-$TAG" ;;
            *)       cp -f "$OUT_DIR/$extra" "$ARTIFACT_DIR/${extra}-$TAG" ;;
        esac
    fi
done
if [ "$COPY_VMLINUX" = "1" ] && [ -f "$OUT_DIR/vmlinux" ]; then
    cp -f "$OUT_DIR/vmlinux" "$ARTIFACT_DIR/vmlinux-$TAG"
fi

DTBO="$OUT_DIR/arch/$ARCH/boot/dtbo.img"
if [ -f "$DTBO" ]; then
    cp -f "$DTBO" "$ARTIFACT_DIR/dtbo-$TAG.img"
fi

# ---------------------------------------------------------------------------
# AnyKernel3 flashable zip
# ---------------------------------------------------------------------------
if [ "$MAKE_ANY_KERNEL" = "1" ]; then
    log "Packaging AnyKernel3 zip (${ANYKERNEL_REPO}, ${ANYKERNEL_BRANCH})"
    AK_WORK="$(mktemp -d)"
    cleanup_ak() { rm -rf "$AK_WORK"; }
    trap cleanup_ak EXIT

    git clone --depth=1 --branch "$ANYKERNEL_BRANCH" "$ANYKERNEL_REPO" "$AK_WORK/AnyKernel3"
    cp -f "$IMAGE" "$AK_WORK/AnyKernel3/"
    if [ -f "$DTBO" ]; then
        cp -f "$DTBO" "$AK_WORK/AnyKernel3/"
    fi
    rm -rf "$AK_WORK/AnyKernel3/.git" "$AK_WORK/AnyKernel3/.gitignore" \
           "$AK_WORK/AnyKernel3/README.md"

    ANYKERNEL_ZIP_NAME="${ANYKERNEL_NAME:-AnyKernel3-$TAG.zip}"
    (cd "$AK_WORK/AnyKernel3" && zip -r9 -q "$ARTIFACT_DIR/$ANYKERNEL_ZIP_NAME" .)

    cleanup_ak
    trap - EXIT
fi

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
(
    cd "$ARTIFACT_DIR"
    rm -f SHA256SUMS
    sha256sum ./* > SHA256SUMS
)

log "Done. Files in $ARTIFACT_DIR:"
ls -lh "$ARTIFACT_DIR"
