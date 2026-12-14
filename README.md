# lancelot kernel Docker build

Builds the Xiaomi Redmi 9 (`lancelot`, MediaTek MT6768) kernel from
[`shockwave_kernel_xiaomi_mt6768`](https://github.com/MrShockWAVEog/shockwave_kernel_xiaomi_mt6768)
inside Docker.

The setup is a direct adaptation of the `lancelot` job in
[`k419_build_action/.github/workflows/build-kernel.yml`](../k419_build_action/.github/workflows/build-kernel.yml)
and uses the values from
[`config-xxksu.env`](../k419_build_action/config-xxksu.env):

| Workflow step | Docker equivalent |
|---|---|
| Ubuntu runner + build packages | `docker/Dockerfile` |
| Download Clang r639965 | `CLANG_URL` build arg in `docker/Dockerfile` |
| Clone branch `17.0` | `KERNEL_BRANCH` in `docker/run.sh` |
| Setup KernelSU (`setup.sh`, tag `shockwave`) | `docker/build-kernel.sh` |
| `merge_config.sh mt6768_defconfig lancelot.config` | `docker/build-kernel.sh` |
| Optional Droidspaces config fragment | `docker/configs/droidspaces.config` |
| `make ... olddefconfig` / `make ...` | `docker/build-kernel.sh` |
| Check `Image.gz-dtb` | `docker/build-kernel.sh` |
| Package AnyKernel3 (`shockwave`) | `docker/build-kernel.sh` |

The kernel tree ships the KernelSU hooks and SUSFS, but the KernelSU driver
itself must still be installed with the workflow's `setup.sh` step (it becomes
`drivers/kernelsu`). `docker/build-kernel.sh` runs that step and then verifies
`CONFIG_KSU=y` after `olddefconfig`.

## Requirements

- Linux with Docker (or rootless Podman) and ~20 GB free disk space.
- 8 GB RAM recommended; LTO linking is memory-hungry. Add swap if needed.
- Network access for the first image build (Clang is ~1.2 GB) and for the
  KernelSU/AnyKernel3 clones.

## Usage

```sh
./docker/run.sh
```

The first run builds the image, then compiles the kernel. Later runs reuse the
image. Results land in `docker/out/artifacts/`:

```text
Image.gz-dtb-ShockWAVE-lancelot-YYYYMMDD-HHMM
AnyKernel3-ShockWAVE-lancelot-YYYYMMDD-HHMM.zip
System.map-...
config-...
SHA256SUMS
*.zip
```

The `AnyKernel3-*.zip` (or whatever your zip is called) is the flashable package (flash from a custom recovery
or a kernel manager).

## Droidspaces support

Set `DROIDSPACES_SUPPORT=1` to merge the required Droidspaces kernel options
for this non-GKI 4.19 kernel:

```sh
DROIDSPACES_SUPPORT=1 ./docker/run.sh
```

The fragment is [`docker/configs/droidspaces.config`](configs/droidspaces.config).
It is based on the required non-GKI option list from
[Droidspaces Kernel Configuration](https://github.com/ravindu644/Droidspaces-OSS/blob/main/Documentation/Kernel-Configuration.md),
translated for 4.19 where symbol names differ (for example
`NF_CT_NETLINK` instead of `NF_CONNTRACK_NETLINK`). It also enables loop,
ext4, FUSE and TUN, and `CONFIG_MEMCG_SWAP_ENABLED=y` so swap accounting
does not need a boot argument.

After `olddefconfig`, the build verifies that all of the required options are
actually present as `=y`. Any missing option fails the build; set
`DROIDSPACES_STRICT=0` to downgrade that to a warning.

As requested, the two patches from the guide are **not** applied. The optional
UFW / Fail2Ban option block is also not included.

To use a custom fragment:

```sh
DROIDSPACES_SUPPORT=1 DROIDSPACES_FRAGMENT=/path/to/fragment.config ./docker/run.sh
```

## Telegram upload

Set `TELEGRAM_UPLOAD=1` to send the flashable zip, kernel image and checksums
to a Telegram chat after a successful build. Credentials live in
`docker/.env` and the upload runs on the host using `docker/.venv`.

1. Create a bot with [@BotFather](https://t.me/botfather) and copy the API
   token.
2. Find your numeric chat id (e.g. message @userinfobot, or call
   `https://api.telegram.org/bot<TOKEN>/getUpdates` after sending the bot a
   message).
3. Fill in `docker/.env`:

   ```
   TELEGRAM_ENABLED=1
   TELEGRAM_BOT_TOKEN=123456789:ABCdefGHIjklMNOpqrsTUVwxyz
   TELEGRAM_CHAT_ID=123456789
   TELEGRAM_CAPTION_PREFIX=Droidspaces Kernel Build
   ```
4. Build with upload:

   ```sh
   TELEGRAM_UPLOAD=1 ./docker/run.sh
   ```

The zip and `Image.gz-dtb` are sent as separate documents, followed by
`SHA256SUMS`, `config` and `System.map`. `vmlinux` is skipped because it
exceeds Telegram's 50 MB document limit. `TELEGRAM_CAPTION_PREFIX` is added to
each file caption.

## Common options

All options are environment variables passed to `docker/run.sh`:

| Variable | Default | Description |
|---|---|---|
| `KERNEL_SRC` | `../kernel_xiaomi_mt6768` | Local kernel checkout. If missing, a shallow clone of `KERNEL_REPO` is cached in `docker/.cache/`. |
| `KERNEL_REPO` | `MrShockWAVEog/shockwave_kernel_xiaomi_mt6768` | Kernel repository used when cloning. |
| `KERNEL_BRANCH` | `17.0` | Kernel branch (the branch `config-xxksu.env` builds). |
| `DEVICE` | `lancelot` | Device fragment (`merlin` and `selene` exist too, but this setup targets the Redmi 9). |
| `JOBS` | `nproc` | Parallel make jobs. |
| `OUT_DIR` | `docker/out` | Host output/build directory. |
| `USE_CCACHE` | `0` | Set to `1` to use ccache (persisted in `docker/.cache/ccache`). |
| `MAKE_ANY_KERNEL` | `1` | Set to `0` to skip the AnyKernel3 zip. |
| `ENABLE_KERNELSU` | `1` | Run the KernelSU `setup.sh` step from the workflow before configuring. |
| `KSU_SETUP_SOURCE` | KernelSU `shockwave` setup.sh | KernelSU setup script URL. |
| `KSU_SETUP_TAG` | `shockwave` | Branch/tag passed to `setup.sh`. |
| `KSU_REQUIRED` | `1` | Fail if the resolved config does not contain `CONFIG_KSU=y`. |
| `DROIDSPACES_SUPPORT` | `0` | Set to `1` to merge the Droidspaces required kernel options. |
| `DROIDSPACES_STRICT` | `1` | Fail if a required Droidspaces option is missing from the resolved config. |
| `DROIDSPACES_FRAGMENT` | image's `configs/droidspaces.config` | Override the Droidspaces config fragment (host path). |
| `CLEAN_BUILD` | `0` | Set to `1` to remove the existing out directory before building. |
| `CONFIG_ONLY` | `0` | Set to `1` to stop after `olddefconfig`/KSU validation (useful for testing). |
| `COPY_VMLINUX` | `0` | Set to `1` to also copy the (large) `vmlinux` into the artifacts folder. |
| `SKIP_IMAGE_BUILD` | `0` | Set to `1` to reuse an existing image. |
| `CONTAINER_ENGINE` | `auto` | `docker`, `podman`, or `auto` to prefer Docker and fall back to Podman. |
| `LOCALVERSION_OVERRIDE` | from `.config` | Override the localversion text (the part after `4.19.xxx-` in `uname -r`). E.g. `LOCALVERSION_OVERRIDE=MyBuild`. |
| `ANYKERNEL_NAME` | `AnyKernel3-$TAG.zip` | Override the AnyKernel3 zip filename. E.g. `ANYKERNEL_NAME=Redmi9-Kernel.zip`. |
| `ANYKERNEL_SRC` | (unset) | Path to a local AnyKernel3 checkout. If set, this directory is used instead of cloning from `ANYKERNEL_REPO`. |
| `TELEGRAM_UPLOAD` | `0` | Set to `1` to upload the zip + image to Telegram after the build (uses `docker/.env` and `docker/.venv`). |
| `EXTRA_CMDS` | workflow value | Override the Kbuild arguments (`LLVM=1 ... TARGET_BUILD_VARIANT=user`). |
| `CLANG_URL` | r639965 tarball | Override the Clang archive at image build time. |

Examples:

```sh
# Build from the local ../kernel_xiaomi_mt6768 checkout
./docker/run.sh

# Force a clone of the upstream branch instead
KERNEL_SRC=/nonexistent ./docker/run.sh

# Rebuild with ccache and 16 jobs
USE_CCACHE=1 JOBS=16 ./docker/run.sh

# Kernel image with the Droidspaces required options
DROIDSPACES_SUPPORT=1 ./docker/run.sh

# Kernel image only, no flashable zip
MAKE_ANY_KERNEL=0 ./docker/run.sh

# Use a local AnyKernel3 repo instead of cloning from git
ANYKERNEL_SRC=/path/to/AnyKernel3 ./docker/run.sh

# Custom AnyKernel3 zip filename
ANYKERNEL_NAME=Redmi9-Lancelot-Kernel.zip ./docker/run.sh

# Upload flashable zip + image to Telegram after the build
TELEGRAM_UPLOAD=1 ./docker/run.sh
```

## Notes

- Like the GitHub workflow, the KernelSU setup step clones KernelSU into the
  kernel tree and symlinks `drivers/kernelsu` to it. It also appends the driver
  to `drivers/Makefile` and `drivers/Kconfig`, so the mounted kernel checkout
  will show those files as modified after the build. This is expected; use
  `ENABLE_KERNELSU=0` if you want a plain config without KernelSU.
- The build uses an out-of-tree `O=` directory, so the mounted kernel checkout
  is not polluted with build output. It is still mounted read-write because a
  few kernel build steps create files in the source tree.
- Do not enable `OLD_ANDROID_SUPPORT` here: this Docker setup targets the same
  Android 13+ kernel as `config-xxksu.env`.
- The prebuilt AOSP Clang is an x86_64 binary. On an ARM host, run the image
  with `--platform linux/amd64` (slow) or supply an ARM toolchain. (you could try using https://android.googlesource.com/platform/prebuilts/clang/host/linux-arm64/+archive/refs/heads/mirror-goog-main-llvm-toolchain-source/clang-r639965.tar.gz but id recommend to just use a x86_64 device)
- If Docker reports permission denied on `/var/run/docker.sock`, add your user
  to the `docker` group (then log out/in) or run with Podman.
- If you want the GitHub Actions workflow instead, use
  `k419_build_action/.github/workflows/build-kernel.yml` directly; this Docker
  setup keeps the same compiler, branch, config merge and packaging steps.
- `docker/.env` and `docker/.venv/` are gitignored. Fill in `.env` with your
  Telegram bot token and chat id before using `TELEGRAM_UPLOAD=1`; never commit
  real credentials.
