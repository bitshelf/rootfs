# Roadmap

## Completed in Current Milestone
- Reproducible `mkosi v27.1` Ubuntu 26.04 (`resolute`) arm64 GNOME desktop pipeline inside a rootless/UID-mapped `rootfs-builder:local` container.
- Immutable EROFS (`lz4`) rootfs + `49userdata-prep` + `overlayroot`/`70overlayfs` full-root writable overlay on `userdata`.
- Automated hardware acceleration packaging (`libmali-valhall-g610`, `librockchip-mpp1`, `librga2`, `librknnrt2`, `libv4l-rkmpp1`) with automated clean-room `gnome-core` + Mesa upgrade verification (`just check-accel`).
- Kernel `.deb`, 128 MiB FIT `boot-r<REV>.img` (`fdt`, `kernel`, `ramdisk`, `resource`), `userdata` `extlinux` override kit, single-partition U-Boot `bootflow` patch + baseline reproducibility check, `oem`/`userdata`/`update.img` packing, and per-package license reporting.
- `x86_64` cross-compiled Chromium arm64 `.deb` with V4L2/RKMPP hardware video decoding support (`ENABLE_CHROMIUM=1`).
- Ubuntu 26.04 (`resolute`) ROS 2 Lyrical + `rkros` hardware acceleration `.deb`s (`ENABLE_ROBOT=1`).

## Next / Future Enhancements
1. **Desktop Session & Power Tuning**: Add automated GNOME Wayland initial-setup / first-boot user onboarding or kiosk/OEM customization hooks in `mkosi.profiles/`.
2. **Server / Headless Profile**: Populate `mkosi.profiles/server/` reusing the shared `10-kernel.conf`, `49userdata-prep`, and NPU/MPP runtime stack without GNOME display dependencies.
3. **A/B or OTA Atomic Update**: Integrate `systemd-sysupdate` or RAUC/SWUpdate workflows against dual `boot`/`rootfs` slots while retaining `userdata` persistence.
4. **Full CI Automation**: Wire `just tools`, `just builder`, `just all`, `just check`, and automated DUT board regression into CI runners.
5. **Expanded NPU & Camera Pipelines**: Package RKNN model zoo examples and ISP (`rkaiq_3A_server`) tuning integration as optional modular feature `.deb`s.
