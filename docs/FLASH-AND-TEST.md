# Flashing & Real-Board Verification

## Flashing Instructions

1. Ensure the host/burn station detects the target board in Rockchip `Loader` or `Maskrom` mode (`Mode=Loader` or `Mode=Maskrom`, never confuse Linux USB gadget with BootROM/Loader).
   - Recommended entry from U-Boot console: interrupt autoboot with `Ctrl-C`, then immediately run `rockusb 0 mmc 0` (do **not** run `usb start` or `mmc list` beforehand).
   - From a running Linux shell with eMMC rockusb support: `reboot loader`.
2. Flash the packed full firmware image `out/release/update-r1-stock.img` (or `update-r1-new.img`) via `upgrade_tool uf <image>`.
3. After flashing completes, power-cycle the board so it cold-boots from eMMC.

## Switching Between Stock FIT and `userdata` Extlinux Override

- **Generate override kit**: `just extlinux-kit` creates `out/extlinux/boot/` containing `extlinux/extlinux.conf`, `Image`, board DTB, and `initrd.img`.
- **Deploy onto board**: Copy `out/extlinux/boot` to `/var/lib/overlay-root/` on the running board and run `sync && reboot`.
  Because `/var/lib/overlay-root` is the live mount of the `userdata` partition, U-Boot's `bootflow` discovers `/boot/extlinux/extlinux.conf` on `userdata` and boots it with higher priority than the `boot` partition (`bootimg`).
- **Restore `boot` partition fallback**: Remove `/var/lib/overlay-root/boot` or reformat `userdata` (`mkfs.ext4 -F /dev/disk/by-partlabel/userdata`) and reboot.

## Verification Checklist (Steps 1–8 + Browser + ROS 2)

| Step | Scenario | Result | Key Observed Evidence |
| :--- | :--- | :--- | :--- |
| 1 | Cold boot `update-r1-stock.img` | **PASS** | `bootimg=1` (no standalone `ro`, `systemd.gpt_auto=0`), `ROOT_FSTYPE=overlay`, `/dev/mmcblk0p8` ext4 expanded `256 MiB -> 96G` at `/var/lib/overlay-root`, `FAILED_UNITS=` (empty), `tmp.mount` & `gdm.service` & `ssh.service` & `NetworkManager.service` `active`, `EGL_RENDERER` `Mali-G610`, `/dev/dri/renderD{128,129}`, `/dev/mpp_service`, `/dev/rga`, `/sys/devices/platform/fdab0000.npu`, `/etc/.overlay-test` & `/root/.overlay-test` persisted across reboot (`DRM_STATUS`: `HDMI-A-1`/`DP-1`/`DP-2` physically disconnected on capture bench) |
| 2 | Stock U-Boot default boot timing | **PASS** | 3 cold boots (`25451`, `25450`, `25956` ms) → median **`25451 ms`** (`STOCK_DEFAULT_MS=25451`, U-Boot ~`9.67s` incl. USB scan) |
| 3 | `userdata` `extlinux` override on stock U-Boot | **PASS** | `extlinux=1` in `/proc/cmdline`, `ROOT_FSTYPE=overlay`, `18410 ms` (`STOCK_EXTLINUX_MS=18410`) |
| 4 | Write `boot-r2.img` while `extlinux` present | **PASS** | `extlinux=1` took precedence over `bootimg=2`, `ROOT_FSTYPE=overlay` |
| 5 | Remove `/var/lib/overlay-root/boot` & reboot | **PASS** | Fell back to `bootimg=2` (`ROOT_FSTYPE=overlay`), persistent files retained (`25447 ms`) |
| 6 | Flash `out/uboot/uboot-new.img` & 3 cold boots | **PASS** | Patched U-Boot (`12/15/2026`), zero USB scan (`bootdev_hunt("mmc0")`), `bootimg=2`, `ROOT_FSTYPE=overlay`, runs `17913`, `17917`, `17914` ms → median **`17914 ms`** (`NEW_DEFAULT_MS=17914`, **-7537 ms / -29.6%** vs stock; U-Boot `Total` **`2.04s`** vs `9.67s`) |
| 7 | Re-deploy `extlinux` kit with patched U-Boot | **PASS** | `extlinux=1` loaded directly on first single-partition scan, `ROOT_FSTYPE=overlay`, `FAILED_UNITS=`, **`17910 ms`** (`NEW_EXTLINUX_MS=17910`) |
| 8 | Remove `extlinux` override & reboot | **PASS** | Clean final state: `bootimg=2`, `ROOT_FSTYPE=overlay`, `gdm.service` `active`, `FAILED_UNITS=`, `17913 ms` |
| B | Chromium (`ENABLE_CHROMIUM=1`) | **PASS** | `Chromium 157.0.8103.38`, `chrome-sandbox` `4755 0:0`, wrapper sets `AcceleratedVideoDecoder,PreferV4L2VideoAcceleration` & `--ozone-platform-hint=auto`, headless DOM render succeeded, `/dev/mpp_service` + `/dev/rga` + `libv4l-rkmpp.so` + GPU/NPU/RGA IRQs present |
| R | ROS 2 Lyrical + `rkros` (`ENABLE_ROBOT=1`) | **PASS** | `/etc/profile.d/ros2-rockchip.sh` sets `ROS_DISTRO=lyrical`, all 15 `rkros_*` packages listed by `ros2 pkg list`, `ros2 node list` / `ros2 topic list` functional, `/etc/apt/sources.list.d/ros2.sources` + `/etc/apt/keyrings/ros2.gpg` present, `ldd` across `/opt/rkros` clean except documented OpenCV 4.5 ABI on prebuilt `librkros_opencv.so` / `librkros_imageutils.so` |

## Boot Time Comparison Summary

| Mode | Cold Boot Time (Median) | U-Boot Stage (`Total`) |
| :--- | :--- | :--- |
| Stock U-Boot + FIT (`bootimg=1`) | `25451 ms` (`25451, 25450, 25956`) | `~9.67 s` |
| Stock U-Boot + `userdata` `extlinux` | `18410 ms` | — |
| Patched U-Boot (`bootflow scan -b <dev>:8`) + FIT (`bootimg=2`) | **`17914 ms`** (`17913, 17917, 17914`) | **`~2.04 s`** |
| Patched U-Boot + `userdata` `extlinux` | **`17910 ms`** | **`~2.04 s`** |
