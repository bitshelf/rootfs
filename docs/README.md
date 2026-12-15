# PraxOS 文档中心

本目录包含 PraxOS（`rk3588` Ubuntu 26.04 LTS 声明式系统构建仓库）的全套技术文档，涵盖架构设计、日常构建、四层自动化测试、CI/CD 流水线、硬件烧录验收、加速组件、许可合规、架构决策与演进路线。

## 文档索引

| 文档 | 内容简介 |
| :--- | :--- |
| [系统架构（ARCHITECTURE.md）](ARCHITECTURE.md) | EROFS 只读根 + `userdata` OverlayFS 拓扑、U-Boot 单分区扫描、`49userdata-prep` 启动流程与全仓目录职责 |
| [构建指南（BUILD.md）](BUILD.md) | 宿主机先决条件、工具链引导、构建/校验/测试全配方表、可选开关与 SDK 修改隔离规则 |
| [测试手册（TESTING.md）](TESTING.md) | 四层自动化测试体系（静态门禁、文档校验、Python 单元测试、ARM64 `nspawn` 冒烟、真机分域验收） |
| [CI/CD 自动化指南（CI.md）](CI.md) | 托管 CI、原生 ARM64 冒烟、自托管 SDK 发布（`build-info.json` + `SHA256SUMS`）与夜间回归配置 |
| [烧录与真机验证（FLASH-AND-TEST.md）](FLASH-AND-TEST.md) | Loader/Maskrom 烧录、`extlinux` 覆盖切换、实测数据对比、硬件支持矩阵、恢复出厂与排障速查表 |
| [硬件加速与扩展栈（ACCEL.md）](ACCEL.md) | Mali G610 / Mesa 动态链接共存、MPP/RGA/RKNN2/libv4l-rkmpp、Chromium 硬解与 ROS 2 Lyrical |
| [许可证与合规（COMPLIANCE.md）](COMPLIANCE.md) | Apache-2.0 仓库许可边界、`licenses.tsv` 生成与校对、专有运行库清单与固件出货核查清单 |
| [设计决策记录（DECISIONS.md）](DECISIONS.md) | 关键架构与工程权衡（ADR 1–10），含上游参考项目的采纳与避坑决策 |
| [路线图（ROADMAP.md）](ROADMAP.md) | 当前里程碑交付成果与后续阶段规划 |

## 相关根目录文档

- [项目首页（README.md）](../README.md) — 快速开始与参数速查
- [贡献指南（CONTRIBUTING.md）](../CONTRIBUTING.md) — 命名/防泄漏红线、提交流程与扩展方法
- [安全政策（SECURITY.md）](../SECURITY.md) — 私密漏洞披露与安全范围说明
