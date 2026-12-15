# 贡献指南

欢迎参与 PraxOS（`rk3588` rootfs）的开发与完善。提交代码或文档前请仔细阅读以下工程约定与质量红线。

---

## 一、提交前必守红线（CI 强制拦截）

`scripts/lint/hygiene.sh` 会在每次本地 `just test` 与 GitHub PR 中扫描全部受控文件，以下事项**零容忍**：

1. **严禁板卡厂商名入仓**：任何文件名和文件内容不得出现具体开发板型号厂商标识（统一使用 `rk3588`）。带厂商名的板级事实必须在构建时从 `$SDK_ROOT/output/final.env` 动态读取。
2. **严禁本机路径、内网地址与凭据入仓**：不得提交含宿主机用户目录路径、私有内网 IP、SSH 密钥、Token 或个人 `.env` 文件。
3. **严禁二进制构建产物入仓**：`.deb`、`.img`、`.tar*`、`.zst`、`.qcow2`、`.raw` 等一律通过配方动态生成或从外部归档拉取，不得提交至 Git。
4. **文件格式与权限**：统一使用 UTF-8 编码与 LF 行尾（参见 [.editorconfig](.editorconfig)）；`scripts/lint/`、`tests/ci/`、`tests/dut/`、`mkosi.finalize.d/` 等可执行脚本必须带 `#!` 且具备 `+x` 权限。

---

## 二、开发流程与提交规范

1. **创建特性分支**：从 `main` 拉取分支（如 `feat/server-profile`、`test/dut-camera`、`docs/update-build`）。
2. **提交信息格式**：遵循 Conventional Commits（例如 `feat(image): ...`、`test(unit): ...`、`docs(ci): ...`、`fix(boot): ...`），按独立功能拆分原子提交，避免混杂无关修改或零碎修复提交。
3. **本地自检门禁**：提交前必须在仓库根目录通过全部离线门禁：
   ```bash
   ./.tools/bin/just test
   ```
   若修改了 `mkosi.conf`、`mkosi.conf.d/` 或 `mkosi.profiles/`，同时验证配置解析与 `ci-smoke` 隔离性：
   ```bash
   ./.tools/bin/mkosi summary >/dev/null
   ./.tools/bin/mkosi --profile=lab summary >/dev/null
   ./.tools/bin/mkosi --profile= --profile=ci-smoke summary >/dev/null
   ```
4. **文档同步更新**：新增或调整构建参数、配置、测试脚本时，同步更新 `README.md` 与对应 `docs/*.md`，并运行 `python3 scripts/check-docs.py` 确保零断链。

---

## 三、常见扩展指南

- **新增形态 Profile（例如 `mkosi.profiles/server/`）**：在 `mkosi.profiles/<name>/` 下放置 `mkosi.conf` 与可选 `mkosi.extra/`、`mkosi.finalize.d/`，在 `tests/unit/` 补齐基础包集合与配置断言，并在 `ci.yml` 的 `mkosi-config` 任务中增加 `mkosi --profile=<name> summary` 校验。
- **新增硬件加速包**：在 `packages/accel/<component>/` 添加 `.control`、`.install` 与 `packages.toml` 声明，明确 `copyright` 来源与专有标记，确保通过 `just check-accel` 的干净容器试装与 Mesa 升级验证。
- **新增 CI 工作流或改动现有工作流**：任何用户可控上下文（`github.event.*`、`inputs.*` 等）必须先经 `env:` 注入再在 `run:` 中双引号引用；坚持最小权限原则（默认 `contents: read`）与显式 `timeout-minutes`，并通过 `actionlint` 校验。

---

## 四、安全问题上报

如发现安全漏洞，请勿直接公开提 Issue 或 PR，参见 [安全政策（SECURITY.md）](SECURITY.md) 通过私密通道上报。
