# Build Guide

## Prerequisites

- Host OS: `x86_64` Linux with `docker` and `qemu-aarch64` `binfmt_misc` (`F` flag enabled so `linux/arm64` containers execute transparently).
- Network access on initial bootstrap to pull container base images, `uv`/`mkosi`/`nfpm`, and Ubuntu `resolute` (`ubuntu-ports`) packages. Subsequent runs work offline when `OFFLINE=1` and caches are populated.
- A prepared Rockchip Linux SDK tree pointed to by `SDK_ROOT` (defaults to the parent directory of `rootfs/`, configured via `.env` or CLI arguments).
- Optional for Chromium (`ENABLE_CHROMIUM=1`): pre-staged or cross-compilable Chromium source tree (`CHROMIUM_SRC`) and cross-build image (`CHROMIUM_IMAGE`).
- Optional for Robot / ROS 2 (`ENABLE_ROBOT=1`): robot SDK tree (`ROBOT_SDK_ROOT`) containing `robot/rkros/src` and `robot/docs/software/LICENSE`.

## Quick Start

From the `rootfs/` directory (using `.tools/bin/just` if `just` is not installed globally):

1. **Configure `.env` (optional)**:
   Copy `.env.example` to `.env` and adjust `SDK_ROOT`, `ROBOT_SDK_ROOT`, `BRAND_NAME`, `LAB_SSH_PUBKEY`, or proxy settings as needed. Never commit `.env`.

2. **Bootstrap host toolchain and container**:
   ```bash
   ./.tools/bin/just tools
   ./.tools/bin/just builder
   ```

3. **Verify SDK facts and mkosi config**:
   ```bash
   ./.tools/bin/just sdk-info
   ./.tools/bin/just summary
   ```

4. **Build everything end-to-end (base desktop)**:
   ```bash
   ./.tools/bin/just all LAB=1
   ```
   Or with Chromium and ROS 2 + `rkros` hardware acceleration enabled:
   ```bash
   ./.tools/bin/just accel-debs
   ./.tools/bin/just kernel-deb
   ./.tools/bin/just chromium-deb CHROMIUM_SRC=/path/to/chromium/src
   ./.tools/bin/just robot-debs ROBOT_SDK_ROOT=/path/to/robot-sdk
   ./.tools/bin/just rebuild LAB=1 ENABLE_CHROMIUM=1 ENABLE_ROBOT=1
   ```

5. **Run all offline verification gates**:
   ```bash
   ./.tools/bin/just check
   ```

## Common Recipes

Run `./.tools/bin/just --list` for the full recipe list. Key targets:

| Recipe | Purpose |
| :--- | :--- |
| `just tools [OFFLINE=1]` | Bootstrap `uv`, managed Python, `mkosi`, `nfpm`, and `just` into `.tools/` |
| `just builder [OFFLINE=1]` | Build `rootfs-builder:local` container image matching host UID/GID |
| `just accel-debs [ONLY=...]` | Cross-compile / repackage GPU, MPP, RGA, RKNN2, libv4l-rkmpp `.deb`s |
| `just check-accel [OFFLINE=1]` | Verify accel `.deb`s and run clean-room arm64 trial install + Mesa upgrade check |
| `just kernel-deb` | Package SDK kernel `Image`, modules, and headers as `linux-image-rk3588` |
| `just chromium-deb` | Cross-compile on `x86_64` (or reuse `CHROMIUM_OUT`) and pack ARM64 Chromium `.deb` |
| `just robot-debs` | Compile `rkros` on arm64 (`resolute` + ROS 2 Lyrical) and pack robot `.deb`s |
| `just sdk-prepare` | Idempotently adjust SDK board DTS `chosen/bootargs` & `parameter.txt` `boot` size |
| `just image [LAB=1] [ENABLE_CHROMIUM=1] [ENABLE_ROBOT=1]` | Build rootfs tree and compress to `out/release/rootfs.img` (EROFS LZ4) |
| `just bootimg [REV=1\|2]` | Pack `out/release/boot-r<REV>.img` (FIT: kernel + fdt + initrd + resource) |
| `just uboot` / `just uboot-check` | Patch U-Boot single-partition `bootflow` scan and verify source diff + baseline |
| `just pack [BOOT_REV=1\|2] [UBOOT=stock\|new]` | Build `oem.img`, `userdata.img`, and `out/release/update-*.img` |
| `just extlinux-kit` | Generate `out/extlinux/boot/` kernel/initrd/extlinux kit for `userdata` override |
| `just licenses` / `just check-licenses` | Generate `out/release/licenses.tsv` and verify package coverage |
| `just check` | Run `licenses`, `check-image`, `check-boot`, `check-accel`, `check-pack`, `check-licenses` |

## SDK Modification & Hygiene Rules

- `just sdk-prepare` and `just uboot` save originals under `out/sdk/` (`board.dts.orig`, `parameter.txt.orig`, `uboot-board.h.orig`, `bootdev-uclass.c.orig`) and apply idempotent edits.
- `just image` builds via `in-container-root` (`mkosi Format=tar`, Docker-volume incremental cache `rootfs-mkosi-cache`) and feeds `mkfs.erofs --tar=f` directly so Linux UIDs/GIDs (`0:0`, `0:42` shadow, `gdm` user) and SUID bits (`mount`, `chrome-sandbox`) are preserved inside `rootfs.img`, while unpacking a host-owned inspection tree to `out/image/rootfs/` (`chown`ed back on exit).
- `just pack` temporarily points `output/firmware/` symlinks at the generated images to invoke the SDK updateimg packer, then restores the original symlinks via an `EXIT` trap.
- `mkosi.packages/`, `out/`, `.work/`, `.tools/`, and `.env` are gitignored so binaries and host-local paths never enter version control.
