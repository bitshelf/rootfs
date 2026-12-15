# rk3588 根文件系统镜像构建与校验。
# 变量写在配方名后面（just image LAB=1），由 scripts/lib.sh 的 vars 解析。

# 构建 rk3588 桌面根文件系统树（out/image/rootfs/）与 EROFS 镜像（out/release/rootfs.img）。
# 变量：LAB=0|1、ENABLE_CHROMIUM=0|1、ENABLE_ROBOT=0|1、BRAND_NAME="PraxOS"
[group('镜像')]
[positional-arguments]
image *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    load_env
    vars LAB=0 ENABLE_CHROMIUM=0 ENABLE_ROBOT=0 BRAND_NAME="${brand_name:-PraxOS}" -- "$@"
    cd "$REPO"
    if [ -n "${IN_CONTAINER:-}" ] && [ -z "${IN_CONTAINER_ROOT:-}" ]; then
        die "just image 不能在普通 in-container 里运行，请直接在宿主机跑 just image（会自动进入 root 构建容器）"
    fi
    [ -n "${IN_CONTAINER_ROOT:-}" ] || exec just in-container-root just image \
        "LAB=$LAB" "ENABLE_CHROMIUM=$ENABLE_CHROMIUM" "ENABLE_ROBOT=$ENABLE_ROBOT" "BRAND_NAME=$BRAND_NAME"

    mkdir -p "$image_tree" "$release_dir"
    tmp_trees=()
    cleanup() {
        rm -rf "${tmp_trees[@]}" "$image_tree/rootfs.tar"
        if [ -n "${HOST_UID:-}" ] && [ -n "${HOST_GID:-}" ]; then
            chown -R "${HOST_UID}:${HOST_GID}" "$image_tree" "$release_dir/rootfs.img" "$REPO/mkosi.pkgcache" 2>/dev/null || true
        fi
    }
    trap cleanup EXIT

    args=(--force)
    if [ "$LAB" = "1" ]; then
        args+=(--profile=lab)
        if [ -n "${LAB_SSH_PUBKEY:-}" ] && [ -f "$LAB_SSH_PUBKEY" ]; then
            ssh_tree="$(mktemp -d)"
            tmp_trees+=("$ssh_tree")
            mkdir -p "$ssh_tree/root/.ssh"
            chmod 0700 "$ssh_tree/root/.ssh"
            cp "$LAB_SSH_PUBKEY" "$ssh_tree/root/.ssh/authorized_keys"
            chmod 0600 "$ssh_tree/root/.ssh/authorized_keys"
            args+=(--extra-tree="$ssh_tree")
        fi
    fi

    if [ "$ENABLE_CHROMIUM" = "1" ]; then
        args+=(--package=chromium)
    fi

    if [ "$ENABLE_ROBOT" = "1" ]; then
        ros_sandbox="$(mktemp -d)"
        ros_runtime="$(mktemp -d)"
        tmp_trees+=("$ros_sandbox" "$ros_runtime")
        mkdir -p "$ros_sandbox/etc/apt/sources.list.d" "$ros_runtime/etc/apt/sources.list.d" "$ros_runtime/etc/apt/keyrings"
        printf '%s\n' \
            'Types: deb' \
            'URIs: https://mirrors.tuna.tsinghua.edu.cn/ros2/ubuntu' \
            'Suites: resolute' \
            'Components: main' \
            'Architectures: arm64' \
            'Signed-By: /etc/apt/keyrings/ros2.gpg' \
            > "$ros_sandbox/etc/apt/sources.list.d/ros2.sources"
        cp "$ros_sandbox/etc/apt/sources.list.d/ros2.sources" "$ros_runtime/etc/apt/sources.list.d/"
        cp mkosi.sandbox/etc/apt/keyrings/ros2.gpg "$ros_runtime/etc/apt/keyrings/ros2.gpg"
        chmod 0644 "$ros_runtime/etc/apt/keyrings/ros2.gpg"
        args+=(--sandbox-tree="$ros_sandbox" --extra-tree="$ros_runtime" --package=bsp-robot)
    fi

    # mkosi v27.1 的增量缓存键包含配置与环境；先清掉上次输出的目录与 tar 避免残留
    rm -rf "$image_tree/rootfs" "$image_tree/rootfs.tar" "$image_tree/rootfs.manifest"
    BRAND_NAME="$BRAND_NAME" mkosi "${args[@]}" build

    [ -s "$image_tree/rootfs.tar" ] || die "mkosi 未生成预期 tar 包：$image_tree/rootfs.tar"

    echo "==> 校验 rootfs.tar 关键属主与 SUID 位"
    python3 - "$image_tree/rootfs.tar" "$ENABLE_CHROMIUM" <<'PY'
    import sys, tarfile

    tar_path, enable_chromium = sys.argv[1], sys.argv[2] == "1"
    want = {
        "usr/bin/mount",
        "usr/bin/login",
        "etc/shadow",
        "var/lib/gdm3",
    }
    if enable_chromium:
        want.add("usr/lib/chromium-browser/chrome-sandbox")

    seen = {}
    with tarfile.open(tar_path, "r:*") as tf:
        for m in tf:
            name = m.name.lstrip("./").rstrip("/")
            if name in want:
                seen[name] = (m.uid, m.gid, m.mode)

    def check(path, cond, desc):
        if path not in seen:
            sys.exit(f"rootfs.tar 缺少关键路径: {path}")
        uid, gid, mode = seen[path]
        if not cond(uid, gid, mode):
            sys.exit(f"rootfs.tar 属性异常 {path}: uid={uid} gid={gid} mode={oct(mode)}（期望 {desc}）")
        print(f"  ok  {path}: uid={uid} gid={gid} mode={oct(mode)}")

    check("usr/bin/mount", lambda u, g, m: u == 0 and g == 0 and (m & 0o4000) != 0, "0:0 SUID")
    check("usr/bin/login", lambda u, g, m: u == 0 and g == 0, "0:0")
    check("etc/shadow", lambda u, g, m: u == 0 and g != 0, "0:shadow(!=0)")
    if "var/lib/gdm3" in seen:
        check("var/lib/gdm3", lambda u, g, m: u != 0, "uid!=0")
    if enable_chromium:
        check("usr/lib/chromium-browser/chrome-sandbox", lambda u, g, m: u == 0 and g == 0 and (m & 0o4000) != 0, "0:0 SUID")
    PY

    echo "==> 生成 EROFS 镜像：$release_dir/rootfs.img (lz4, --tar=f)"
    rm -f "$release_dir/rootfs.img"
    mkfs.erofs --tar=f -zlz4 -T "${SOURCE_DATE_EPOCH:-0}" "$release_dir/rootfs.img" "$image_tree/rootfs.tar"

    echo "==> 解包宿主机只读检视树：$image_tree/rootfs"
    rm -rf "$image_tree/rootfs" && mkdir -p "$image_tree/rootfs"
    chown "${HOST_UID}:${HOST_GID}" "$image_tree" "$image_tree/rootfs"
    setpriv --reuid="$HOST_UID" --regid="$HOST_GID" --clear-groups \
        tar --no-same-owner --exclude='./dev/*' --exclude='dev/*' -xf "$image_tree/rootfs.tar" -C "$image_tree/rootfs"
    mkdir -p "$image_tree/rootfs/dev"
    find "$image_tree/rootfs" -type d ! -perm -u+w -exec chmod u+w {} +

# 校验镜像树与 EROFS 产物：退出码说话。
[group('镜像')]
check-image:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    cd "$REPO"
    [ -n "${IN_CONTAINER:-}" ] || exec just in-container just check-image

    root="$image_tree/rootfs"
    img="$release_dir/rootfs.img"
    manifest="$image_tree/rootfs.manifest"

    [ -d "$root" ] || die "找不到镜像树：$root"
    [ -f "$img" ] || die "找不到 EROFS 镜像：$img"
    [ -f "$manifest" ] || die "找不到包清单：$manifest"

    echo "==> 校验 EROFS 完整性与 LZ4 压缩"
    fsck.erofs "$img"
    dump.erofs "$img" | grep -qi "lz4" || die "$img 未使用 lz4 压缩"

    echo "==> 校验无 /boot/extlinux 与 initrd 模块"
    [ ! -e "$root/boot/extlinux" ] || die "镜像树内不应存在 /boot/extlinux"
    kver="$(cat "$sdk_root/kernel/include/config/kernel.release")"
    initrd="$root/boot/initrd.img-$kver"
    [ -s "$initrd" ] || die "缺少 initrd：$initrd"
    lsinitrd_out="$(unshare -Ur chroot "$root" lsinitrd "/boot/initrd.img-$kver")"
    for item in overlayroot overlayfs userdata-prep userdata-overlay-generator e2fsck resize2fs; do
        grep -q "$item" <<<"$lsinitrd_out" || die "initrd 缺少模块或工具：$item"
    done

    echo "==> 校验 EROFS 镜像内部属主与关键文件属性"
    python3 - "$img" "$manifest" <<'PY'
    import json, re, subprocess, sys

    img, manifest = sys.argv[1], sys.argv[2]
    data = json.load(open(manifest))
    names = {p["name"] for p in data.get("packages", [])}

    def stat_erofs(path):
        r = subprocess.run(["dump.erofs", f"--path={path}", img], capture_output=True, text=True)
        if r.returncode != 0:
            sys.exit(f"dump.erofs 读取 {path} 失败: {r.stderr.strip() or r.stdout.strip()}")
        m = re.search(r"Uid:\s*(\d+)\s+Gid:\s*(\d+)", r.stdout)
        if not m:
            sys.exit(f"dump.erofs 未输出 {path} 的 Uid/Gid: {r.stdout}")
        return int(m.group(1)), int(m.group(2))

    def check(path, cond, desc):
        u, g = stat_erofs(path)
        if not cond(u, g):
            sys.exit(f"EROFS 属性异常 {path}: Uid={u} Gid={g}（期望 {desc}）")
        print(f"  ok  {path}: Uid={u} Gid={g}")

    check("/", lambda u, g: u == 0 and g == 0, "0:0")
    check("/usr/bin/mount", lambda u, g: u == 0 and g == 0, "0:0")
    check("/usr/bin/login", lambda u, g: u == 0 and g == 0, "0:0")
    check("/etc/shadow", lambda u, g: u == 0 and g != 0 and g != 1001, "0:shadow(!=0, !=1001)")
    if "gdm3" in names:
        check("/var/lib/gdm3", lambda u, g: u != 0 and u != 1001, "non-root and !=1001")
        check("/usr/share/gdm/dconf/80-rk3588-power", lambda u, g: u == 0 and g == 0, "0:0")
        check("/usr/share/glib-2.0/schemas/90-rk3588-power.gschema.override", lambda u, g: u == 0 and g == 0, "0:0")
        check("/usr/share/glib-2.0/schemas/90-rk3588-screenlock.gschema.override", lambda u, g: u == 0 and g == 0, "0:0")
        check("/usr/share/glib-2.0/schemas/gschemas.compiled", lambda u, g: u == 0 and g == 0, "0:0")
    if "chromium" in names:
        check("/usr/lib/chromium-browser/chrome-sandbox", lambda u, g: u == 0 and g == 0, "0:0")
    PY

    echo "==> 校验禁用包未出现在 manifest"
    python3 - "$manifest" <<'PY'
    import json, re, sys
    data = json.load(open(sys.argv[1]))
    names = {p["name"] for p in data.get("packages", [])}
    banned = re.compile(r"^(snapd|cloud-init.*|firefox.*|thunderbird.*|ubuntu-pro.*|ubuntu-advantage-tools|yaru-.*|ubuntu-session|ubuntu-settings|ubuntu-minimal|ubuntu-desktop.*|apport.*|whoopsie|unattended-upgrades|update-notifier.*|update-manager.*|gnome-software.*|yelp.*|ubuntu-docs)$")
    hits = sorted(n for n in names if banned.match(n))
    if hits:
        sys.exit(f"manifest 出现禁装包: {hits}")
    print(f"manifest 共 {len(names)} 个包，无禁装包（netplan.io 仅作为 network-manager 被动依赖并由 NetworkManager 接管）")
    PY

    echo "==> 校验首启标识、SSH 密钥、os-release 与 fstab"
    if compgen -G "$root/etc/ssh/ssh_host_*_key*" >/dev/null; then
        die "镜像里残留了 SSH 主机密钥"
    fi
    mid="$(cat "$root/etc/machine-id" 2>/dev/null || true)"
    [ -z "$mid" ] || [ "$mid" = "uninitialized" ] || die "/etc/machine-id 已预生成：$mid"

    grep -q '^NAME=' "$root/etc/os-release" || die "/etc/os-release 缺少 NAME"
    grep -q '^ID=' "$root/etc/os-release" || die "/etc/os-release 缺少 ID"
    grep -q '^ID_LIKE="ubuntu debian"' "$root/etc/os-release" || die "/etc/os-release 缺少 ID_LIKE"
    grep -q '^VERSION_CODENAME=resolute' "$root/etc/os-release" || die "/etc/os-release 缺少 VERSION_CODENAME=resolute"
    grep -q '^UBUNTU_CODENAME=resolute' "$root/etc/os-release" || die "/etc/os-release 缺少 UBUNTU_CODENAME=resolute"

    if awk '!/^[[:space:]]*(#|$)/ { if ($2 == "/") exit 1 }' "$root/etc/fstab"; then :; else
        die "/etc/fstab 不得包含 / 挂载条目"
    fi

    echo "==> 校验 GNOME/GDM 空闲自动休眠禁用策略"
    logind_dropin="$root/etc/systemd/logind.conf.d/90-no-idle-suspend.conf"
    [ -f "$logind_dropin" ] || die "缺少 logind 配置：$logind_dropin"
    grep -q '^IdleAction=ignore$' "$logind_dropin" || die "$logind_dropin 缺少 IdleAction=ignore"
    [ ! -e "$root/etc/systemd/sleep.conf.d/90-no-suspend.conf" ] || die "不应存在 sleep.conf.d 禁休眠配置（需保留手动挂起）"

    if [ -d "$root/usr/share/gdm/dconf" ]; then
        gdm_power="$root/usr/share/gdm/dconf/80-rk3588-power"
        [ -f "$gdm_power" ] || die "缺少 GDM dconf 配置：$gdm_power"
        grep -q "^sleep-inactive-ac-type='nothing'$" "$gdm_power" || die "$gdm_power 缺少 sleep-inactive-ac-type='nothing'"
        grep -q '^idle-dim=false$' "$gdm_power" || die "$gdm_power 缺少 idle-dim=false"
        grep -q '^idle-delay=uint32 0$' "$gdm_power" || die "$gdm_power 缺少 idle-delay=uint32 0"

        schema_override="$root/usr/share/glib-2.0/schemas/90-rk3588-power.gschema.override"
        [ -f "$schema_override" ] || die "缺少 GSettings override：$schema_override"
        lock_override="$root/usr/share/glib-2.0/schemas/90-rk3588-screenlock.gschema.override"
        [ -f "$lock_override" ] || die "缺少 GSettings override：$lock_override"

        check_gsetting() {
            local schema="$1" key="$2" want="$3" got
            got="$(GSETTINGS_BACKEND=memory unshare -Ur chroot "$root" \
                gsettings get "$schema" "$key")"
            [ "$got" = "$want" ] || die "GSettings $schema $key 预期 $want，实际 $got"
        }
        check_gsetting org.gnome.settings-daemon.plugins.power sleep-inactive-ac-type "'nothing'"
        check_gsetting org.gnome.settings-daemon.plugins.power sleep-inactive-ac-timeout "0"
        check_gsetting org.gnome.settings-daemon.plugins.power sleep-inactive-battery-type "'nothing'"
        check_gsetting org.gnome.settings-daemon.plugins.power sleep-inactive-battery-timeout "0"
        check_gsetting org.gnome.settings-daemon.plugins.power idle-dim "false"
        check_gsetting org.gnome.desktop.screensaver lock-enabled "false"
        check_gsetting org.gnome.desktop.screensaver ubuntu-lock-on-suspend "false"
        check_gsetting org.gnome.desktop.lockdown disable-lock-screen "true"
        check_gsetting org.gnome.desktop.session idle-delay "uint32 0"
    fi
    echo "check-image: ALL PASS"
