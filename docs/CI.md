# CI/CD 自动化指南

PraxOS 的 GitHub Actions 流水线采用**三层分层架构**设计：将快速的静态门禁与无 SDK ARM64 容器冒烟放在 GitHub 托管 runner 上执行，而将依赖芯片 SDK（及可选重型 Chromium/ROS 2 编译）的完整构建与 Tag 发布隔离到自托管（`self-hosted`）runner，避免重型编译在托管 runner 上撞超时或泄漏板级环境细节。

---

## 一、工作流总览

| 工作流文件 | 运行环境 | 触发时机 | 核心任务 |
| :--- | :--- | :--- | :--- |
| [ci.yml](../.github/workflows/ci.yml) | GitHub 托管 `ubuntu-24.04` | 每次 `push`（`main`）、`pull_request`、`workflow_dispatch` | `lint`（防泄漏/ShellCheck/Ruff/配置/`actionlint`/`hadolint`）、PR 差分 ShellCheck SARIF、`docs`、`unit-tests`、`mkosi-config`（3 种 Profile）、`builder-container` 冒烟、PR `dependency-review` |
| [smoke-arm64.yml](../.github/workflows/smoke-arm64.yml) | GitHub 原生 `ubuntu-24.04-arm` | 根文件系统/合规配置路径变更、每周日 `03:00 UTC`、`workflow_dispatch` | 使用官方 `ports.ubuntu.com` 构建 `--profile=ci-smoke`、生成 LZ4 EROFS、运行 `tests/ci/boot-check.sh` 真实 `systemd-nspawn` 启动验证并归档 `licenses.tsv` 与 `rootfs.manifest` |
| [release.yml](../.github/workflows/release.yml) | 自托管 `[self-hosted, linux, x64, rk3588-sdk]` | `v*` 标签推送、`workflow_dispatch` | `just tools` → `just builder` → `just all`（可选 `UBOOT=new` / Chromium / ROS 2）→ `just check` → `just test` → `just release-manifest` → 创建 GitHub Release |
| [nightly-sdk.yml](../.github/workflows/nightly-sdk.yml) | 自托管 `[self-hosted, linux, x64, rk3588-sdk]` | `workflow_dispatch` 或夜间定时（仅当仓库变量 `ENABLE_NIGHTLY_SDK == 'true'`） | SDK 全量构建 + `just check` + `just check-accel` + `just test` + 可选真机 `just test-dut` 硬件在环回归 |

---

## 二、安全与稳定性设计原则

1. **最小权限（Least Privilege）**：所有工作流顶层默认只赋予 `permissions: contents: read`，`actions/checkout` 均显式设置 `persist-credentials: false`；仅 `release.yml` 在发布 Release 时声明 `contents: write`。
2. **防命令注入**：任何不可信或外部上下文（`github.event.*`、`inputs.*`、`github.ref_name` 等）严禁直接内联进 `run:` 脚本，全部通过 `env:` 传递并在 Shell 中加双引号引用（由 `scripts/lint/configs.sh` 强制扫描）。
3. **超时与并发控制**：每个 Job 均设明确 `timeout-minutes` 防止失控挂起；`concurrency` 在 Pull Request 上自动取消过时运行。
4. **磁盘容量守卫**：`smoke-arm64.yml` 与 `release.yml` 构建前检查并打印可用磁盘空间，防止大镜像构建期间 runner 磁盘耗尽。
5. **零噪声保护**：在尚未接入自托管 runner 时，`nightly-sdk.yml` 的定时调度受 `vars.ENABLE_NIGHTLY_SDK == 'true'` 开关保护，`release.yml` 仅响应 `v*` Tag 或手动触发，不会因排队超时造成主干日常 PR 红灯。

---

## 三、搭建自托管 SDK Runner（用于发布与夜间回归）

当需要将本地构建机或实验室服务器接入 GitHub Actions 以启用 `release.yml` 与 `nightly-sdk.yml` 时，按以下步骤配置：

### 1. 宿主机环境准备
- 系统：`x86_64` Ubuntu 24.04+，已配置 Docker 与 `qemu-aarch64` `binfmt_misc`（带 `F` 标志）。
- 磁盘：建议至少保留 **50 GB** 以上可用空间（同时启用 Chromium/ROS 2 时建议 **120 GB+**）。
- 提前在构建机准备好芯片 SDK（以及可选的机器人 SDK / Chromium 源码或交叉构建输出目录）。

### 2. 注册 GitHub Runner
在仓库 **Settings → Actions → Runners → New self-hosted runner** 按指引注册，并赋予以下标签：

```text
self-hosted, linux, x64, rk3588-sdk
```

### 3. 配置仓库 Variables 与 Secrets
在仓库 **Settings → Secrets and variables → Actions** 配置：

| 类型 | 名称 | 必填 | 用途说明 |
| :--- | :--- | :--- | :--- |
| Variable | `SDK_ROOT` | 是 | 构建机上的芯片 SDK 绝对路径（runner 本地参数，**不要写进仓库**） |
| Variable | `ROBOT_SDK_ROOT` | 否 | 机器人 SDK 路径（启用 `ENABLE_ROBOT=1` 时使用） |
| Variable | `CHROMIUM_SRC` | 否 | Chromium 源码路径（启用 `ENABLE_CHROMIUM=1` 时使用） |
| Variable | `ENABLE_NIGHTLY_SDK` | 否 | 设为 `true` 后开启每日夜间定时构建与校验 |
| Variable | `DUT_HOST` | 否 | 目标 RK3588 测试板地址（配合夜间真机验收使用） |
| Variable | `DUT_USER` | 否 | 真机验收 SSH 用户名（默认 `root`） |
| Secret | `DUT_SSH_KEY` | 否 | 登录 `DUT_HOST` 的专用私钥（仅在 `test-dut` 步骤以 `0600` 临时文件使用并在 `always()` 中清理） |

---

## 四、Tag 自动发布与大文件处理说明

1. 推送语义化标签即可触发全量发布：
   ```bash
   git tag -a v0.1.0 -m "Release v0.1.0"
   git push origin v0.1.0
   ```
2. `release.yml` 会固化提交 SHA 与 `SOURCE_DATE_EPOCH`，运行 `just check`、`just test` 与 `just release-manifest`，生成 `build-info.json` 与 `SHA256SUMS`。
3. Release 默认附带元数据和校验文件（`build-info.json`、`SHA256SUMS`、`licenses.tsv`、`rootfs.manifest`）。完整的 `update-*.img`（通常 ~4 GB，超出 GitHub Release 单文件 2 GiB 限制）推荐分卷或推送至私有制品库 / 对象存储后与 `SHA256SUMS` 对应分发表核验。
