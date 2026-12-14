# 加速包：Rockchip SDK 的 GPU、NPU、媒体库做成 arm64 deb，放 {{packages_dir}}/。
# 来历、编译选项、包内容都在 packages/accel/ 里声明，由 packages/accel/accel.py 读取；这里只管进容器、备齐工具、调用它。
#
# 构建容器里没有 docker，起不了 arm64 容器，所以 accel-debs 用 SDK 自带的交叉工具链在容器里交叉编译。
# 试装要 docker，只能在宿主机上做，见 check-accel。

# 试装环境镜像的名字（arm64 的 Ubuntu 26.04 加 GNOME 核心依赖），只在宿主机上用
accel_trial_image := "rootfs-accel-trial:local"

# 变量：ONLY=组件名（逗号分隔，可写 rga,mpp），缺省构建 packages.toml 里的全部组件
# 构建全部加速 deb。在构建容器里执行：源码组件用 SDK 自带的 aarch64 工具链交叉编译，二进制组件原样重新打包
[group('加速包')]
[positional-arguments]
accel-debs *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    cd "$REPO"
    # 容器里才有只读挂载的 SDK 和统一的工具链；在宿主机上直接调用时先进容器再执行本配方
    [ -n "${IN_CONTAINER:-}" ] || exec just in-container just accel-debs "$@"
    vars ONLY= -- "$@"
    toolchain_env
    # 容器里没有 cmake、ninja、meson，也没有 root 装不了：用 uv 装进工作区的一个 venv，版本钉在 packages/accel/tools.txt。
    # 断网时 uv 只用自己的缓存，所以联网跑过一次之后这里不需要网络。
    venv=".work/accel/venv"
    if [ ! -f "$venv/pyvenv.cfg" ]; then
        uv venv -q --python "$(uv python find --offline --no-project --managed-python "$python_version")" "$venv"
    fi
    uv pip install -q --python "$venv/bin/python" --requirement packages/accel/tools.txt
    only=()
    for component in ${ONLY//,/ }; do only+=(--only "$component"); done
    PATH="$venv/bin:$PATH" python3 packages/accel/accel.py build --packages "{{packages_dir}}" "${only[@]}"

# 变量：OFFLINE=1 断网
# 核对加速 deb，退出码说明结果：架构 arm64、dpkg-deb -I 可读、带 copyright、ELF 都是 AArch64、Depends 覆盖 ELF 的依赖、
# 和 Ubuntu 官方包没有文件冲突（由试装证明）。
# 在宿主机上直接调用（联网）会先在一次性 arm64 容器里现场试装并刷新试装记录 packages/accel/trial-install.json；
# 在构建容器里或断网时没有 docker，改为核对当前 deb 与那份记录一致。
[group('加速包')]
[positional-arguments]
check-accel *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    cd "$REPO"
    vars OFFLINE=0 -- "$@"
    load_env
    if [ -z "${IN_CONTAINER:-}" ]; then
        # 现场试装要宿主机的 docker 和网络。之后的核对放进构建容器，和 `just check` 调用这里时的环境一致。
        if command -v docker >/dev/null && ! is_offline "$OFFLINE"; then just accel-trial; fi
        exec just in-container just check-accel "OFFLINE=$OFFLINE"
    fi
    exec python3 packages/accel/accel.py check --packages "{{packages_dir}}" --evidence packages/accel/trial-install.json

# 在一次性 arm64 容器里试装：镜像里有 Ubuntu 26.04 和 GNOME 核心依赖，现场装上 {{packages_dir}}/ 里的加速 deb，
# 核对没有文件冲突、Mesa 升级之后 libmali 仍然优先，然后刷新试装记录。只能在宿主机上跑（要 docker 和网络）
[private]
accel-trial:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    cd "$REPO"
    [ -z "${IN_CONTAINER:-}" ] || die "试装要宿主机的 docker，不能在构建容器里跑"
    load_env
    ctx=".work/accel/trial"
    rm -rf "$ctx" && mkdir -p "$ctx/debs"
    cp packages/accel/trial/Containerfile "$ctx/"
    docker build --platform linux/arm64 --file "$ctx/Containerfile" \
        --build-arg BASE="{{base_image}}" --tag "{{accel_trial_image}}" "$ctx"
    for control in packages/accel/*/*.control; do
        set -- "$packages_dir/$(sed -n 's/^Package: //p' "$control")"_*_arm64.deb
        [ "$#" -eq 1 ] && [ -f "$1" ] || die "$control 对应的 deb 不是恰好一个，先跑 just accel-debs"
        cp "$@" "$ctx/debs/"
    done
    docker run --rm --platform linux/arm64 \
        --volume "$REPO/$ctx/debs:/debs:ro" \
        --volume "$REPO/packages/accel/trial/check.sh:/trial/check.sh:ro" \
        "{{accel_trial_image}}" bash /trial/check.sh > "$ctx/trial.txt"
    cat "$ctx/trial.txt"
    python3 packages/accel/accel.py evidence --packages "{{packages_dir}}" \
        --trial "$ctx/trial.txt" --evidence packages/accel/trial-install.json
