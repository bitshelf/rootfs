#!/usr/bin/env bash
# Python 字节码编译检查与可选 Ruff 静态检查（CI 设 REQUIRE_RUFF=1 强制检查）。
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
cd "$REPO"

mapfile -d '' -t PY_FILES < <(git ls-files -z '*.py')
[ "${#PY_FILES[@]}" -gt 0 ] || { echo "python lint: 未找到受控 .py 文件"; exit 0; }

python3 -m py_compile "${PY_FILES[@]}"
echo "py_compile: ${#PY_FILES[@]} 个 Python 文件语法编译通过"

if command -v ruff >/dev/null 2>&1; then
    ruff check --no-cache --select E4,E7,E9,F "${PY_FILES[@]}"
    echo "ruff: ${#PY_FILES[@]} 个 Python 文件静态检查通过"
else
    if [ "${REQUIRE_RUFF:-0}" = "1" ]; then
        echo "错误：REQUIRE_RUFF=1，但 ruff 未安装" >&2
        exit 1
    fi
    echo "提示：未安装 ruff，跳过 ruff check（已执行 py_compile）"
fi
