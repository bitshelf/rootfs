# 硬件加速与扩展栈（`packages/accel/`、Chromium、ROS 2）

## 硬件加速基础组件

所有 `rk3588` 硬件加速用户态组件统一声明在 [packages/accel/packages.toml](../packages/accel/packages.toml)，由 [accel.py](../packages/accel/accel.py) 交叉编译或重打包为 `arm64` `.deb` 放入 `mkosi.packages/`，再经 [20-accel.conf](../mkosi.conf.d/20-accel.conf) 装入系统镜像：

| 软件包 | 来源组件 | 构建方式 | 硬件接口与职责 |
| :--- | :--- | :--- | :--- |
| `libmali-valhall-g610` | Mali Valhall G610 用户态库 | 二进制重打包 + `/etc/ld.so.conf.d/` | OpenGL ES、EGL、GBM、OpenCL、Vulkan ICD（动态链接优先于 Mesa） |
| `librockchip-mpp1` / `-dev` | Rockchip MPP | SDK 源码交叉编译（`cmake`） | `/dev/mpp_service` 硬件视频编解码 |
| `librga2` / `-dev` | Rockchip RGA（`librga`） | SDK 源码交叉编译（`meson`） | `/dev/rga` 2D 缩放、裁剪、色彩空间转换与合成 |
| `librknnrt2` / `-dev` | Rockchip RKNN Runtime | 二进制重打包 + `rknn_api.pc` + udev | NPU 推理运行库与 `/usr/lib/udev/rules.d/60-rockchip-rknpu.rules` |
| `libv4l-rkmpp1` | `libv4l-rkmpp` | 交叉编译插件（`cc-plugin`） | `libv4l2` 插件，将 V4L2 M2M 解码请求桥接至 MPP |

---

## 与发行版 Mesa 共存及动态链接优先级

Ubuntu 桌面（`gnome-core`、`mutter` 与 GNOME 应用）会依赖发行版官方 Mesa 包（`libegl-mesa0`、`libgbm1` 等）。为避免破坏 APT 依赖关系或导致系统升级冲突，PraxOS 不覆盖、也不屏蔽发行版 Mesa，而是采取以下策略：

1. 将 Mali 运行库安装至独立私有目录，与官方 Mesa 文件路径**零重叠**。
2. 通过 `/etc/ld.so.conf.d/` 与 `dpkg` `ldconfig` 触发器，使动态链接器解析 `libgbm.so.1`、`libEGL.so.1`、`libGLESv2.so.2` 时始终优先命中 `/mali/` 目录。
3. 执行 `just check-accel` 时，会在干净的 `ubuntu:26.04`（`resolute`）`arm64` + `gnome-core` 容器中现场试装全部加速 `.deb`，运行 `LD_DEBUG=libs gnome-shell --version` 验证解析优先级，随后执行真实的 Mesa `apt-get install --only-upgrade`（同版本时执行 `--reinstall`）并复验解析结果未退化，最终将加密指纹与证据写入 [trial-install.json](../packages/accel/trial-install.json)。

---

## 浏览器硬件加速（`ENABLE_CHROMIUM=1`）

- 在 `x86_64` 宿主机通过 `just chromium-deb` 调用交叉编译容器与 [args.gn](../packages/heavy/chromium/args.gn) 构建（开启 `enable_v4l2_m2m=true`、FFmpeg/HEVC/专有解码器，关闭 VA-API 转向 V4L2-MPP）。
- 使用 [nfpm.yaml](../packages/heavy/chromium/nfpm.yaml) 封装 `arm64` `.deb`，固定 `chrome-sandbox` 为 `4755` 权限，[chromium-wrapper.sh](../packages/heavy/chromium/packaging/chromium-wrapper.sh) 默认启用 `--ozone-platform-hint=auto` 与 `AcceleratedVideoDecoder,PreferV4L2VideoAcceleration`。
- 打包前强制校验所有 ELF 均为 `AArch64`。

---

## 机器人与 ROS 2（`ENABLE_ROBOT=1`）

- 执行 `just robot-debs ROBOT_SDK_ROOT=...` 会在 `arm64` `ubuntu:26.04`（`resolute`）+ ROS 2 Lyrical 容器内，基于本地编出的 `librga`、`librockchip-mpp`、`librknnrt` `-dev` 包编译 `rkros` 工作区（`common`、`msgs`、`hw-accel` 与可选 `rkALG_PCL`）。
- 产出三个 `.deb`：
  - `bsp-ros2`：安装 `/etc/profile.d/ros2-rockchip.sh`，依赖 `ros-lyrical-ros-base` 与 `python3-colcon-common-extensions`。
  - `rkros-accel`：封装 `/opt/rkros` 及机器人 SDK 许可声明原文。
  - `bsp-robot`：顶层元包，拉入 `bsp-ros2`、`rkros-accel` 与全套 RK3588 硬件加速运行时。
- 当启用 `ENABLE_ROBOT=1` 执行 `just image` 时，同时向构建沙箱与目标镜像注入 ROS 2 `resolute` APT 源与 GPG 公钥（[ros2.gpg](../mkosi.sandbox/etc/apt/keyrings/ros2.gpg)）。
- **已知限制（`librkros_opencv.so` / `librkros_imageutils.so`）**：机器人 SDK 内附带的闭源预编译 `librkros_opencv.so` 仍链接旧版 `libopencv_core.so.4.5`，而 Ubuntu 26.04 提供 OpenCV 4.10（`libopencv-core410` / `libopencv-imgproc410`），`librkros_imageutils.so` 间接继承该依赖。其余全部由源码编译的 `rkros` 包（`rkros_common`、`rkros_dmabuf`、`rkros_image_proc`、`rkros_npu2`、`rkros_pcl`、`rkros_rockit`、`rkros_zcopy_ctl` 及 `rkros_*_msgs`）在 Ubuntu 26.04 + ROS 2 Lyrical 下动态库解析完全正常。
