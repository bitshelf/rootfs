# 许可证与合规指南

## 合规治理模型

1. **纯声明式仓库（Apache-2.0）**：
   本仓库采用 [Apache-2.0](../LICENSE) 协议发布，边界声明见 [NOTICE](../NOTICE)。仓库内仅存放声明式构建配方、配置树、`nfpm`/`dpkg` 打包规格、测试与 CI 脚本；任何专有厂商二进制、内核镜像、Chromium 二进制或编译后的 `.deb` 产物**均不入库**。
2. **逐包许可证清单（`just licenses`）**：
   每次构建均通过 [licenses.py](../scripts/licenses.py) 生成制表符分隔的 `out/release/licenses.tsv`，覆盖镜像树（`/var/lib/dpkg/status` + `/usr/share/doc/<pkg>/copyright`）与 `mkosi.packages/` 本地包去重后的完整并集，固定包含以下 6 列：
   - `package`
   - `version`
   - `architecture`
   - `license`
   - `source`
   - `proprietary_binary`（`yes` / `no` / `unknown`）
3. **显式专有包登记表**：
   含闭源或厂商授权限制的二进制包显式登记在 [proprietary-packages.txt](../compliance/proprietary-packages.txt)（如 `libmali-valhall-g610`、`librknnrt2`、`librknnrt-dev`、`rkros-accel`），与版权文件中的专有声明交叉核对。
4. **包内 `copyright` 强制保障**：
   - `packages/accel/accel.py` 生成的每一个加速包均包含来自上游/SDK 头文件或模板（[copyright.in](../packages/accel/rknpu2/copyright.in)）的 `/usr/share/doc/<pkg>/copyright`。
   - `linux-image-rk3588`、`chromium`、`bsp-ros2`、`bsp-robot` 与 `rkros-accel` 同样在构建时自动嵌入对应的 `copyright` 文件。

---

## 自动化合规门禁

- `just licenses`：产出全包清单 `out/release/licenses.tsv`。
- `just check-licenses`：校验固定表头、非空字段及与目标树 + 本地包 1:1 行数一致性。
- `just check-accel`：核对加速 `.deb` 中均带 `/usr/share/doc/<pkg>/copyright`。
- `just release-manifest`：通过 [release-manifest.py](../scripts/release-manifest.py) 汇总输出 `out/release/build-info.json`（含 `packages_total`、`proprietary_packages` 列表与 `unknown_license_count` 统计）和 `SHA256SUMS`。
- `smoke-arm64.yml` 与 `release.yml`：每次构建自动生成并归档 `licenses.tsv` 供审计追溯。

---

## 固件出货与分发核对清单

1. 核对 `out/release/licenses.tsv` 中 `proprietary_binary=yes` 条目，确认符合芯片厂商再分发授权条款，并尽量将 `unknown` 数量维持在预期基线内。
2. 将每次随设备出货的 `update-*.img` 与对应的 `out/release/licenses.tsv`、`out/release/build-info.json`、`out/release/SHA256SUMS` 成套归档。
3. 对镜像中包含的 GPL/LGPL 组件（Linux 内核、U-Boot、`systemd`、`gcc` 运行时等），保留对应发行版本/SDK commit 记录，以满足源码提供（Written Offer）及开源合规义务；面向商业分发时应遵守 Ubuntu 商标使用规范（通过 `BRAND_NAME` 与 `10-os-release` 独立标识自有系统名称）。
