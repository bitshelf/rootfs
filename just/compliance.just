# 合规数据。只收集和整理，不下合规结论。

# TREES=… 可改镜像树，空格分隔可写多棵
# 生成 {{release_dir}}/licenses.tsv：镜像树（dpkg 的 status + 各包 copyright）与 {{packages_dir}}/ 里本地 deb 的
# 包名、版本、架构、许可证、来源、是否含专有二进制。表头固定，供 check 核对行数
[group('合规')]
[positional-arguments]
[no-exit-message]
licenses *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    vars TREES="$image_tree/rootfs" PACKAGES="$packages_dir" -- "$@"
    cd "$REPO"
    # $TREES 故意不加引号：空格分隔的多棵树要作为同一个 --tree 的多个值传给脚本
    # shellcheck disable=SC2086
    exec just in-container python3 scripts/licenses.py --output "$release_dir/licenses.tsv" --packages "$PACKAGES" --tree $TREES

# 核对 licenses.tsv：表头固定，行数等于镜像树与本地 deb 去重后的包数
[group('合规')]
[positional-arguments]
[no-exit-message]
check-licenses *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    vars TREES="$image_tree/rootfs" PACKAGES="$packages_dir" -- "$@"
    cd "$REPO"
    # $TREES 故意不加引号：空格分隔的多棵树要作为同一个 --tree 的多个值传给脚本
    # shellcheck disable=SC2086
    exec just in-container python3 scripts/licenses.py --check "$release_dir/licenses.tsv" --packages "$PACKAGES" --tree $TREES
