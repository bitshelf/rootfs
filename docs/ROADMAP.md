# 路线图（Roadmap）

## 当前已完成里程碑

- **可复现声明式桌面构建闭环**：基于 `mkosi v27.1`、根容器 `Format=tar` + `mkfs.erofs --tar=f` 在隔离容器 `rootfs-builder:local` 中稳定产出 Ubuntu 26.04（`resolute`, arm64）GNOME 桌面系统。
- **不可变根与安全持久化**：LZ4 EROFS 只读根 + `49userdata-prep`（防误格式化校验与自动扩容）+ `overlayroot`/`70overlayfs` 整根读写叠加层。
- **完整硬件加速与扩展栈**：Mali G610（与 Mesa 无冲突共存且经 `just check-accel` 自动升级验证）、MPP、RGA、RKNN2、`libv4l-rkmpp1`、硬件解码 Chromium（`ENABLE_CHROMIUM=1`）以及 ROS 2 Lyrical + `rkros`（`ENABLE_ROBOT=1`）。
- **启动链优化与真机实测闭环**：128 MiB FIT `boot-r<REV>.img`、`userdata` `extlinux` 调试覆盖、U-Boot 单分区 `bootflow` 扫描补丁（冷启动 **25.45s → 17.91s，-29.6%**）与整包 `update.img` 打包。
- **测试、全中文文档与三层 CI/CD 自动化**：`Apache-2.0` + `NOTICE`、防泄漏/ShellCheck/Python/配置门禁、纯标准库文档断链校验、`tests/unit/` 单元测试、ARM64 `systemd-nspawn` 启动冒烟、RK3588 Checkbox 分域真机验收、`build-info.json`/`SHA256SUMS` 溯源清单及 GitHub Actions 全流水线。

---

## 后续演进方向

1. **Server / Headless 无桌面形态**：填充 `mkosi.profiles/server/`，复用公共内核、OverlayFS 与 NPU/MPP 运行时栈，面向边缘计算与工业网关场景去除 GNOME 依赖。
2. **A/B 双槽与原子 OTA 升级**：结合双 `boot` / `rootfs` 分区与 `systemd-sysupdate` / RAUC，实现断电可回退的原子固件升级并保留 `userdata` 持久化状态。
3. **OEM / 首次开机引导与终端桌面定制**：在 `mkosi.profiles/` 扩展面向商用设备的桌面首次引导、显示输出预设与自动部署钩子。
4. **扩展 NPU 与相机 ISP 管线**：将 RKNN Model Zoo 示例与 `rkaiq_3A_server` ISP 调优服务封装为可按需组合的模块化 `.deb`。
5. **自托管硬件在环（HIL）回归集群化**：将 RK3588 上电继电器、串口日志抓取与 `just test-dut --json` 接入实验室 `self-hosted` runner，形成每夜全自动真机回归看板。
