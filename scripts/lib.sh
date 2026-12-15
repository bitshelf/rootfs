# 配方共用的小函数。bash 配方开头引入：
#     . '{{justfile_directory()}}/scripts/lib.sh'
# Justfile 顶部 export 的变量在这里以环境变量出现（$sdk_root、$uv_version …）。

# 按路径调用 just（.tools/bin/just xxx）时 PATH 里没有 just，配方之间互相调用会找不到；
# 把 .tools/bin 放到最前，宿主机和容器就都用同一份钉死版本的工具。
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
TOOLS="$REPO/.tools"
export PATH="$TOOLS/bin:$PATH"

# 代理全指向这里来模拟断网：端口 9 上没有服务，连接会被直接拒绝。
OFFLINE_DEAD_PROXY="http://127.0.0.1:9"

die() { echo "错误：$*" >&2; exit 1; }

# 把 KEY=VALUE 文件逐行规范化成 "KEY=VALUE"。不 source：文件可能来自 SDK，只读不执行。
env_pairs() {
    local line v
    while IFS= read -r line || [ -n "$line" ]; do
        line="${line#"${line%%[![:space:]]*}"}"
        line="${line#export }"
        case "$line" in [[:alpha:]_][[:alpha:]0-9_]*=*) ;; *) continue ;; esac
        v="${line#*=}"
        case "$v" in
            \"*\") v="${v#\"}"; v="${v%\"}" ;;
            \'*\') v="${v#\'}"; v="${v%\'}" ;;
            *[[:space:]]#*) v="${v%%[[:space:]]#*}" ;;
        esac
        printf '%s=%s\n' "${line%%=*}" "$v"
    done < "$1"
}

# env_get 文件 键：取一个键的值；键不存在时退出非 0。
env_get() {
    local kv
    while IFS= read -r kv; do
        [ "${kv%%=*}" = "$2" ] && { printf '%s\n' "${kv#*=}"; return 0; }
    done < <(env_pairs "$1")
    return 1
}

# 读 SDK 的 output/final.env 里的一个键，给别的配方当板级事实用。
# 键不存在就报错退出：空值不该被当成事实继续往下传。
sdk_env() {
    # shellcheck disable=SC2154
    env_get "$sdk_root/output/final.env" "$1" || die "SDK 的 output/final.env 里没有键 '$1'"
}

# 读仓库根的 .env（代理地址等本机参数）。代理变量大写、小写都认，读完后统一导出两种写法，
# 因为 curl、apt、uv 各自认的写法不一样。
load_env() {
    local kv n up lo v
    # shellcheck disable=SC2163
    while IFS= read -r kv; do export -- "$kv"; done < <(env_pairs "$REPO/.env" 2>/dev/null)
    for n in http https no all; do
        up="${n^^}_PROXY"; lo="${n}_proxy"
        v="${!up:-${!lo:-}}"
        [ -n "$v" ] || continue
        export "$up=$v" "$lo=$v"
    done
    return 0
}

# “真”：除空、0、false、no、off 之外的任何值。
is_offline() { case "${1:-}" in ''|0|false|no|off) return 1 ;; *) return 0 ;; esac; }

# 断网模式：uv 只用缓存，所有代理指向不可达地址，NO_PROXY 清到只剩本机，
# 这样复跑时任何下载都会立刻失败，而不是绕开代理悄悄成功。
offline() {
    export UV_OFFLINE=1
    local n
    for n in http https all; do export "${n^^}_PROXY=$OFFLINE_DEAD_PROXY" "${n}_proxy=$OFFLINE_DEAD_PROXY"; done
    export NO_PROXY=localhost,127.0.0.1 no_proxy=localhost,127.0.0.1
}

# 读配方变量：vars NAME=默认值 … -- "$@"
# 取值顺序：命令行 NAME=VALUE > 环境变量 > 默认值；结果放进并导出成同名 shell 变量。
# 为什么不用 just 自带的参数：just 只认写在配方名前面的 NAME=VALUE 覆盖，
# 而契约规定写在后面（just tools OFFLINE=1），只能自己解析。
vars() {
    local name kv declared=" "
    while [ "${1:-}" != -- ]; do
        name="${1%%=*}"
        declared+="$name "
        printf -v "$name" '%s' "${!name:-${1#*=}}"
        # shellcheck disable=SC2163
        export "$name"
        shift
    done
    shift
    for kv in "$@"; do
        name="${kv%%=*}"
        case "$kv" in
            [A-Z_]*=*) ;;
            *) die "无法识别的参数 '$kv'：配方变量写成 NAME=VALUE" ;;
        esac
        case "$declared" in
            *" $name "*) ;;
            *) die "配方不认识变量 '$name'" ;;
        esac
        printf -v "$name" '%s' "${kv#*=}"
        # shellcheck disable=SC2163
        export "$name"
    done
    return 0
}

# uv 的所有落点收进 .tools/，PyPI 指到镜像站；宿主机与容器共用同一份，所以都用绝对路径。
# 不在这里设 UV_PYTHON_PREFERENCE：uv 0.13 不允许它和 --managed-python 同时出现，只在装 Python 时单独给。
toolchain_env() {
    export UV_PYTHON_INSTALL_DIR="$TOOLS/python" UV_CACHE_DIR="$TOOLS/uv-cache"
    export UV_TOOL_DIR="$TOOLS/venv" UV_TOOL_BIN_DIR="$TOOLS/bin"
    # shellcheck disable=SC2154
    export UV_PYTHON_INSTALL_BIN=0 UV_DEFAULT_INDEX="$pypi_index"
    # shellcheck disable=SC2154
    if [ -n "$python_mirror" ]; then export UV_PYTHON_INSTALL_MIRROR="$python_mirror"; fi
    return 0
}
