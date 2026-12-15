# 构建指南

## 先决条件

- **宿主机**：`x86_64` Linux，安装 `docker` 并启用 `qemu-aarch64` `binfmt_misc`（带 `F` 标志，支持透明执行 `linux/arm64` 容器）。
- **网络条件**：首次引导需要访问网络以拉取容器底包、`uv`/`mkosi`/`nfpm` 与 Ubuntu `resolute`（`ubuntu-ports`）软件包；缓存就位后可传入 `OFFLINE=1` 断网复现。
- **芯片 SDK**：已准备好的 Rockchip Linux 6.12 SDK 目录，通过 `SDK_ROOT` 传入（默认取仓库上级目录，可经 `.env` 或命令行参数覆盖）。
- **可选 Chromium（`ENABLE_CHROMIUM=1`）**：已备好的 Chromium 源码树（`CHROMIUM_SRC`）及交叉编译容器镜像（`CHROMIUM_IMAGE`），或已编译输出目录（`CHROMIUM_OUT`）。
- **可选机器人栈（`ENABLE_ROBOT=1`）**：机器人 SDK 根目录（`ROBOT_SDK_ROOT`），需包含 `robot/rkros/src` 与 `robot/docs/software/LICENSE`。

---

## 快速开始

在仓库根目录下使用 `./.tools/bin/just`（若系统未预装 `just`，参见 [README.md](../README.md#环境要求)）：

### 1. 本机参数配置（可选）
复制 `.env.example` 为 `.env` 并按本机环境填入 `SDK_ROOT`、`ROBOT_SDK_ROOT`、`BRAND_NAME`、`LAB_SSH_PUBKEY` 或代理配置。**`.env` 已被 `.gitignore` 忽略，切勿提交。**

如需临时覆盖 `mkosi` 参数（如更换本地源），可创建 `mkosi.local.conf`（同样被 git 忽略）。

### 2. 引导工具链与构建容器
```bash
./.tools/bin/just tools
./.tools/bin/just builder
# 如在非镜像站网络（如 GitHub Actions）构建容器，可覆盖底包与 APT 源：
# ./.tools/bin/just builder BASE=ubuntu:26.04 APT_MIRROR=http://archive.ubuntu.com/ubuntu
```

### 3. 核对板级事实与 `mkosi` 配置
```bash
./.tools/bin/just sdk-info
./.tools/bin/just summary
```

### 4. 一条龙端到端构建
```bash
# 基础桌面镜像
./.tools/bin/just all LAB=1

# 或启用 Chromium 与 ROS 2 Lyrical + rkros 硬件加速
./.tools/bin/just accel-debs
./.tools/bin/just kernel-deb
./.tools/bin/just chromium-deb CHROMIUM_SRC=/path/to/chromium/src
./.tools/bin/just robot-debs ROBOT_SDK_ROOT=/path/to/robot-sdk
./.tools/bin/just rebuild LAB=1 ENABLE_CHROMIUM=1 ENABLE_ROBOT=1
```

### 5. 运行构建产物校验与离线测试门禁
```bash
./.tools/bin/just check
./.tools/bin/just test
./.tools/bin/just release-manifest LAB=1
```

---

## 常用配方一览

执行 `./.tools/bin/just --list` 可查看全部配方及分组：

| 配方 | 用途 |
| :--- | :--- |
| `just tools [OFFLINE=1]` | 在 `.tools/` 下幂等安装版本钉死的 `uv`、`Python`、`mkosi`、`just` |
| `just builder [OFFLINE=1] [BASE=...] [APT_MIRROR=...]` | 按宿主 UID/GID 与指纹构建 `rootfs-builder:local` 构建容器 |
| `just accel-debs [ONLY=...]` | 交叉编译或重打包 Mali、MPP、RGA、RKNN2、`libv4l-rkmpp` `.deb` |
| `just check-accel [OFFLINE=1]` | 校验加速 `.deb`，并在干净 arm64 容器内验证与 `gnome-core`/Mesa 共存升级 |
| `just kernel-deb` | 将 SDK 内核 `Image`、模块列表与配置打成 `linux-image-rk3588` `.deb` |
| `just chromium-deb` | 在 `x86_64` 交叉编译（或复用 `CHROMIUM_OUT`）并封装 ARM64 Chromium `.deb` |
| `just robot-debs` | 在 arm64 容器（`resolute` + ROS 2 Lyrical）编译 `rkros` 并产出机器人 `.deb` |
| `just sdk-prepare` | 幂等清理 SDK DTS `chosen/bootargs` 根参数并将 `parameter.txt` 的 `boot` 扩至 128 MiB |
| `just image [LAB=1] [ENABLE_CHROMIUM=1] [ENABLE_ROBOT=1]` | 构建桌面根文件系统并直接从 `rootfs.tar` 生成 `out/release/rootfs.img`（EROFS LZ4） |
| `just bootimg [REV=1\|2]` | 组装 128 MiB `out/release/boot-r<REV>.img`（FIT：`fdt` + `kernel` + `ramdisk` + `resource`） |
| `just uboot` / `just uboot-baseline` / `just uboot-check` | 打上单分区 `bootflow` 补丁重编 U-Boot，并核对基线可复现性与源码改动范围 |
| `just pack [BOOT_REV=1\|2] [UBOOT=stock\|new]` | 生成 `oem.img`、`userdata.img` 种子并打成整包 `out/release/update-*.img` |
| `just extlinux-kit` | 在 `out/extlinux/boot/` 生成可用于 `userdata` 调试覆盖的启动套件 |
| `just licenses` / `just check-licenses` | 生成 `out/release/licenses.tsv` 并核对全包覆盖率 |
| `just release-manifest` | 生成 `out/release/build-info.json` 与 `SHA256SUMS` 发布溯源清单 |
| `just check` | 汇总运行 `licenses`、`check-image`、`check-boot`、`check-accel`、`check-pack`、`check-licenses` |
| `just test` / `just lint` / `just test-docs` / `just test-unit` | 离线运行静态门禁、本地文档断链校验与 Python 单元测试（无需 SDK） |
| `just test-smoke` / `just test-dut HOST=...` | 运行 ARM64 `systemd-nspawn` 启动冒烟与 RK3588 真机分域验收 |

---

## SDK 修改隔离与构建卫生原则

- **留底与幂等修改**：`just sdk-prepare` 与 `just uboot` 首次运行均会在 `out/sdk/` 保存原文件备份（`board.dts.orig`、`parameter.txt.orig`、`uboot-board.h.orig`、`bootdev-uclass.c.orig`），所有改写均可重复执行且只针对目标行。
- **保留真实权限与属主**：`just image` 通过 `in-container-root`（UID 0 + Docker 命名卷 `rootfs-mkosi-cache`）执行 `mkosi Format=tar`，由 `mkfs.erofs --tar=f` 直接压成 EROFS 以精确保留 `0:0`、`0:42`（shadow）、`gdm` 用户及 `4755` SUID 位；同时在宿主机侧解压只读检视树到 `out/image/rootfs/` 并在退出时 `chown` 归还宿主用户。
- **临时链接安全恢复**：`just pack` 通过 `EXIT` trap 临时替换 SDK `output/firmware/` 符号链接完成 `updateimg` 打包后无条件恢复原链接。
- **干净的版本控制边界**：`mkosi.packages/`、`out/`、`.work/`、`.tools/` 与 `.env` 全部列入 `.gitignore`，配合 `scripts/lint/hygiene.sh` 确保二进制产物与本机配置永不进入仓库。
