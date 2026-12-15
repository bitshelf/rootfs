# 架构与设计决策记录（ADR）

## ADR 1：在包清单与 APT 屏蔽策略中显式保留 `netplan.io`、`whoopsie-preferences` 与 `login`
- **背景**：早期精简镜像屏蔽了 `netplan.io` 与 `whoopsie-preferences`，且 Ubuntu 26.04 取消了 `login` 包的 `Essential: yes` 属性；但 `network-manager` 硬依赖 `netplan.io`，`gnome-control-center` 硬依赖 `whoopsie-preferences`，串口/本地登录依赖 `/bin/login`。
- **决策**：在 [10-excluded.pref](../mkosi.extra/etc/apt/preferences.d/10-excluded.pref) 中放行 `netplan.io`（通过 `01-network-manager-all.yaml` 交由 `NetworkManager` 渲染）与 `whoopsie-preferences`（仅精确屏蔽 `whoopsie` 守护进程），并在 [mkosi.conf](../mkosi.conf) 中显式安装 `login`。

## ADR 2：最小化 `49userdata-prep` Dracut 模块取代重写 `50overlayroot` / `70overlayfs`
- **背景**：`userdata` 出厂为 256 MiB `ext4` 种子镜像，必须在挂载 `/sysroot` OverlayFS 之前完成 `e2fsck -p` 与 `resize2fs` 扩容；而 systemd initrd 中缺乏显式 `.device` 排序会导致 `dracut-pre-mount` 抢跑，使 `70overlayfs` 退化挂载到 `tmpfs`。
- **决策**：保留 Ubuntu 上游 `50overlayroot` 与 `70overlayfs` 不变，仅插入轻量 `49userdata-prep` 模块（`userdata-overlay-generator.sh` 注入设备与 `systemd-udev-trigger.service` 排序，`parse-userdata.sh` 等待设备，`00-userdata-prep.sh` 校验 `blkid TYPE=ext4` 且**拒绝格式化非 `ext4` 分区**后幂等扩容）。

## ADR 3：绝不覆盖发行版 Mesa 文件以集成 Mali GPU
- **背景**：直接替换 Mesa 所属的 `libgbm`/`libEGL`/`libGLESv2` 文件会引发 `dpkg` 文件冲突并破坏后续 `apt-get upgrade`。
- **决策**：将 `libmali-valhall-g610` 安装到隔离目录并通过 `/etc/ld.so.conf.d/` 优先解析，经 `just check-accel` 在升级 Mesa 前后自动验证。

## ADR 4：U-Boot `userdata` 单分区 `bootflow` 扫描 + `boot_fit` 回落
- **背景**：默认全总线扫描会探测 USB/NVMe/网络，导致 U-Boot 阶段耗时约 `9.67s`；且上游 `bootdev_find_in_blk()` 在 `BOOTFLOWIF_SINGLE_PARTITION` 时错误跳过 `fs_set_blk_dev_with_part()`，加 `-H` 又会跳过 `bootdev_hunt("mmc0")` 引发 `-EPERM`。
- **决策**：使用 [patch-bootcmd.py](../boards/rk3588/uboot/patch-bootcmd.py) 设为 `bootflow scan -b ${devtype}${devnum}:<part>;`（不加 `-H`）并配合 [patch-bootdev.py](../boards/rk3588/uboot/patch-bootdev.py) 修复单分区扫描挂载流程，U-Boot 启动阶段降至 **`~2.04s`**（整体提速 **29.6%**）。

## ADR 5：以 `mkosi Format=tar` + `mkfs.erofs --tar=f` 构建只读根文件系统
- **背景**：在无 `newuidmap` 的普通用户容器下直接 `Format=directory` 会导致所有 EROFS inode 属主变成宿主映射 UID（破坏 SUID `mount`、`chrome-sandbox`、`/etc/shadow` 等）。
- **决策**：`just image` 在 `in-container-root`（UID 0 + 命名卷缓存）生成 `rootfs.tar` 并通过 `mkfs.erofs --tar=f` 直接压成 `rootfs.img`，在 `just check-image` 中以 `dump.erofs` 校验关键 inode 属主，同时解压一份宿主用户可读树到 `out/image/rootfs/`。

## ADR 6：不重叠的 `nfpm` 树映射与显式 `@VAR@` 构建期渲染
- **背景**：`nfpm v2.49.2` 不直接展开 `contents[].src` 环境变量，且树安装目标与显式文件目标重叠会报错。
- **决策**：所有 `nfpm.yaml` 统一采用 `@...@` 占位符在 `.work/` 中经 `sed` 渲染后打包，并将目录树与单文件映射清晰分离。

## ADR 7：可选重量级扩展栈开关隔离（`ENABLE_CHROMIUM`、`ENABLE_ROBOT`、`LAB`）
- **背景**：Chromium（~210 MiB）与 ROS 2 + `rkros` 会显著拉长构建周期与包体积。
- **决策**：通过显式标志位隔离，保持核心桌面构建闭环轻快，同时支持单条命令组合扩展能力。

## ADR 8：禁用 GNOME/GDM 空闲自动休眠与降亮度（保留手动挂起）
- **背景**：`gdm.service` 登录界面及会话下 `gsd-power` 默认开启 `idle-dim=true` 与 15 分钟空闲休眠，串口/SSH 操作无法重置 Mutter 计时器且串口不能唤醒 BL31。
- **决策**：通过 `90-rk3588-power.gschema.override`、`80-rk3588-power` 与 `90-no-idle-suspend.conf` 仅关闭空闲自动休眠与空闲降亮度（`idle-dim=false`），保留手动 `systemctl suspend` 能力。

## ADR 9：禁用 GNOME/GDM 自动息屏与自动/手动锁屏
- **背景**：默认配置下系统会在 300 秒后自动息屏并在空闲或休眠唤醒时锁屏，不利于嵌入式工控与桌面展示设备持续运行。
- **决策**：在 [90-rk3588-screenlock.gschema.override](../mkosi.profiles/desktop/mkosi.extra/usr/share/glib-2.0/schemas/90-rk3588-screenlock.gschema.override) 与 GDM 配置中设置 `idle-delay=uint32 0`、`lock-enabled=false`、`ubuntu-lock-on-suspend=false` 与 `disable-lock-screen=true`，经 `18-gschemas.chroot` 严格编译并在 `just check-image` 强断言。

## ADR 10：无 SDK `ci-smoke` Profile、三层自动化 CI 与上游工程实践取舍
- **背景**：需要向 GitHub 公开仓库引入完备的测试、文档校验与 CI/CD 自动化，但 GitHub 托管 runner 没有芯片 SDK，且 Chromium/ROS 2 全量编译远超托管 runner 限制；同时参考了 `incus-os`、`mkosi-qcom`、`qbox`、`particleos`、`mkosi-definitions`、Ubuntu、Debian、Linaro、Bootlin、Advantech、Omarchy、Armbian、Collabora 与 Red Hat/SUSE 的实践。
- **决策**：
  1. **只增薄 Profile，不拆分叉配置**：通过 `[Match] Profiles=!ci-smoke` 与 `mkosi.profiles/ci-smoke/mkosi.conf` 共用主配置做真实 ARM64 `systemd-nspawn` 启动冒烟；引入 `scripts/check-docs.py`（纯标准库本地断链/中文锚点检查）、`scripts/release-manifest.py`（`build-info.json` + `SHA256SUMS`）、四层本地同构测试及 4 条最小权限安全工作流。
  2. **刻意避免的过度设计与上游踩坑点**：不引入 DCO/AI commit 拦截以保持协作流畅；不把多小时重型编译塞进托管 runner 撞 6h 超时；不写巨型 Bash 单体或 30+ 维护机器人工作流；不引入易抖动的 GUI/截图测试框架（`openQA`/无头强测 Wayland）；不在未接入自托管机前放开无人守护的夜间定时任务造成无意义红灯。
