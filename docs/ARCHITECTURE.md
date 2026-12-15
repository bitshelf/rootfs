# 系统架构（`rk3588` Ubuntu 26.04 LTS）

## 总体概述

PraxOS（`rootfs`）是面向 `rk3588` 平台、运行 **Ubuntu 26.04 LTS（`resolute`，`arm64`）** 的声明式系统构建仓库。整体设计将系统组成解耦为以下清晰层次：

- **基础发行版组合**：[`mkosi v27.1`](../mkosi.conf) 声明式管理包集合、APT 屏蔽策略与多形态 Profile（`desktop`、`server`、`lab`、`ci-smoke`）。
- **厂商硬件加速层**：[packages/accel/](../packages/accel/) 通过交叉编译与二进制重打包生成不冲突的 `.deb` 包。
- **可选应用扩展栈**：[packages/heavy/chromium/](../packages/heavy/chromium/) 与 [packages/robot/](../packages/robot/) 按构建标志按需注入。
- **启动与打包编排**：[boards/rk3588/](../boards/rk3588/)、[just/boot.just](../just/boot.just) 与 [just/pack.just](../just/pack.just) 负责内核封装、128 MiB FIT 组装、U-Boot 补丁与 `update.img` 打包。

所有带厂商特征的板级事实（defconfig、DTB 文件名、U-Boot 配置、内核版本、分区偏移）一律通过 [boards/rk3588/common.sh](../boards/rk3588/common.sh) 在构建期从 `SDK_ROOT` 动态读取，不写死在仓库中。

---

## 存储与根文件系统拓扑

```text
eMMC（由 SDK parameter.txt 定义，boot 经 sdk-prepare 扩至 128 MiB）
├── boot     (128 MiB: FIT 镜像 boot-r<REV>.img)
│     └── 节点：fdt (板级 DTB)、kernel (Image)、ramdisk (dracut initrd)、resource
├── rootfs   (EROFS，LZ4 压缩只读基础根文件系统)
├── oem      (ext4 最小种子镜像)
└── userdata (ext4 读写上层与 extlinux 覆盖存储，首启自动扩容)
      ├── var/lib/overlay-root/
      │     ├── upper/   (OverlayFS upperdir：跨重启持久化可写状态)
      │     └── work/    (OverlayFS workdir)
      └── boot/          (可选 extlinux 覆盖套件)
            ├── extlinux/extlinux.conf
            ├── Image
            ├── <board>.dtb
            └── initrd.img
```

---

## 启动链路（上电到桌面 / 业务会话）

1. **`userdata` 单分区 `bootflow` 扫描 + `boot_fit` 默认回落**：
   - `just uboot` 对 SDK U-Boot 应用 [patch-bootcmd.py](../boards/rk3588/uboot/patch-bootcmd.py)（将扫描命令改为 `bootflow scan -b ${devtype}${devnum}:<userdata_part>;`，不加 `-H` 以便 `bootdev_hunt("mmc0")` 初始化 MMC 同时跳过 USB/NVMe/网络探测）与 [patch-bootdev.py](../boards/rk3588/uboot/patch-bootdev.py)（修复单分区扫描首次跳过 `fs_set_blk_dev_with_part()` 的上游缺陷）。
   - 默认路径无 `/boot/extlinux/extlinux.conf` 时直接回落到 `boot_fit` 加载 `boot` 分区里的 FIT 镜像；若需调试新内核，只需在 `userdata` 放入 `extlinux` 套件即可优先覆盖启动。
2. **`dracut` Initramfs 与整根 OverlayFS 组装**：
   - `49userdata-prep`（[module-setup.sh](../mkosi.extra/usr/lib/dracut/modules.d/49userdata-prep/module-setup.sh)、[userdata-overlay-generator.sh](../mkosi.extra/usr/lib/dracut/modules.d/49userdata-prep/userdata-overlay-generator.sh)、[parse-userdata.sh](../mkosi.extra/usr/lib/dracut/modules.d/49userdata-prep/parse-userdata.sh)、[00-userdata-prep.sh](../mkosi.extra/usr/lib/dracut/modules.d/49userdata-prep/00-userdata-prep.sh)）：在 `systemd` initrd 中生成单元依赖，等待 `systemd-udev-trigger.service` 与 `userdata` 设备就绪，核验 `blkid TYPE=ext4`（非 `ext4` 拒绝格式化），先执行 `e2fsck -p` 与 `resize2fs` 扩容，再交给 `50overlayroot` / `70overlayfs`。
   - `50overlayroot` + `70overlayfs`：只读挂载 EROFS `rootfs` 为下层，绑定 `userdata` 为上层，组装整根读写 `overlay` 挂载到 `/sysroot`，并在系统 `fstab` 将后备挂载点暴露为 `/var/lib/overlay-root`。
3. **Systemd 运行期与工业 / 桌面策略**：
   - [80-rk3588.preset](../mkosi.extra/usr/lib/systemd/system-preset/80-rk3588.preset) 启用 `gdm.service`、`NetworkManager.service`、`ssh.service`、`bsp-ssh-keygen.service` 与 `systemd-pstore.service`。
   - 网络由 `NetworkManager` 接管 Netplan（[01-network-manager-all.yaml](../mkosi.extra/etc/netplan/01-network-manager-all.yaml)）。
   - 工业健壮性与诊断配置：硬件看门狗（`RuntimeWatchdogSec=30s`）、持久化受限容量的 `journald`、`pstore`、`coredump` 与禁空闲自动休眠/息屏/自动锁屏。
   - 硬件加速层（`libmali-valhall-g610`、`librockchip-mpp1`、`librga2`、`librknnrt2`、`libv4l-rkmpp1`）为桌面合成器、Chromium 与 ROS 2 提供统一加速后端。

---

## 目录布局说明

| 路径 | 核心作用 |
| :--- | :--- |
| [Justfile](../Justfile)、[just/](../just/) | 模块化编排配方（工具链、镜像、启动、打包、加速、合规、Chromium、ROS 2、测试） |
| [Containerfile](../Containerfile)、[scripts/](../scripts/) | `rootfs-builder:local` 容器、公共辅助库 `lib.sh`、`licenses.py`、`release-manifest.py`、`check-docs.py` 与 `lint/` |
| [mkosi.conf](../mkosi.conf)、[mkosi.conf.d/](../mkosi.conf.d/)、[mkosi.profiles/](../mkosi.profiles/) | 发行版基础包清单、条件匹配片段、APT 屏蔽规则与 `desktop` / `server` / `ci-smoke` Profile |
| [mkosi.sandbox/](../mkosi.sandbox/)、[mkosi.skeleton/](../mkosi.skeleton/) | 构建沙箱 APT 源（`ubuntu-ports`）、屏蔽策略与 GPG 密钥环 |
| [mkosi.extra/](../mkosi.extra/)、[mkosi.finalize.d/](../mkosi.finalize.d/) | `49userdata-prep`、`systemd` 预设与 drop-in、`os-release` 定制、权限收敛与 `dracut` initrd 生成 |
| [overlays/lab/](../overlays/lab/) | 测试形态覆盖层（`LAB=1` 启用） |
| [packages/](../packages/) | 加速包、内核 `nfpm`、Chromium 封装与 ROS 2 `rkros` 打包规则 |
| [boards/rk3588/](../boards/rk3588/) | SDK 动态读取器、FIT 模板 `boot.its`、`cmdline.d/`、`extlinux.conf.in`、`seeds.conf` 与 U-Boot 补丁 |
| [compliance/](../compliance/) | 专有二进制包登记表 |
| [tests/](../tests/) | 单元测试、`systemd-nspawn` 启动冒烟与 RK3588 真机分域验收脚本 |
| [docs/](README.md) & `.github/` | 全中文技术文档中心与三层 GitHub Actions 自动化工作流 |
