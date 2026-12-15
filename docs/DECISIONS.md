# Design Decisions (ADR Summary)

## 1. Keep `netplan.io`, `whoopsie-preferences`, and `login` Explicit in Package Selection / Pins
- **Context**: Initial `mkosi` exclusion pins blocked `netplan.io` and `whoopsie-preferences` to reduce image bloat, and Ubuntu 26.04 dropped `Essential: yes` from the `login` package. However, `network-manager` hard-depends on `netplan.io`, `gnome-control-center` hard-depends on `whoopsie-preferences`, and `agetty --autologin` requires `/bin/login` + `/etc/pam.d/login`.
- **Decision**: Unblock `netplan.io` and `whoopsie-preferences` in `10-excluded.pref` (routing Netplan to `renderer: NetworkManager` and keeping `whoopsie` blocked), and include `login` explicitly in `mkosi.conf`.

## 2. Minimal `49userdata-prep` Dracut Module + `userdata-overlay-generator` Instead of Replacing `50overlayroot` / `70overlayfs`
- **Context**: `userdata` is shipped as a 256 MiB ext4 seed image (`-E root_owner=0:0`) that must run `e2fsck -p` and `resize2fs` to fill the eMMC partition *before* OverlayFS mounts `/sysroot`. Without explicit systemd `.device` ordering in a systemd-based initrd lacking `initqueue`, `dracut-pre-mount` runs before udev creates `/dev/disk/by-partlabel/userdata`, causing `70overlayfs` to fall back to `tmpfs`.
- **Decision**: Retain Ubuntu's upstream `50overlayroot` and dracut's `70overlayfs` unmodified, and insert `49userdata-prep` (`userdata-overlay-generator.sh` ordering `dracut-pre-mount` & `dracut-pre-pivot` after `systemd-udev-trigger.service` and `userdata.device`, `parse-userdata.sh`, and idempotent `00-userdata-prep.sh` hooked before `prepare-overlayfs.sh` at both `pre-mount 00` and `pre-pivot 00`). `49userdata-prep` checks `blkid` `TYPE=ext4` and refuses to `mkfs` unknown partitions.

## 3. Do Not Overwrite Distro Mesa Files for Mali GPU
- **Context**: Replacing `libgbm`/`libEGL`/`libGLESv2` files owned by Mesa packages triggers `dpkg` file-conflict errors and breaks `apt-get upgrade` of Mesa.
- **Decision**: Keep `libmali-valhall-g610` in a dedicated library path loaded first via `/etc/ld.so.conf.d/`. Verified via `just check-accel` both before and after live `mesa` upgrades.

## 4. `userdata` Single-Partition `bootflow` Scan + `boot_fit` Fallback in U-Boot
- **Context**: Default `distro_boot` / multi-partition `bootflow scan` probes USB/storage controllers across every partition, slowing boot (~9.67s in U-Boot) and delaying fallback to FIT `boot.img`. Upstream `bootdev_find_in_blk()` also skipped `fs_set_blk_dev_with_part()` when `BOOTFLOWIF_SINGLE_PARTITION` was set, causing first-scan failures when single-prefix `filename-prefixes = "/boot/"` was configured, while `-H` (`no_hunter`) skipped `bootdev_hunt("mmc0")` and caused `part_get_info` `-EPERM`.
- **Decision**: `boards/rk3588/uboot/patch-bootcmd.py` adjusts `bootcmd` to `bootflow scan -b ${devtype}${devnum}:${userdata_part};` (no `-H`, so `bootdev_hunt()` initializes MMC only and skips USB/NVMe/network), paired with `boards/rk3588/uboot/patch-bootdev.py` so `BOOTFLOWIF_SINGLE_PARTITION` skips only `first_bootable` filtering and still calls `fs_set_blk_dev_with_part()`. Boot time drops to ~2.04s in U-Boot (~7.54s end-to-end speedup), while `userdata` `/boot/extlinux/extlinux.conf` works on the very first scan.

## 5. Build Rootfs via `mkosi Format=tar` + `mkfs.erofs --tar=f`
- **Context**: Running `mkosi Format=directory` under a user-mapped (`1001:1001`) container without `newuidmap` baked `1001:1001` ownership onto every EROFS inode (breaking SUID `/usr/bin/mount`, `systemd-remount-fs`, `tmp.mount`, `chrome-sandbox`, and `/etc/shadow`).
- **Decision**: Run `just image` in `in-container-root` (UID 0 with a Docker volume for `mkosi.cache`), emit `Format=tar` (`CompressOutput=none`), assert critical UID/GID/SUID invariants inside `rootfs.tar`, build `out/release/rootfs.img` directly with `mkfs.erofs --tar=f`, verify EROFS inodes with `dump.erofs` in `just check-image`, and unpack a host-owned inspection tree (`out/image/rootfs/`) for compliance and initrd extraction.

## 6. Non-Overlapping `nfpm` Tree Mappings and Explicit Build-Time `@VAR@` Rendering
- **Context**: `nfpm v2.49.2` does not expand shell environment variables in `contents[].src` and fails if a `type: tree` entry overlaps an explicit file destination.
- **Decision**: Render `nfpm.yaml` templates into `.work/` via `sed` using `@...@` placeholders (`kernel`, `chromium`, `rkros`), and separate tree installs from individual `/usr/bin` / `/etc` / `copyright` entries cleanly.

## 7. Clean Separation of Optional Feature Stacks (`ENABLE_CHROMIUM`, `ENABLE_ROBOT`, `LAB`)
- **Context**: Chromium (~210 MiB `.deb`) and ROS 2 Lyrical + `rkros` significantly expand image build time and rootfs footprint.
- **Decision**: Gate them behind explicit flags (`LAB=0|1`, `ENABLE_CHROMIUM=0|1`, `ENABLE_ROBOT=0|1`) on `just image` / `just all` / `just rebuild` so the core desktop loop stays fast while full-featured builds remain a single command.

## 8. Disable GNOME/GDM Idle Auto-Suspend and Dimming (Retain Manual Suspend)
- **Context**: `gdm.service` starts `gsd-power` via `gnome-session-basic-services.target` even on the login screen; with upstream defaults (`sleep-inactive-ac-type='suspend'`, `sleep-inactive-ac-timeout=900`, `idle-dim=true`), headless/serial-driven sessions dim and enter S2R after 15 minutes because UART/SSH activity does not reset Mutter's idle timer, and UART is not a BL31 wakeup source.
- **Decision**: Override idle auto-suspend and dimming keys (`sleep-inactive-{ac,battery}-{type,timeout}`, `idle-dim=false`) via `mkosi.profiles/desktop/mkosi.extra/usr/share/glib-2.0/schemas/90-rk3588-power.gschema.override` (recompiled strictly in `18-gschemas.chroot`), `mkosi.profiles/desktop/mkosi.extra/usr/share/gdm/dconf/80-rk3588-power`, and `mkosi.extra/etc/systemd/logind.conf.d/90-no-idle-suspend.conf`. Do not disable system S2R (`sleep.conf.d` / target masking) so manual `systemctl suspend` remains available.

## 9. Disable GNOME/GDM Automatic Screen Blanking and Screen Locking
- **Context**: Default GNOME session/screensaver/lockdown settings blank displays after `idle-delay=300`s, lock the session when idle (`lock-enabled=true`) or on suspend (`ubuntu-lock-on-suspend=true`), and allow manual screen locking (`disable-lock-screen=false`), which is undesirable for appliance/kiosk-style desktop deployments on `rk3588`.
- **Decision**: Set `org.gnome.desktop.session` `idle-delay=uint32 0` alongside `org.gnome.desktop.screensaver` `lock-enabled=false` / `ubuntu-lock-on-suspend=false` and `org.gnome.desktop.lockdown` `disable-lock-screen=true` in `mkosi.profiles/desktop/mkosi.extra/usr/share/glib-2.0/schemas/90-rk3588-screenlock.gschema.override` (recompiled strictly in `18-gschemas.chroot`), and mirror `idle-delay=uint32 0` + `idle-dim=false` in `mkosi.profiles/desktop/mkosi.extra/usr/share/gdm/dconf/80-rk3588-power` so neither GNOME desktop sessions nor the GDM greeter blank or lock the screen on idle.
