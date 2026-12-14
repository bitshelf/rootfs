# PraxOS（rk3588 rootfs）

> **PraxOS** 取意王阳明“知行合一”——由 **Praxis**（践行 / 行）与 **Logos**（理性 / 知）组合而成。

PraxOS 是面向 `rk3588` 平台的 Ubuntu 26.04 LTS（`resolute`, arm64）可复现系统构建仓库：基于 `mkosi` 构建只读 EROFS 根文件系统与 OverlayFS 持久化结构，并打包为可烧录发布件。
板级事实（defconfig、DTB、分区表）在构建时从 SDK 动态读取，切换 SDK 只需调整 `SDK_ROOT`。

- 工具链：`just tools`（版本钉死在 `Justfile` 顶部；已就位不下载，`just tools OFFLINE=1` 断网复跑）
- 构建：`just builder` 建构建容器 → `just all`（默认 `BRAND_NAME="PraxOS"`，可经环境变量覆盖）；deb 没变时 `just rebuild`。配方一览 `just --list`
- 入口是 `.tools/bin/just`；宿主机没有 `just` 时按 `Justfile` 顶部 `just_url`/`just_sha256` 手工取一份放进去
- 详细文档见 `docs/`
