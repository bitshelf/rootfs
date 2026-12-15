# 烧录与真机验证

## 烧录步骤

1. 确保目标板已进入 Rockchip `Loader` 或 `Maskrom` 烧录态（注意区分 `Mode=Loader`/`Mode=Maskrom` 与正常 Linux 系统启动后的 USB gadget，仅前两者属于 BootROM/Loader 烧录态）：
   - **从 U-Boot 串口进入（推荐）**：上电后使用 `Ctrl-C` 打断自动引导，**第一条命令**直接执行 `rockusb 0 mmc 0`（切勿预先执行 `usb start` 或 `mmc list`，否则可能触发 eMMC 控制器忙超时）。
   - **从运行中的 Linux Shell 进入**：执行 `reboot loader`。
2. 使用 Rockchip `upgrade_tool` 刷写整包固件 `out/release/update-r1-stock.img`（或 `update-r1-new.img`）：
   ```bash
   upgrade_tool uf out/release/update-r1-stock.img
   ```
   > 若是首次将 `boot` 从 64 MiB 扩至 128 MiB，**必须**执行一次整包烧录以更新分区表；之后仅更新内核或 initramfs 时可单独刷写 `boot` 分区。
3. 烧录完成后断电冷启，使目标板从 eMMC 正常引导。

---

## 在 FIT 默认启动与 `userdata` `extlinux` 覆盖间切换

- **生成覆盖套件**：执行 `just extlinux-kit` 在 `out/extlinux/boot/` 生成包含 `extlinux/extlinux.conf`、`Image`、板级 DTB 与 `initrd.img` 的调试包。
- **部署并触发覆盖**：将 `out/extlinux/boot` 拷贝至运行中目标板的 `/var/lib/overlay-root/` 后执行 `sync && reboot`。由于 `/var/lib/overlay-root` 即 `userdata` 分区的根挂载点，U-Boot `bootflow` 会在第一时间发现 `/boot/extlinux/extlinux.conf` 并优先以 `extlinux=1` 启动。
- **恢复默认 FIT 启动**：删除目标板上的 `/var/lib/overlay-root/boot` 目录后重启，系统即自动回退到 `boot` 分区内的 FIT 启动。

---

## 恢复出厂与回退规程

- **回退调试内核**：删除 `/var/lib/overlay-root/boot` 并重启即可回退至只读 `boot` 分区经校验的 FIT 镜像；若异常内核导致无法进入系统，可在 U-Boot 下重置 `userdata` 或单刷 `boot-r1.img`。
- **一键恢复出厂纯净状态**：由于根文件系统位于只读 EROFS `rootfs` 分区，所有运行时变更均保存在 `userdata` 的 `upper/` 层。只需在恢复环境格式化 `userdata` 分区（或清空 `/var/lib/overlay-root/` 下层内容）并重启：
  ```bash
  mkfs.ext4 -F /dev/disk/by-partlabel/userdata
  ```
  重启后 `49userdata-prep` 与 `overlayroot` 将重新生成空白持久化层并恢复首次启动初始化流程（SSH 主机密钥、`machine-id` 重新生成）。

---

## 自动化真机验收（`just test-dut`）

在板端联网或接入调试网口后，可直接从构建机调用仓库内置的 Checkbox 分域验收脚本 [tests/dut/verify-target.sh](../tests/dut/verify-target.sh)：

```bash
# 校验 FIT 默认桌面启动
./.tools/bin/just test-dut HOST=<target-ip> MODE=fit BOOT_REV=1 CHECK_DESKTOP=1

# 校验 extlinux 覆盖 + Chromium + ROS 2，并输出 JSON 报告
./.tools/bin/just test-dut HOST=<target-ip> MODE=extlinux CHECK_DESKTOP=1 CHECK_CHROMIUM=1 CHECK_ROBOT=1 JSON=1
```

---

## 硬件外设支持与已知限制矩阵

| 能力域 | 设备接口 / 驱动 | 状态 | 实测备注与限制 |
| :--- | :--- | :--- | :--- |
| **显示与 GPU** | `DRM_ROCKCHIP` + `libmali-valhall-g610` | 已验证 | `EGL_RENDERER=Mali-G610`，与发行版 Mesa 共存；无物理显示器连接时 DRM 连接器处于 `disconnected` |
| **视频编解码** | `/dev/mpp_service` + `libv4l-rkmpp1` | 已验证 | V4L2/RKMPP 硬件解码管线就绪，Chromium wrapper 默认启用 |
| **2D 图像加速** | `/dev/rga` + `librga2` | 已验证 | 支持缩放、色彩空间转换与合成 |
| **NPU 推理** | `/sys/devices/platform/*.npu` + `librknnrt2` | 已验证 | 运行时库、`pkg-config` 与 udev 权限规则齐备 |
| **存储与可写根** | EROFS (`lz4`) + `userdata` (`ext4`) | 已验证 | `49userdata-prep` 首启自动 `e2fsck -p` + `resize2fs` 扩容，非 `ext4` 拒绝格式化 |
| **工业诊断与电源** | Watchdog + `pstore` + `coredump` + `logind` | 已验证 | 禁止空闲自动休眠、自动息屏与锁屏；手动 `systemctl suspend` 保留 |
| **ROS 2 机器人加速** | ROS 2 Lyrical + `rkros-accel` | 已知限制 | 源码编译组件全正常；SDK 预编译闭源 `librkros_opencv.so`/`librkros_imageutils.so` 仍链接 OpenCV 4.5 ABI，见 [硬件加速文档](ACCEL.md) |

---

## 实测验收清单（步骤 1–8 + Chromium + ROS 2）

| 步骤 | 验收场景 | 结论 | 关键实测证据 |
| :--- | :--- | :--- | :--- |
| 1 | `update-r1-stock.img` 冷启动 | **PASS** | `bootimg=1`（无独立 `ro`，`systemd.gpt_auto=0`），`ROOT_FSTYPE=overlay`，`userdata` ext4 自动从 `256 MiB` 扩至 `96G` 挂于 `/var/lib/overlay-root`，`FAILED_UNITS=` 为空，`tmp.mount`/`gdm.service`/`ssh.service`/`NetworkManager.service` 均 `active`，`EGL_RENDERER` 为 `Mali-G610`，`/dev/dri/renderD{128,129}`、`/dev/mpp_service`、`/dev/rga`、`/sys/devices/platform/fdab0000.npu` 就绪，`/etc/.overlay-test` 与 `/root/.overlay-test` 重启后持久保留 |
| 2 | 原厂 U-Boot 默认启动耗时 | **PASS** | 3 次冷启（`25451`、`25450`、`25956` ms）→ 中位数 **`25451 ms`**（`STOCK_DEFAULT_MS=25451`，U-Boot 阶段含 USB 扫描约 `9.67s`） |
| 3 | 原厂 U-Boot 下 `userdata` `extlinux` 覆盖 | **PASS** | `/proc/cmdline` 含 `extlinux=1`，`ROOT_FSTYPE=overlay`，耗时 `18410 ms`（`STOCK_EXTLINUX_MS=18410`） |
| 4 | 保留 `extlinux` 时单刷 `boot-r2.img` | **PASS** | `extlinux=1` 仍优先于 `bootimg=2`，`ROOT_FSTYPE=overlay` |
| 5 | 删除 `/var/lib/overlay-root/boot` 并重启 | **PASS** | 自动回落至 `bootimg=2`（`ROOT_FSTYPE=overlay`），用户持久文件保留（`25447 ms`） |
| 6 | 刷入 `out/uboot/uboot-new.img` 并 3 次冷启 | **PASS** | 补丁 U-Boot 零 USB 扫描（`bootdev_hunt("mmc0")`），`bootimg=2`，`ROOT_FSTYPE=overlay`，3 次耗时 `17913`、`17917`、`17914` ms → 中位数 **`17914 ms`**（**较原厂缩短 7537 ms / -29.6%**；U-Boot `Total` **`2.04s`** vs `9.67s`） |
| 7 | 补丁 U-Boot 下重新部署 `extlinux` 套件 | **PASS** | 单分区首次扫描直接加载 `extlinux=1`，`ROOT_FSTYPE=overlay`，`FAILED_UNITS=` 为空，耗时 **`17910 ms`** |
| 8 | 清理 `extlinux` 覆盖并重启 | **PASS** | 回到洁净终态：`bootimg=2`，`ROOT_FSTYPE=overlay`，`gdm.service` `active`，`FAILED_UNITS=` 为空，耗时 `17913 ms` |
| B | Chromium（`ENABLE_CHROMIUM=1`） | **PASS** | `Chromium 157.0.8103.38`，`chrome-sandbox` 权限 `4755 0:0`，wrapper 启用 `AcceleratedVideoDecoder,PreferV4L2VideoAcceleration` 与 `--ozone-platform-hint=auto`，无头 DOM 渲染通过，VPU/RGA/GPU/NPU 中断正常触发 |
| R | ROS 2 Lyrical + `rkros`（`ENABLE_ROBOT=1`） | **PASS** | `/etc/profile.d/ros2-rockchip.sh` 配置 `ROS_DISTRO=lyrical`，`ros2 pkg list` 识别全部 15 个 `rkros_*` 包，`ros2 node/topic list` 正常，除已知 OpenCV 4.5 预编译二进制限制外其余动态库 `ldd` 零缺失 |

---

## 启动耗时对比汇总

| 启动模式 | 冷启动耗时（中位数） | U-Boot 阶段（`Total`） |
| :--- | :--- | :--- |
| 原厂 U-Boot + FIT（`bootimg=1`） | `25451 ms`（`25451, 25450, 25956`） | `~9.67 s` |
| 原厂 U-Boot + `userdata` `extlinux` | `18410 ms` | — |
| 补丁 U-Boot（`bootflow scan -b <dev>:8`）+ FIT（`bootimg=2`） | **`17914 ms`**（`17913, 17917, 17914`） | **`~2.04 s`** |
| 补丁 U-Boot + `userdata` `extlinux` | **`17910 ms`** | **`~2.04 s`** |

---

## 常见问题排障速查表

| 现象 | 常见原因 | 排查与解决办法 |
| :--- | :--- | :--- |
| U-Boot 跑 `rockusb 0 mmc 0` 报 `MMC error cmd 0/17 ret -70` | 在 `rockusb` 前运行了 `usb start` 或 `mmc list` 导致 eMMC 卡死 | 断电重启重新进入 U-Boot，**第一条命令**直接执行 `rockusb 0 mmc 0` |
| 进系统后 `/` 挂载在 `tmpfs` 而非持久化 `userdata` | `userdata` 分区未格式化为 `ext4`，或 initramfs 中 `userdata` 设备节点超时未就绪 | 检查 `journalctl -b` 中 `userdata-prep` 日志；`49userdata-prep` 故意拒绝格式化非 `ext4` 分区，需人工确认后执行 `mkfs.ext4 -L userdata` |
| 系统服务如 `systemd-remount-fs` 或 `sudo` 报权限异常 | 未使用 `just image`（`in-container-root` + `Format=tar`），导致 EROFS 丢失 `0:0` 或 SUID 位 | 检查 `just check-image` 输出，务必通过 `just image` 构建 `rootfs.img` |
| `just bootimg` 报错超过 128 MiB 上限 | initrd 未压缩或装入过多重型驱动模块 | 确认 `10-rk3588-overlay.conf` 开启压缩且 `mkosi.conf` 未携带无关大固件 |
| `upgrade_tool ld` 在正常 Linux 下显示 `Mode=Loader` | 内核启动了 rockusb gadget，并非 BootROM/Maskrom 烧录态 | 使用 U-Boot `rbrom`（仅在出现 `Mode=Maskrom` 且 `SerialNo=` 为空时为 Maskrom）或 `rockusb 0 mmc 0` |
