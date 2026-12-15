#!/usr/bin/env bash
# Shell 语法与 ShellCheck 静态检查。
# 始终对全部脚本运行 bash -n / sh -n；当 shellcheck 可用时运行 -S warning（CI 设 REQUIRE_SHELLCHECK=1 强制检查）。
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
cd "$REPO"

declare -a BASH_FILES=()
declare -a SH_FILES=()

while IFS= read -r -d '' rel; do
    case "$rel" in
        scripts/lib.sh|boards/rk3588/common.sh|mkosi.profiles/*/mkosi.finalize.d/*|mkosi.finalize.d/*|scripts/lint/*.sh|packages/accel/trial/check.sh|tests/ci/*.sh|tests/dut/*.sh)
            BASH_FILES+=("$rel")
            ;;
        scripts/builder-entrypoint.sh|packages/heavy/chromium/packaging/chromium-wrapper.sh|packages/robot/bsp-ros2/files/etc/profile.d/ros2-rockchip.sh|mkosi.extra/usr/lib/dracut/modules.d/49userdata-prep/*.sh)
            if head -n1 "$rel" | grep -q 'bash'; then
                BASH_FILES+=("$rel")
            else
                SH_FILES+=("$rel")
            fi
            ;;
    esac
done < <(git ls-files -z)

for f in "${BASH_FILES[@]}"; do
    bash -n "$f"
done
for f in "${SH_FILES[@]}"; do
    sh -n "$f"
done
echo "shell syntax: ${#BASH_FILES[@]} bash + ${#SH_FILES[@]} sh 脚本语法检查通过"

if command -v shellcheck >/dev/null 2>&1 && shellcheck --version >/dev/null 2>&1; then
    # SC1091：目标运行期才存在的外部文件（/lib/dracut-lib.sh、/opt/ros/...、动态 {{justfile_directory()}}）不报错
    shellcheck -S warning -e SC1091 -s bash "${BASH_FILES[@]}"
    shellcheck -S warning -e SC1091 -s sh "${SH_FILES[@]}"
    echo "shellcheck: ${#BASH_FILES[@]} bash + ${#SH_FILES[@]} sh 全部通过"
else
    if [ "${REQUIRE_SHELLCHECK:-0}" = "1" ]; then
        echo "错误：REQUIRE_SHELLCHECK=1，但 shellcheck 不可用或无法启动" >&2
        exit 1
    fi
    echo "警告：当前环境 shellcheck 不可用，已跳过 ShellCheck（已执行 bash -n / sh -n 语法校验）"
fi
