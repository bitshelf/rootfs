# rk3588 rootfs 构建入口。
# 版本号、下载地址、路径默认值只写在下面这一段（export 后各配方里以环境变量出现）。
# 领域配方在 just/<领域>.just，用 import 并入顶层，所以都按裸名调用：just image、just bootimg …

# —— 工具链版本与下载地址 ——
export uv_version := "0.13.15"
export uv_install_url := "https://astral.sh/uv/" + uv_version + "/install.sh"
export python_version := "3.12.16"
# Python 包从 GitHub 下载（经 .env 里的代理）。清华 TUNA 不镜像 python-build-standalone（实测 404），
# 所以这里留空；日后有可用镜像，填 UV_PYTHON_INSTALL_MIRROR 的值即可。
export python_mirror := ""
export mkosi_version := "27.1"
export mkosi_source := "git+https://github.com/systemd/mkosi.git@v" + mkosi_version
export just_version := "1.45.0"
export just_url := "https://github.com/casey/just/releases/download/" + just_version + "/just-" + just_version + "-x86_64-unknown-linux-musl.tar.gz"
# 取自官方 release 的 SHA256SUMS
export just_sha256 := "dc3f958aaf8c6506dd90426e9b03f86dd15e74a6467ee0e54929f750af3d9e49"
export nfpm_version := "2.49.2"
export nfpm_url := "https://github.com/goreleaser/nfpm/releases/download/v" + nfpm_version + "/nfpm_" + nfpm_version + "_Linux_x86_64.tar.gz"
# 取自官方 release 的 checksums.txt
export nfpm_sha256 := "494554fc9105c0bcea5c5e8e6cb9b4ac155ff5b22f27501c9e9e8d8803ca1c15"

# —— 路径默认值 ——
# SDK 根目录，环境变量 SDK_ROOT 可覆盖（默认取仓库上级目录，不写死开发机路径）。板级事实只在构建时从这里读。
export sdk_root := env("SDK_ROOT", parent_directory(justfile_directory()))
export robot_sdk_root := env("ROBOT_SDK_ROOT", "")
export brand_name := env("BRAND_NAME", "PraxOS")
export builder_image := "rootfs-builder:local"
# 构建容器的底包与 APT 源。Containerfile 里 ARG BASE/APT_MIRROR 的默认值与此相同，CI 可通过环境变量覆盖。
export base_image := env("BASE", "docker.m.daocloud.io/library/ubuntu:26.04")
export apt_mirror := env("APT_MIRROR", "http://mirrors.tuna.tsinghua.edu.cn/ubuntu")
export pypi_index := "https://pypi.tuna.tsinghua.edu.cn/simple"
# image 配方产出的解包根文件系统树；licenses 从这里读 dpkg 的 status 和各包 copyright
export image_tree := "out/image"
export packages_dir := "mkosi.packages"
export release_dir := "out/release"

import 'just/toolchain.just'
import 'just/image.just'
import 'just/boot.just'
import 'just/pack.just'
import 'just/accel.just'
import 'just/compliance.just'
import 'just/chromium.just'
import 'just/robot.just'
import 'just/test.just'

# 什么都不带时列出配方，避免误跑第一个配方
default:
    @just --list

# 变量：LAB=0|1（1 表示测试镜像，注入 .env 里的 LAB_SSH_PUBKEY）、BOOT_REV=1|2、UBOOT=stock|new、ENABLE_CHROMIUM=0|1、ENABLE_ROBOT=0|1
# 一条龙：deb → SDK 准备 → 镜像 → 启动镜像 → 分区种子 → 发布件。需改 SDK 的步骤在宿主机运行，其余进构建容器。
[group('构建')]
[positional-arguments]
all *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    vars LAB=0 BOOT_REV=1 UBOOT=stock ENABLE_CHROMIUM=0 ENABLE_ROBOT=0 -- "$@"
    cd "$REPO"
    for step in accel-debs kernel-deb; do
        echo "==> just $step"
        just in-container just "$step"
    done
    if [ "$ENABLE_ROBOT" = "1" ]; then
        echo "==> just robot-debs"
        just robot-debs
    fi
    echo "==> just sdk-prepare"
    just sdk-prepare
    if [ "$ENABLE_CHROMIUM" = "1" ]; then
        echo "==> just chromium-deb"
        just chromium-deb
    fi
    exec just rebuild "LAB=$LAB" "BOOT_REV=$BOOT_REV" "UBOOT=$UBOOT" \
        "ENABLE_CHROMIUM=$ENABLE_CHROMIUM" "ENABLE_ROBOT=$ENABLE_ROBOT"

# 变量同 all；BOOT_REV 传给 bootimg 的 REV（写哪个启动分区）
# deb 没变时只重建后半段：镜像 → 启动镜像 → 分区种子 → 发布件
[group('构建')]
[positional-arguments]
rebuild *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    vars LAB=0 BOOT_REV=1 UBOOT=stock ENABLE_CHROMIUM=0 ENABLE_ROBOT=0 -- "$@"
    cd "$REPO"
    echo "==> just image LAB=$LAB ENABLE_CHROMIUM=$ENABLE_CHROMIUM ENABLE_ROBOT=$ENABLE_ROBOT"
    just image "LAB=$LAB" "ENABLE_CHROMIUM=$ENABLE_CHROMIUM" "ENABLE_ROBOT=$ENABLE_ROBOT"
    echo "==> just bootimg REV=$BOOT_REV"
    just in-container just bootimg "REV=$BOOT_REV"
    echo "==> just seeds BOOT_REV=$BOOT_REV UBOOT=$UBOOT"
    just in-container just seeds "BOOT_REV=$BOOT_REV" "UBOOT=$UBOOT"
    echo "==> just pack BOOT_REV=$BOOT_REV UBOOT=$UBOOT"
    just pack "BOOT_REV=$BOOT_REV" "UBOOT=$UBOOT"

# 先重新生成 licenses.tsv，check-licenses 才有东西可核对行数
# 汇总所有检查：每个都跑完再汇总，任何一个失败才退出非 0（变量原样传给 licenses 和 check-licenses）
[group('校验')]
[positional-arguments]
check *ARGS:
    #!/usr/bin/env bash
    set -uo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    cd "$REPO"
    rc=0
    just licenses "$@" || { echo "FAIL  licenses"; rc=1; }
    for c in check-image check-boot check-accel check-pack; do
        if just in-container just "$c"; then echo "PASS  $c"; else echo "FAIL  $c"; rc=1; fi
    done
    # check-licenses 自己会进容器，这里不能再套一层 in-container（容器里没有 docker）
    if just check-licenses "$@"; then echo "PASS  check-licenses"; else echo "FAIL  check-licenses"; rc=1; fi
    exit "$rc"
