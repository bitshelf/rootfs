# Hardware Acceleration (`packages/accel/`, Browser, ROS 2)

## Acceleration Components

All RK3588 hardware acceleration userspace components are declared in `packages/accel/packages.toml` and built into arm64 `.deb` packages under `mkosi.packages/`, then pulled into the image via `mkosi.conf.d/20-accel.conf`.

| Package | Upstream / SDK Component | Method | Key Hardware Interface / Role |
| :--- | :--- | :--- | :--- |
| `libmali-valhall-g610` | Mali Valhall G610 userspace blob | Binary repackage + `/etc/ld.so.conf.d/` | OpenGL ES, EGL, GBM, OpenCL, Vulkan ICD (prioritized over Mesa in dynamic linker) |
| `librockchip-mpp1` / `-dev` | Rockchip MPP | Cross-compiled from SDK (`cmake`) | `/dev/mpp_service` hardware video encode/decode |
| `librga2` / `-dev` | Rockchip RGA (`librga`) | Cross-compiled from SDK (`meson`) | `/dev/rga` 2D blitter, scaling, CSC |
| `librknnrt2` / `-dev` | Rockchip RKNN Runtime | Binary repackage + `rknn_api.pc` + udev | NPU inference runtime & `/usr/lib/udev/rules.d/60-rockchip-rknpu.rules` |
| `libv4l-rkmpp1` | `libv4l-rkmpp` | Cross-compiled plugin (`cc-plugin`) | `libv4l2` plugin bridging V4L2 M2M video decode to MPP |

## Mesa Coexistence & Linker Priority

Ubuntu desktop (`gnome-core`, `mutter`, GNOME apps) pulls in distribution `mesa` packages (`libegl-mesa0`, `libgbm1`, etc.). Instead of removing or pinning out distro Mesa (which breaks APT upgrades and desktop dependencies), `libmali-valhall-g610`:

1. Installs its libraries into an isolated directory rather than overwriting distro Mesa paths.
2. Ships an `ld.so.conf.d` entry and `dpkg` `ldconfig` trigger so the dynamic linker resolves `libgbm.so.1`, `libEGL.so.1`, and `libGLESv2.so.2` to Mali ahead of `/usr/lib/aarch64-linux-gnu`.
3. Drops zero conflicting files against Ubuntu official packages.

`just check-accel` verifies this automatically inside a clean `ubuntu:26.04` (`resolute`) arm64 container with `gnome-core` installed, runs `LD_DEBUG=libs gnome-shell --version` before and after a live Mesa `apt-get install --only-upgrade` (or `--reinstall` when versions match), and records the cryptographic digest & resolution result in `packages/accel/trial-install.json`.

## Browser (`ENABLE_CHROMIUM=1`)

- Built on `x86_64` via `just chromium-deb` using the Chromium cross-compile container and `packages/heavy/chromium/args.gn` (`enable_v4l2_m2m=true`, FFmpeg/HEVC/proprietary codecs, VA-API disabled in favor of V4L2).
- Packaged via `nfpm` (`packages/heavy/chromium/nfpm.yaml`) with setuid `chrome-sandbox` (`4755`), desktop entry, and wrapper (`/usr/bin/chromium`) enabling `--ozone-platform-hint=auto` and `AcceleratedVideoDecoder,PreferV4L2VideoAcceleration`.
- Every ELF inside the package is verified to be `AArch64` before `nfpm` builds the `.deb`.

## Robotics (`ENABLE_ROBOT=1`)

- `just robot-debs ROBOT_SDK_ROOT=...` compiles the `rkros` ROS 2 workspace (`common`, `msgs`, `hw-accel`, and optional `rkALG_PCL`) inside an arm64 Ubuntu 26.04 (`resolute`) + ROS 2 Lyrical container against the locally built `librga`, `librockchip-mpp`, and `librknnrt` `-dev` packages.
- Produces three `.deb` packages:
  - `bsp-ros2`: installs `/etc/profile.d/ros2-rockchip.sh` and depends on `ros-lyrical-ros-base` + `python3-colcon-common-extensions`.
  - `rkros-accel`: packages `/opt/rkros` and the vendor software copyright notice.
  - `bsp-robot`: top-level metapackage pulling in `bsp-ros2`, `rkros-accel`, and the RK3588 hardware accel stack.
- During `just image ENABLE_ROBOT=1`, both `mkosi.sandbox` and the target rootfs receive the ROS 2 `resolute` APT source and `/etc/apt/keyrings/ros2.gpg` so `ros-lyrical-*` packages resolve cleanly at image build time and via `apt-get` at runtime.
- **Known limitation (`librkros_opencv.so` / `librkros_imageutils.so`)**: Rockchip's prebuilt proprietary `librkros_opencv.so` binary distributed inside the robot SDK links legacy `libopencv_core.so.4.5` (from older OpenCV 4.5 releases), whereas Ubuntu 26.04 ships OpenCV 4.10 (`libopencv-core410` / `libopencv-imgproc410`); `librkros_imageutils.so` inherits that linkage from `librkros_opencv.so`. All other source-compiled `rkros` packages (`rkros_common`, `rkros_dmabuf`, `rkros_image_proc`, `rkros_npu2`, `rkros_pcl`, `rkros_rockit`, `rkros_zcopy_ctl`, and `rkros_*_msgs`) resolve with zero missing shared libraries on Ubuntu 26.04 and ROS 2 Lyrical.
