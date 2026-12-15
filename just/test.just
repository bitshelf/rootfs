# 测试、静态检查、文档校验、冒烟与真机验收配方。
# 变量写在配方名后面（just test-dut HOST=10.0.0.2 MODE=fit），由 scripts/lib.sh 的 vars 解析。

# 运行全部静态检查（防泄漏卫生门禁、ShellCheck/语法、Python、配置与工作流格式）
[group('测试')]
lint:
    #!/usr/bin/env bash
    set -uo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    cd "$REPO"
    rc=0
    for check in hygiene shellcheck python configs; do
        echo "==> lint/$check"
        if "$REPO/scripts/lint/${check}.sh"; then
            echo "PASS  lint/$check"
        else
            echo "FAIL  lint/$check" >&2
            rc=1
        fi
    done
    exit "$rc"

# 运行本地纯标准库 Markdown 链接、路径大小写与中文标题锚点校验
[group('测试')]
test-docs:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    cd "$REPO"
    exec python3 scripts/check-docs.py

# 运行 Python 标准库单元测试套（断网、无 SDK 依赖）
[group('测试')]
test-unit:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    cd "$REPO"
    exec python3 -m unittest discover -s tests/unit -p 'test_*.py' -v

# 一键运行开发机/CI 离线自检门禁：lint → test-docs → test-unit
[group('测试')]
test:
    #!/usr/bin/env bash
    set -uo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    cd "$REPO"
    rc=0
    for step in lint test-docs test-unit; do
        echo "==> just $step"
        if just "$step"; then
            echo "PASS  $step"
        else
            echo "FAIL  $step" >&2
            rc=1
        fi
    done
    exit "$rc"

# 在 ARM64 环境校验无 SDK 基础镜像的 EROFS、可复现性、合规清单与 systemd-nspawn 启动会话
# 变量：TAR=out/image/rootfs.tar IMG=out/release/rootfs.img MANIFEST=out/image/rootfs.manifest
[group('测试')]
[positional-arguments]
test-smoke *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    vars "TAR=$image_tree/rootfs.tar" "IMG=$release_dir/rootfs.img" "MANIFEST=$image_tree/rootfs.manifest" -- "$@"
    cd "$REPO"
    exec "$REPO/tests/ci/boot-check.sh" "$TAR" "$IMG" "$MANIFEST"

# 通过 SSH 在 RK3588 真机上执行自动化验收脚本（tests/dut/verify-target.sh）
# 变量：HOST=目标地址 USER=root PORT=22 MODE=fit BOOT_REV=1 CHECK_DESKTOP=0 CHECK_CHROMIUM=0 CHECK_ROBOT=0 JSON=0
[group('测试')]
[positional-arguments]
test-dut *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    vars HOST= USER=root PORT=22 MODE=fit BOOT_REV=1 CHECK_DESKTOP=0 CHECK_CHROMIUM=0 CHECK_ROBOT=0 JSON=0 -- "$@"
    cd "$REPO"
    [ -n "$HOST" ] || die "请指定目标板地址：just test-dut HOST=<ip-or-host>"
    flags=("--mode=$MODE" "--expect-boot-rev=$BOOT_REV")
    [ "$CHECK_DESKTOP" != "1" ] || flags+=("--check-desktop")
    [ "$CHECK_CHROMIUM" != "1" ] || flags+=("--check-chromium")
    [ "$CHECK_ROBOT" != "1" ] || flags+=("--check-robot")
    [ "$JSON" != "1" ] || flags+=("--json")
    quoted_flags="$(printf '%q ' "${flags[@]}")"
    exec ssh -p "$PORT" -o BatchMode=yes -o ConnectTimeout=10 "${USER}@${HOST}" \
        "bash -s -- $quoted_flags" < "$REPO/tests/dut/verify-target.sh"

# 生成发布溯源清单 build-info.json 与 SHA256SUMS
# 变量：DIR=out/release LAB=0 BOOT_REV=1 UBOOT=stock ENABLE_CHROMIUM=0 ENABLE_ROBOT=0
[group('发布件')]
[positional-arguments]
release-manifest *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    vars "DIR=$release_dir" LAB=0 BOOT_REV=1 UBOOT=stock ENABLE_CHROMIUM=0 ENABLE_ROBOT=0 -- "$@"
    cd "$REPO"
    kver=""
    if [ -r "$sdk_root/kernel/include/config/kernel.release" ]; then
        kver="$(cat "$sdk_root/kernel/include/config/kernel.release")"
    fi
    args=(
        --release-dir "$DIR"
        --build-flag "LAB=$LAB"
        --build-flag "BOOT_REV=$BOOT_REV"
        --build-flag "UBOOT=$UBOOT"
        --build-flag "ENABLE_CHROMIUM=$ENABLE_CHROMIUM"
        --build-flag "ENABLE_ROBOT=$ENABLE_ROBOT"
        --build-flag "BRAND_NAME=$brand_name"
    )
    if [ -n "$kver" ]; then
        args+=(--kernel-release "$kver")
    fi
    exec python3 scripts/release-manifest.py "${args[@]}"
