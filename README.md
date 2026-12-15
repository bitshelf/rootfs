# PraxOS
> **PraxOS** 取意“知行合一”——由 **Praxis**（践行 / 行）与 **Logos**（理性 / 知）组合而成。

仓库基于 [`mkosi`](https://github.com/systemd/mkosi) 与 [`just`](https://github.com/casey/just) 取代传统脚本式根文件系统拼装，构建 **只读 EROFS 根文件系统 + `userdata` 分区整根 OverlayFS 持久化结构**，并输出 FIT 启动镜像与整机 `update.img` 烧录发布件。

---

## 环境要求

- **构建宿主机**：`x86_64` Linux，安装 `docker` 并启用 `qemu-aarch64` `binfmt_misc`（带 `F` 标志，支持直接运行 `linux/arm64` 容器）。
- **网络与镜像**：首次引导需要拉取容器底包、`uv`/`mkosi`/`nfpm` 与 Ubuntu `resolute`（`ubuntu-ports`）软件包；缓存就位后可加 `OFFLINE=1` 断网复现。

> 宿主机若未全局安装 `just`，可按 [Justfile](Justfile) 顶部 `just_url` 与 `just_sha256` 取回放入 `.tools/bin/just`，后续通过 `./.tools/bin/just` 调用。

---

## 快速开始

在仓库根目录下执行：

```bash
# 1. （可选）准备本机参数模板，.env 已被 git 忽略，切勿提交
cp .env.example .env

# 2. 引导钉死版本的本地工具链与 rootfs-builder 容器
./.tools/bin/just tools
./.tools/bin/just builder

# 3. 核对从 SDK 读取的板级事实与 mkosi 配置解析结果
./.tools/bin/just sdk-info
./.tools/bin/just summary

# 4. 一条龙构建（桌面镜像 + 加速包 + 内核包 + FIT + 整包 update.img）
./.tools/bin/just all LAB=1

# 5. 运行全部构建产物校验与离线代码/文档/单元测试
./.tools/bin/just check
./.tools/bin/just test
```

仅修改了 rootfs 配置而 `.deb` 未变时，使用增量重建后半段：

```bash
./.tools/bin/just rebuild LAB=1
```

---

## 构建形态与核心参数矩阵

| 变量 / Profile                    | 默认值                               | 说明                                                         |
| :------------------------------ | :-------------------------------- | :--------------------------------------------------------- |
| `SDK_ROOT`                      | `../`（仓库上级目录）                     | Rockchip Linux SDK 根目录                                     |
| `ROBOT_SDK_ROOT`                | 空                                 | 启用 `ENABLE_ROBOT=1` 时的机器人 SDK 根目录                          |
| `BRAND_NAME`                    | `PraxOS`                          | 写入 `/etc/os-release` 的品牌名称                                 |
| `LAB`                           | `0`                               | 设为 `1` 时叠加 `overlays/lab/`（串口免密、root SSH、`LAB_SSH_PUBKEY`） |
| `BOOT_REV`                      | `1`                               | FIT 启动镜像修订号（写入 `boot-r<REV>.img` 及 `bootimg=<REV>` 标记）     |
| `UBOOT`                         | `stock`                           | 打包选用的 U-Boot：`stock`（原厂留存）或 `new`（单分区 `bootflow` 补丁版）      |
| `ENABLE_CHROMIUM`               | `0`                               | 设为 `1` 时装入 V4L2/RKMPP 硬解 ARM64 Chromium                    |
| `ENABLE_ROBOT`                  | `0`                               | 设为 `1` 时装入 ROS 2 Lyrical + `rkros-accel`                   |
| `BASE` / `APT_MIRROR`           | `docker.m.daocloud.io/...` / TUNA | 构建容器底包与 APT 镜像源（CI 等环境可切 `ubuntu:26.04` 与官方源）              |
| `--profile= --profile=ci-smoke` | —                                 | 无 SDK 依赖的 CI 最小系统冒烟形态，供 `systemd-nspawn` 启动测试使用            |

---

## 文档导航

完整索引见 [文档总览（docs/README.md）](docs/README.md)：

- [系统架构（docs/ARCHITECTURE.md）](docs/ARCHITECTURE.md) — 存储拓扑、启动链路、dracut + OverlayFS 与目录设计
- [构建指南（docs/BUILD.md）](docs/BUILD.md) — 工具链引导、全量/可选构建配方与 SDK 卫生规则
- [测试手册（docs/TESTING.md）](docs/TESTING.md) — 四层自动化测试、文档断链校验、冒烟与真机验收
- [CI/CD 自动化指南（docs/CI.md）](docs/CI.md) — GitHub 托管流、ARM64 原生冒烟、自托管 SDK 发布与夜间回归
- [烧录与真机验证（docs/FLASH-AND-TEST.md）](docs/FLASH-AND-TEST.md) — 烧录步骤、实测对比数据、硬件矩阵、恢复出厂与排障速查
- [硬件加速与扩展栈（docs/ACCEL.md）](docs/ACCEL.md) — Mali/Mesa 共存、VPU/RGA/NPU、Chromium 与 ROS 2 Lyrical
- [许可证与合规（docs/COMPLIANCE.md）](docs/COMPLIANCE.md) — Apache-2.0 边界、逐包清单与出货核对表
- [设计决策记录（docs/DECISIONS.md）](docs/DECISIONS.md) — 关键工程权衡（ADR 1–10）
- [路线图（docs/ROADMAP.md）](docs/ROADMAP.md) — 已完成里程碑与后续演进方向
- [贡献指南（CONTRIBUTING.md）](CONTRIBUTING.md) · [安全政策（SECURITY.md）](SECURITY.md)
