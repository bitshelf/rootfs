# 安全政策（Security Policy）

## 漏洞披露方式

如果您在本仓库（`bitshelf/rootfs` / PraxOS）中发现了安全漏洞，**请勿**在漏洞修复前通过公开 GitHub Issue、Pull Request 或公共讨论区直接披露细节。

请通过 GitHub 仓库的 **Security Advisories（私密漏洞报告）** 提交报告：

- 入口：<https://github.com/bitshelf/rootfs/security/advisories/new>

请在报告中尽量提供：

1. 受影响的组件、脚本路径或配置项（例如 `dracut` 模块、打包模板、GitHub Actions 工作流等）；
2. 复现步骤、触发条件或最小 PoC；
3. 潜在影响评估（权限提升、注入风险、镜像构建污染等）与建议修复思路。

## 安全范围说明

本仓库**属于安全边界内的范围**包括：

- 构建期脚本与打包逻辑（`Justfile`、`just/*.just`、`scripts/*`、`packages/accel/accel.py`）中的命令注入、路径穿越或权限缺陷；
- 目标系统运行时安全配置（`mkosi.extra/` 下的 `dracut` 模块、`systemd` 单元、SSH 首启密钥生成、`overlays/lab/` 隔离边界等）；
- GitHub Actions 工作流（`.github/workflows/*.yml`）中的权限最小化、Secrets 隔离与表达式注入防护。

**不在本仓库直接修复范围内的上游问题**：

- Ubuntu 上游发行版软件包的通用 CVE，以及芯片原厂 SDK 内核 / U-Boot / 专有运行库的漏洞，请同步对照构建产出的 `out/release/licenses.tsv` 与 `out/release/build-info.json` 追溯上游版本并安排升级或回移补丁。
