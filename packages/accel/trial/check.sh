#!/bin/bash
# 在一次性的 arm64 容器里试装加速包，核对它们能和 Mesa 共存。
# 由 just accel-trial 在宿主机上启动：镜像里有 Ubuntu 26.04 和 GNOME 核心依赖（Mesa 被留在发行 pocket 的旧版本），
# 这些 deb 挂在 /debs。结果以 KEY=VALUE 打印到标准输出；任何一步不成立都以非 0 退出。
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

mesa=()                                   # 来源包是 mesa 的那些已装包
collect_mesa() {
    mesa=()
    while read -r p source; do
        if [ "$source" = mesa ]; then mesa+=("$p"); fi
    done < <(dpkg-query -W -f='${binary:Package} ${source:Package}\n')
}
versions() { dpkg-query -W -f='${binary:Package}=${Version}\n' "$@" | sort | paste -sd ';'; }
mine() { local d; for d in /debs/*.deb; do dpkg-deb -f "$d" Package; done; }

clean() { [ -z "$(dpkg --audit)" ] && apt-get check; }      # 没有解包失败的包，依赖都满足
installed() { local p; for p; do [ "$(dpkg-query -W -f='${db:Status-Status}' "$p")" = installed ]; done; }

# 动态加载器实际打开的 libgbm、libEGL、libGLESv2 必须来自 libmali 的私有目录。
# 拿 gnome-shell（GNOME Shell / Mutter 合成器）当调用方：它链接 libmutter/cogl 并触发 EGL/GBM/GLES，是镜像里最真实的用户。
mali_first() {
    local lib log
    log="$(LD_DEBUG=libs gnome-shell --version 2>&1 || true)"
    for lib in libgbm.so.1 libEGL.so.1 libGLESv2.so.2; do
        grep -E "calling init: .*/$lib\$" <<<"$log" | grep -q "/mali/$lib\$"
    done
}

# 这些包里的每个文件都只允许有一个属主；多于 0 就说明和别的包在抢同一个路径。
shared() {
    local f n=0
    local -a pkgs=()
    mapfile -t pkgs < <(mine)
    while IFS= read -r f; do
        [ -d "$f" ] || [ "$(dpkg-query -S "$f" | wc -l)" -eq 1 ] || n=$((n + 1))
    done < <(dpkg-query -L "${pkgs[@]}" | grep -E '^/(usr|etc)/')
    echo "$n"
}

collect_mesa
mapfile -t MY_PKGS < <(mine)
. /etc/os-release
# ① 装进已经装好 GNOME 核心的系统。apt 在这里报错就说明依赖解决不了或 dpkg 解包时撞了文件。
apt-get update >&2
apt-get install -y --no-install-recommends /debs/*.deb >&2
clean && installed "${MY_PKGS[@]}"
before="$(versions "${mesa[@]}")"
mali_first
shared_installed="$(shared)"

# ② 升级 Mesa：去掉把它按在旧版本上的优先级，升到 updates 里的版本，再核对一遍。
rm -f /etc/apt/preferences.d/99-trial-mesa-from-release
apt-get update >&2
apt-get install -y --only-upgrade "${mesa[@]}" >&2
collect_mesa
after="$(versions "${mesa[@]}")"
upgraded=1
if [ "$before" = "$after" ]; then
    # 发行 pocket 与 updates 同版时，强制重装一次 Mesa，验证其文件覆写不会破坏 /mali 优先级或冲突。
    apt-get install -y --reinstall "${mesa[@]}" >&2
    upgraded=reinstall
fi
clean && installed "${MY_PKGS[@]}"
# Ubuntu OCI 底包通过 /etc/dpkg/dpkg.cfg.d/excludes 排除 /usr/share/{doc,man,locale}，过滤这些预期的 missing 项，
# 仍严格拦截任何 Mesa 库/二进制/配置的校验和变化或缺失。
[ -z "$(dpkg --verify "${mesa[@]}" 2>&1 | grep -Ev '^missing[[:space:]]+/usr/share/(doc|man|locale)/' || true)" ]
mali_first

echo "os=$PRETTY_NAME"
echo "packages=$(mine | paste -sd,)"
echo "mesa_before=$before"
echo "mesa_after=$after"
echo "mesa_upgraded=$upgraded"
echo "shared_files=$shared_installed"
echo "resolve=$(LD_DEBUG=libs gnome-shell --version 2>&1 | grep -E 'calling init: .*/(libgbm|libEGL|libGLESv2)\.so\.[0-9]+$' \
    | sed -E 's/.*calling init: //' | paste -sd,)"
