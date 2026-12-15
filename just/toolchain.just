# 工具链与构建容器（宿主机侧的配方）。版本和地址取自 Justfile 顶部，在这里是环境变量。
# 配方变量写在配方名后面（just tools OFFLINE=1），bash 配方开头引入 scripts/lib.sh 后用 vars 读取。

# OFFLINE=1：uv 离线、所有代理指向不可达地址。这时还能跑通，就证明没有东西被重复下载
# 引导工具链到 .tools/：uv → Python → mkosi → just，每一步先看工具自己报的版本，对得上就跳过
[group('工具链')]
[positional-arguments]
[no-exit-message]
tools *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    vars OFFLINE=0 -- "$@"
    load_env
    if is_offline "$OFFLINE"; then offline; fi
    toolchain_env
    # 不读开发机上的 uv 和 git 配置：工具链装成什么样不该随机器而变
    export UV_NO_CONFIG=1 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_CONFIG_NOSYSTEM=1
    mkdir -p "$TOOLS/bin"
    tmp="$(mktemp -d "$TOOLS/tmp.XXXXXX")"
    trap 'rm -rf "$tmp"' EXIT
    # 三个工具的 --version 都是 "<名字> <版本> …"，只比前两段
    ver() { "$1" --version 2>/dev/null | cut -d' ' -f1-2 || true; }
    have() { [ "$(ver "$TOOLS/bin/$1")" = "$1 $2" ]; }

    if ! have uv "$uv_version"; then
        echo "==> 安装 uv $uv_version"
        curl -fsSL --retry 3 -o "$tmp/uv-install.sh" "$uv_install_url"
        # 安装器的安装回执默认写到 ~/.config，一并收进 .tools/
        UV_INSTALL_DIR="$TOOLS/bin" UV_NO_MODIFY_PATH=1 XDG_CONFIG_HOME="$TOOLS/config" sh "$tmp/uv-install.sh"
    else
        echo "uv $uv_version 已就位，跳过"
    fi

    find_python() { uv python find --offline --no-project --managed-python "$python_version"; }
    if ! python="$(find_python 2>/dev/null)"; then
        echo "==> 安装 Python $python_version"
        UV_PYTHON_PREFERENCE=only-managed uv python install "$python_version"
        python="$(find_python)" || die "Python $python_version 装完仍然找不到"
    else
        echo "Python $python_version 已就位，跳过"
    fi

    if ! have mkosi "$mkosi_version"; then
        echo "==> 安装 mkosi $mkosi_version"
        # 固定用上面那份 Python 建 venv：venv 里记的是解释器的绝对路径，宿主机和容器都要能找到它。
        # uv 遇到“已装同版本”时的行为不做假设：探测只认 mkosi --version 的实际输出，要装就加 --force 覆盖。
        uv tool install --force --python "$python" --from "$mkosi_source" mkosi
    else
        echo "mkosi $mkosi_version 已就位，跳过"
    fi
    have mkosi "$mkosi_version" || die "mkosi --version 报的不是 $mkosi_version"

    if ! have just "$just_version"; then
        echo "==> 安装 just $just_version"
        curl -fsSL --retry 3 -o "$tmp/just.tar.gz" "$just_url"
        echo "$just_sha256  $tmp/just.tar.gz" | sha256sum -c -
        tar -xzf "$tmp/just.tar.gz" -C "$tmp" just
        mv "$tmp/just" "$TOOLS/bin/just"
    else
        echo "just $just_version 已就位，跳过"
    fi
    echo "工具链就绪：uv $uv_version、Python $("$python" -c 'import platform; print(platform.python_version())')、mkosi $mkosi_version、just $just_version"

# 打印宿主机上 mkosi 的版本（.tools/bin/mkosi --version）
[group('工具链')]
mkosi-version:
    @'{{justfile_directory()}}/.tools/bin/mkosi' --version

# 为什么靠指纹而不是 BuildKit 的层缓存：实测 docker build --network=none 会让已缓存的层全部重跑，
# 断网复跑只有“认出镜像已经是最新”这一条路走得通。
# 构建构建容器镜像：指纹（Containerfile、入口脚本、底包、nfpm 版本）没变就跳过；OFFLINE=1 时只允许跳过。BASE=… 可换底包
[group('工具链')]
[positional-arguments]
[no-exit-message]
builder *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    vars OFFLINE=0 BASE="$base_image" APT_MIRROR="$apt_mirror" -- "$@"
    load_env
    if is_offline "$OFFLINE"; then offline; fi
    label=rootfs.builder.fingerprint
    fingerprint="$({ cat "$REPO/Containerfile" "$REPO/scripts/builder-entrypoint.sh"; printf '%s\n' "$BASE" "$APT_MIRROR" "$nfpm_version" "$nfpm_sha256"; } | sha256sum | cut -c1-16)"
    # 从 JSON 输出里取标签：docker 的 Go 模板语法用双花括号，会和 just 的插值冲突
    have="$(docker image inspect "$builder_image" 2>/dev/null |
        python3 -c 'import json, sys; print(json.load(sys.stdin)[0]["Config"].get("Labels", {}).get(sys.argv[1], ""))' "$label" || true)"
    if [ "$have" = "$fingerprint" ]; then
        echo "$builder_image 已是最新（指纹 $fingerprint），跳过构建"
        exit 0
    fi
    [ -z "$have" ] || echo "镜像指纹变了：$have → $fingerprint，重新构建"
    is_offline "$OFFLINE" && die "断网状态下不能构建镜像，先联网跑一次 just builder"
    args=(build --file "$REPO/Containerfile" --tag "$builder_image" --label "$label=$fingerprint"
        --build-arg "BASE=$BASE" --build-arg "APT_MIRROR=$APT_MIRROR"
        --build-arg "NFPM_VERSION=$nfpm_version" --build-arg "NFPM_SHA256=$nfpm_sha256")
    # Docker 预定义的代理 build-arg：传给 RUN 步骤，但不写进镜像历史
    for v in HTTP_PROXY HTTPS_PROXY NO_PROXY ALL_PROXY http_proxy https_proxy no_proxy all_proxy; do
        if [ -n "${!v:-}" ]; then args+=(--build-arg "$v=${!v}"); fi
    done
    exec docker "${args[@]}" "$REPO"

# 容器内带 IN_CONTAINER=1，配方可据此判断自己在哪一侧运行；断网看环境变量：OFFLINE=1 just in-container …
# 在构建容器里执行后面的参数（原样传入）：宿主 UID/GID，仓库与 SDK 挂到容器内同一路径，产物归宿主用户所有
[group('工具链')]
[positional-arguments]
[no-exit-message]
in-container *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    [ "$#" -gt 0 ] || die "用法：just in-container <命令> [参数…]"
    load_env
    toolchain_env
    if is_offline "${OFFLINE:-0}"; then offline; fi
    docker image inspect "$builder_image" >/dev/null 2>&1 || die "找不到镜像 $builder_image，先跑 just builder"
    [ -d "$sdk_root" ] || die "SDK_ROOT 指向的目录不存在：$sdk_root"
    args=(run --rm --init --privileged --platform linux/amd64
        --user "$(id -u):$(id -g)"
        --volume "$REPO:$REPO" --workdir "$REPO"
        --volume "$sdk_root:$sdk_root:ro"
        --env HOME=/home/builder --tmpfs /home/builder:rw,nosuid,nodev,noexec,size=4G,mode=1777
        --env "PATH=$TOOLS/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
        --env "SDK_ROOT=$sdk_root" --env IN_CONTAINER=1)
    if [ -n "${robot_sdk_root:-}" ] && [ -d "$robot_sdk_root" ]; then
        args+=(--volume "$robot_sdk_root:$robot_sdk_root:ro" --env "ROBOT_SDK_ROOT=$robot_sdk_root")
    fi
    if [ -n "${LAB_SSH_PUBKEY:-}" ] && [ -f "$LAB_SSH_PUBKEY" ]; then
        args+=(--volume "$LAB_SSH_PUBKEY:$LAB_SSH_PUBKEY:ro")
    fi
    # 保留宿主的附加组：在宿主上靠组权限能访问的设备，进容器后权限不变
    for g in $(id -G); do args+=(--group-add "$g"); done
    # 只转发工具链落点和代理：容器里的 uv 与宿主机共用 .tools/，网络出口与本机一致
    for v in HTTP_PROXY HTTPS_PROXY NO_PROXY ALL_PROXY http_proxy https_proxy no_proxy all_proxy \
            UV_PYTHON_INSTALL_DIR UV_CACHE_DIR UV_TOOL_DIR UV_TOOL_BIN_DIR \
            UV_PYTHON_INSTALL_BIN UV_DEFAULT_INDEX UV_PYTHON_INSTALL_MIRROR UV_OFFLINE \
            OFFLINE BRAND_NAME LAB LAB_SSH_PUBKEY ENABLE_CHROMIUM ENABLE_ROBOT SOURCE_DATE_EPOCH; do
        if [ -n "${!v+x}" ]; then args+=(--env "$v"); fi
    done
    if is_offline "${OFFLINE:-0}"; then args+=(--network none); fi
    exec docker "${args[@]}" "$builder_image" "$@"

# 与 in-container 等价，但以容器 root (UID 0) 执行并把 mkosi.cache 放在 Docker 命名卷里，
# 供 mkosi Format=tar 保留真实属主/SUID/SGID 与 xattrs，同时不在宿主机工作区留下 root 属主目录。
[private]
[positional-arguments]
[no-exit-message]
in-container-root *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    [ "$#" -gt 0 ] || die "用法：just in-container-root <命令> [参数…]"
    load_env
    toolchain_env
    if is_offline "${OFFLINE:-0}"; then offline; fi
    docker image inspect "$builder_image" >/dev/null 2>&1 || die "找不到镜像 $builder_image，先跑 just builder"
    [ -d "$sdk_root" ] || die "SDK_ROOT 指向的目录不存在：$sdk_root"
    args=(run --rm --init --privileged --platform linux/amd64
        --volume "$REPO:$REPO" --workdir "$REPO"
        --volume "$sdk_root:$sdk_root:ro"
        --volume "rootfs-mkosi-cache:$REPO/mkosi.cache"
        --env HOME=/root
        --env "PATH=$TOOLS/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
        --env "SDK_ROOT=$sdk_root" --env IN_CONTAINER=1 --env IN_CONTAINER_ROOT=1
        --env "HOST_UID=$(id -u)" --env "HOST_GID=$(id -g)")
    if [ -n "${robot_sdk_root:-}" ] && [ -d "$robot_sdk_root" ]; then
        args+=(--volume "$robot_sdk_root:$robot_sdk_root:ro" --env "ROBOT_SDK_ROOT=$robot_sdk_root")
    fi
    if [ -n "${LAB_SSH_PUBKEY:-}" ] && [ -f "$LAB_SSH_PUBKEY" ]; then
        args+=(--volume "$LAB_SSH_PUBKEY:$LAB_SSH_PUBKEY:ro")
    fi
    for v in HTTP_PROXY HTTPS_PROXY NO_PROXY ALL_PROXY http_proxy https_proxy no_proxy all_proxy \
            UV_PYTHON_INSTALL_DIR UV_CACHE_DIR UV_TOOL_DIR UV_TOOL_BIN_DIR \
            UV_PYTHON_INSTALL_BIN UV_DEFAULT_INDEX UV_PYTHON_INSTALL_MIRROR UV_OFFLINE \
            OFFLINE BRAND_NAME LAB LAB_SSH_PUBKEY ENABLE_CHROMIUM ENABLE_ROBOT SOURCE_DATE_EPOCH; do
        if [ -n "${!v+x}" ]; then args+=(--env "$v"); fi
    done
    if is_offline "${OFFLINE:-0}"; then args+=(--network none); fi
    exec docker "${args[@]}" "$builder_image" "$@"

# 在构建容器里依次执行 mkosi summary 和 mkosi cat-config
[group('工具链')]
summary:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    cd "$REPO"
    just in-container mkosi summary
    just in-container mkosi cat-config

# 打印从 SDK 读到的板级事实，给人核对：芯片、defconfig、设备树、内核版本、分区表
[group('工具链')]
sdk-info:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    final_env="$sdk_root/output/final.env"
    fact() { env_get "$final_env" "$1" || echo "-"; }
    chip="$(fact RK_CHIP)"
    param="$sdk_root/device/rockchip/.chips/$chip/parameter.txt"
    row() { printf '%-22s %s\n' "$1" "$2"; }
    row SDK_ROOT "$sdk_root"
    row RK_CHIP "$chip"
    row RK_DEFCONFIG "$(fact RK_DEFCONFIG)"
    row RK_KERNEL_DTS_NAME "$(fact RK_KERNEL_DTS_NAME)"
    row RK_KERNEL_DTB "$(fact RK_KERNEL_DTB)"
    row RK_KERNEL_CFG_FRAGMENTS "$(fact RK_KERNEL_CFG_FRAGMENTS)"
    row RK_UBOOT_CFG "$(fact RK_UBOOT_CFG)"
    row kernel.release "$(cat "$sdk_root/kernel/include/config/kernel.release" 2>/dev/null || echo -)"
    row parameter.txt "$param"
    echo "--- 分区表 ---"
    sed -n -e '/^CMDLINE:/p' -e '/^uuid:/p' "$param" 2>/dev/null || echo "-"

# 清构建产物，不动 .tools（工具链重建要联网，留着才能断网复跑）
[group('工具链')]
clean:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    cd "$REPO"
    rm -rf out .work mkosi.cache mkosi.packages mkosi.output
    docker volume rm -f rootfs-mkosi-cache >/dev/null 2>&1 || true

# 给非 bash 配方用：$(just sdk-env RK_DEFCONFIG)。bash 配方引入 scripts/lib.sh 后直接调 sdk_env。
[private]
sdk-env KEY:
    @bash -c '. "{{justfile_directory()}}/scripts/lib.sh" && sdk_env "$1"' _ '{{KEY}}'
