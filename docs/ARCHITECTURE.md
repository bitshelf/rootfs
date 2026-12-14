# Architecture (`rk3588` Ubuntu 26.04 LTS Desktop)

## Overview

`rootfs` is a declarative image-build repository for `rk3588` boards running Ubuntu 26.04 LTS (`resolute`, arm64) GNOME Desktop. The build separates immutable distro composition (`mkosi v27.1`), vendor hardware acceleration (`packages/accel/`), optional Chromium/ROS 2 feature bundles (`packages/heavy/chromium`, `packages/robot/`), kernel/FIT boot artifacts (`boards/rk3588/`, `just/boot.just`), and release image assembly (`just/pack.just`).

Board-specific facts (defconfig, DTB filename, U-Boot config, kernel release, partition offsets) are read dynamically at build time from `SDK_ROOT` via `boards/rk3588/common.sh` rather than hardcoded into the repository.

## Storage & Root Filesystem Topology

```text
eMMC (parameter.txt partition layout)
├── boot     (partition: FIT boot-r<REV>.img, 128 MiB)
│     └── nodes: fdt (board DTB), kernel (Image), ramdisk (dracut initrd), resource
├── rootfs   (EROFS, LZ4 compressed read-only base rootfs)
├── oem      (ext4 seed image)
└── userdata (partition 8, ext4 read-write upper + override storage)
      ├── var/lib/overlay-root/
      │     ├── upper/   (OverlayFS upperdir: writable root state across reboots)
      │     └── work/    (OverlayFS workdir)
      └── boot/          (optional extlinux override kit)
            ├── extlinux/extlinux.conf
            ├── Image
            ├── rk3588.dtb
            └── initrd.img
```

## Boot Sequence (Power-On to Desktop)

- **`userdata` Single-Partition `bootflow` Scan + FS Setup Fix**:
  - `just uboot` applies `patch-bootcmd.py` (`bootflow scan -b ${devtype}${devnum}:<userdata_part>;` without `-H` so `bootdev_hunt("mmc0")` initializes MMC while still skipping USB, NVMe, and network) and `patch-bootdev.py` (fixes `bootdev_find_in_blk()` in `boot/bootdev-uclass.c` so `BOOTFLOWIF_SINGLE_PARTITION` still invokes `fs_set_blk_dev_with_part()` on first scan rather than skipping it).
- **`dracut` Initramfs & Full-Root OverlayFS**:
  - `49userdata-prep` (`parse-userdata.sh`, `userdata-overlay-generator.sh`, `00-userdata-prep.sh`): installs a systemd generator (`userdata-overlay-generator`) ordering `dracut-pre-mount.service` and `dracut-pre-pivot.service` after `systemd-udev-trigger.service` and the `userdata` `.device` unit, verifies `blkid` `TYPE=ext4` (refusing destructive `mkfs`), and runs `e2fsck -p` + `resize2fs` before `70overlayfs` mounts `userdata`.
   - `50overlayroot` + `70overlayfs`: mounts the EROFS `rootfs` partition read-only as the lower layer and mounts `userdata` (`ext4`) to assemble the writable full-root `overlay` mounted at `/sysroot`.
3. **Systemd & GNOME Desktop (`resolute`)**:
   - `80-rk3588.preset` enables `gdm.service`, `NetworkManager.service`, `ssh.service`, and `bsp-ssh-keygen.service`.
   - Network configuration is managed by `NetworkManager` (`01-network-manager-all.yaml` sets `renderer: NetworkManager` for Netplan).
   - `systemd-journald` (persistent capped logs), `pstore`, `coredump`, and `systemd` hardware watchdog settings provide crash diagnostics.
   - Hardware acceleration (`libmali-valhall-g610`, `librockchip-mpp1`, `librga2`, `librknnrt2`, `libv4l-rkmpp1`) provides EGL/GLES, GBM, VPU, RGA, V4L2-MPP, and NPU access for Mutter/GNOME, Chromium, and ROS 2.

## Directory Layout

| Path | Role |
| :--- | :--- |
| `Justfile`, `just/*.just` | Modular build, image, boot, accel, pack, compliance, Chromium, and ROS 2 recipes |
| `Containerfile`, `scripts/` | Rootless/user-mapped `ubuntu:26.04` builder container and `licenses.py` / `lib.sh` helpers |
| `mkosi.conf`, `mkosi.conf.d/`, `mkosi.profiles/` | Declarative Ubuntu 26.04 package sets, APT pins, and build profiles (`desktop`, `lab`) |
| `mkosi.sandbox/`, `mkosi.skeleton/` | Builder APT sources, exclusion pins, and GPG keyrings |
| `mkosi.extra/`, `mkosi.finalize.d/` | Runtime systemd presets, dracut `49userdata-prep`, netplan, fstab, initrd generation |
| `overlays/lab/` | Opt-in (`LAB=1`) lab convenience overlay (serial autologin, root SSH, wired DHCP) |
| `packages/accel/` | Reproducible `.deb` builders/repackagers for Mali GPU, MPP, RGA, RKNN2, libv4l-rkmpp |
| `packages/linux-image-rk3588/` | `nfpm` kernel `.deb` spec packaging SDK `Image`, modules, and headers |
| `packages/heavy/chromium/` | ARM64 Chromium packaging with Rockchip V4L2/RKMPP wrapper and `.desktop` entry |
| `packages/robot/` | ROS 2 Lyrical (`bsp-ros2`, `bsp-robot`) and `rkros-accel` packaging specs |
| `boards/rk3588/` | Dynamic SDK reader (`common.sh`), `boot.its`, `cmdline.d/`, `extlinux.conf.in`, U-Boot patch |
| `compliance/` | Proprietary binary package list used for license reporting |
| `docs/` | Architecture, build, testing, acceleration, compliance, decisions, and roadmap |
