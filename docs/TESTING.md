# 测试手册

PraxOS 采用借鉴自 `lxc/incus-os`、`qualcomm/qbox`、`nspawn/mkosi-definitions`、Debian Reproducible Builds、Ubuntu Checkbox、Linaro Shift-Left 与 Red Hat/SUSE 镜像门禁的**四层自动化测试体系**。所有本地测试与 GitHub Actions CI 使用同一套仓内脚本，实现**本地与 CI 同构（Shift-Left Parity）**。

---

## 四层测试总览

| 层级 | 触发方式 | 所需环境 | 核心覆盖范围 |
| :--- | :--- | :--- | :--- |
| **L1 静态检查与文档校验** | `just lint` / `just test-docs` | 无 SDK、无网络、仅 bash + Python 3.12 | 防泄漏门禁、Shell 语法/ShellCheck、Python 编译/Ruff、配置文件/YAML/工作流安全、本地 Markdown 断链与中文锚点 |
| **L2 单元测试（正/负向）** | `just test-unit` | 无 SDK、无网络、Python 标准库 `unittest` | `lib.sh`、`common.sh`、U-Boot 补丁、`licenses.py`、`accel.py`、`49userdata-prep`、`release-manifest.py`、仓库不变量 |
| **L3 ARM64 容器启动冒烟** | `just test-smoke` / `smoke-arm64.yml` | ARM64 Linux（如 `ubuntu-24.04-arm`）+ `erofs-utils` + `systemd-container` | 无 SDK `ci-smoke` 构建、EROFS LZ4 与可复现 SHA256、`licenses.tsv`、`systemd-nspawn` 真实启动与 `logind` 会话 |
| **L4 SDK 产物门禁与真机回归** | `just check` / `just test-dut` | 完整 SDK（产物门禁） / RK3588 目标板（HIL） | `check-image`、`check-boot`、`check-accel`、`check-pack`、`check-licenses`、`uboot-check` 与板端 Checkbox 分域验收 |

日常提交前一键运行 L1 + L2（通常耗时不到 2 秒）：

```bash
./.tools/bin/just test
```

---

## L1：静态门禁与文档断链检查

### 1. `just lint`

依次运行 `scripts/lint/` 下 4 个脚本：

- **`hygiene.sh`**：扫描所有 `git ls-files` 受控文件与文件名，拦截厂商板名、硬编码宿主机路径、内网 IP、私钥/令牌、误提交的二进制产物（`.deb`/`.img`/`.tar` 等）、CRLF 行尾以及缺失 `#!`/`+x` 的可执行脚本。
- **`shellcheck.sh`**：对所有仓库脚本执行 `bash -n` / `sh -n` 语法检查；若检测到可用的 `shellcheck`，执行 `-S warning` 扫描（CI 中通过 `REQUIRE_SHELLCHECK=1` 强制开启）。
- **`python.sh`**：对所有受控 `.py` 文件执行 `python3 -m py_compile`；若安装 `ruff`（CI 中通过 `REQUIRE_RUFF=1` 强制开启），运行 `ruff check`。
- **`configs.sh`**：校验 `just --summary`、`packages.toml`、`trial-install.json`、`seeds.conf`、`proprietary-packages.txt`、`cmdline.d/*.conf`（禁含独立 `ro`）、`mkosi` 配置语法、全部 `nfpm.yaml` 模板，以及 GitHub Actions 工作流的 `${{ ... }}` 表达式防注入规则与 `actionlint`。

### 2. 本地文档断链校验器（`scripts/check-docs.py`）

执行：

```bash
./.tools/bin/just test-docs
# 或指定目录：
python3 scripts/check-docs.py --root /path/to/rootfs
```

- **检查范围**：根目录 `README.md`、`CONTRIBUTING.md`、`SECURITY.md`，以及 `docs/`、`tests/` 下的所有 Markdown 文件（自动跳过 `.git`、`.tools`、`.work`、`out`、`mkosi.*`）。
- **校验内容**：行内链接 `[text](dest)`、图片 `![alt](dest)` 与引用式链接；忽略围栏代码块和行内代码；强制本地路径位于仓库根目录内且**每一级路径大小写精确匹配**；校验同页及跨页 `#anchor` 标题锚点（兼容中文字符与重名标题 `-1`/`-2` 后缀）。
- **边界与限制**：本工具仅使用 Python 标准库，只读不写且不访问网络；所有 `http://`/`https://` 外部链接仅计数跳过、不发起在线抓取。退出码 `0` 表示未在支持范围内发现断链，`1` 表示发现断链，`2` 表示输入错误。

---

## L2：单元测试（`tests/unit/`）

8 个测试模块零第三方 Python 依赖，直接覆盖仓库核心逻辑与**负向故障边界**：

| 测试文件 | 核心测试内容 |
| :--- | :--- |
| `test_lib_sh.py` | `env_pairs` / `env_get`、变量覆盖顺序（默认 < 环境变量 < 命令行）、未知变量/非法格式拒绝、`offline` 断网模式 |
| `test_board_common.py` | `parameter.txt` 解析与 `boot` 64→128 MiB 扩容（幂等、`userdata` 起点不变）、分区空洞/空间不足/缩小拒绝、`board_cmdline`、`bootargs_has_ro` |
| `test_uboot_patches.py` | `patch-bootcmd.py` 与 `patch-bootdev.py` 单命中改写、去 `-H`、保留 `boot_fit`、幂等性、0/多命中安全失败且不改写原文件 |
| `test_licenses.py` | `read_in_tree` 树内符号链接安全解析与环路拦截、专有包/未知版权识别、合成 `.deb` 校验与 `licenses.tsv` 行数/表头核对 |
| `test_accel.py` | AArch64 ELF 识别、`depends`/`depend_problems` 依赖覆盖校验、`notice_text` 提取、`packages.toml` 与 `.control`/`.install`/`trial-install.json` 一致性 |
| `test_dracut_userdata_prep.py` | `userdata-overlay-generator` systemd drop-in 生成、`parse-userdata`、非 `ext4` 拒绝格式化、`/run/userdata-prep.done` 幂等与 `e2fsck >= 4` 阻断 |
| `test_release_manifest.py` | `scripts/release-manifest.py` 输出确定性 JSON、`SHA256SUMS`、专有包/未知许可证统计与空目录报错 |
| `test_repo_invariants.py` | `10-os-release`、`15-permissions`、`10-excluded.pref` 同步性、工业与桌面策略配置、`Justfile` 宿主机边界、`nfpm.yaml` 模板与 `check-docs.py` 自测 |

---

## L3：ARM64 `systemd-nspawn` 启动冒烟（`tests/ci/boot-check.sh`）

针对无 SDK 依赖的 `ci-smoke` 镜像执行真实容器化系统启动验证（详见 [CI/CD 自动化指南](CI.md)）：

```bash
sudo ./.tools/bin/just test-smoke
# 或显式传参：
sudo tests/ci/boot-check.sh out/image/rootfs.tar out/release/rootfs.img out/image/rootfs.manifest
```

验收流程包含五个阶段：
1. **EROFS 与可复现性**：`fsck.erofs`、`dump.erofs` 确认 LZ4 与 `/`/`mount`/`login`/`shadow` 属主；以 `SOURCE_DATE_EPOCH=0` 二次执行 `mkfs.erofs --tar=f -zlz4 -T 0` 比对 SHA256 逐字节一致。
2. **首启纯净度与配置契约**：无禁装包、无残留 SSH 主机密钥、`/etc/machine-id` 未预生成、无 `/var/cache/apt/archives/*.deb`、`/tmp` 为空、`/etc/os-release` 与 `/etc/fstab` 符合约定。
3. **合规清单生成与校验**：现场运行 `scripts/licenses.py --output` 与 `--check`。
4. **`systemd-nspawn --boot` 状态轮询**：以条件轮询代替硬编码 `sleep`，等待 `is-system-running --wait` 到达 `running`（失败时自动转储 `list-jobs`、失败单元 `status` 与 `journalctl`）。
5. **首启服务与登录会话**：验证 `bsp-ssh-keygen.service` 生成主机密钥、`ssh.service`/`NetworkManager.service` 处于 `active`，并通过 `machinectl shell` 核验 `root` 与新建普通用户均获得完整的 `XDG_SESSION_ID`、`XDG_RUNTIME_DIR`、`DBUS_SESSION_BUS_ADDRESS` 与用户级 `systemd`。

---

## L4：SDK 产物门禁与真机分域验收

### 1. SDK 构建后离线校验

```bash
./.tools/bin/just check
./.tools/bin/just uboot-check      # 若使用 UBOOT=new
./.tools/bin/just release-manifest # 生成 out/release/build-info.json 与 SHA256SUMS
```

### 2. RK3588 真机自动化验收（`tests/dut/verify-target.sh`）

可通过 `just test-dut` 经 SSH 远端流式执行，或在板端直接运行，按分域输出 `PASS` / `FAIL` / `SKIP`（支持 `--json` 供 CI 归档）：

```bash
# 远端验收 FIT 桌面版
./.tools/bin/just test-dut HOST=<target-ip> MODE=fit BOOT_REV=1 CHECK_DESKTOP=1

# 板端验收 extlinux + Chromium + ROS 2 并输出 JSON
bash tests/dut/verify-target.sh --mode=extlinux --check-desktop --check-chromium --check-robot --json
```

检查域包括：`[boot]`（cmdline 契约与启动来源标记）、`[storage]`（`/` 为 `overlay` 且 `userdata` `ext4` 已扩容）、`[systemd]`（零失败单元与启动耗时）、`[industrial]`（看门狗/持久日志/pstore/coredump/防休眠）、`[graphics]`（DRI 节点与 Mali EGL 非 `llvmpipe`）、`[media]`（`/dev/mpp_service`、`/dev/rga`、`libv4l-rkmpp.so`）、`[npu]` 以及可选 `[desktop]`、`[browser]`、`[robot]`。
