#!/usr/bin/env bash
# 无 SDK 依赖的 ARM64 镜像静态校验 + 确定性复核 + 合规清单 + systemd-nspawn 真实启动冒烟。
# 参考 nspawn/mkosi-definitions/.github/boot-check.sh、Red Hat bootc container lint 与 Debian 可复现校验。
# 用法：sudo tests/ci/boot-check.sh <rootfs.tar> <rootfs.img> <rootfs.manifest>
set -euo pipefail

if [ "$#" -ne 3 ]; then
    echo "用法：$0 <rootfs.tar> <rootfs.img> <rootfs.manifest>" >&2
    exit 2
fi

TAR_PATH="$1"
IMG_PATH="$2"
MANIFEST_PATH="$3"

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
MACHINE="praxos-smoke-$$"
VETH="ve-${MACHINE}"
WORK="$(mktemp -d /var/tmp/praxos-boot-check.XXXXXX)"

fail() {
    echo "FAIL: $*" >&2
    if [ -n "${GITHUB_ACTIONS:-}" ]; then
        echo "::error::boot-check: $*"
    fi
    exit 1
}

cleanup() {
    systemctl stop "${MACHINE}.service" 2>/dev/null || true
    ip link del "$VETH" 2>/dev/null || true
    rm -rf "$WORK"
}
trap cleanup EXIT

for req in "$TAR_PATH" "$IMG_PATH" "$MANIFEST_PATH"; do
    [ -s "$req" ] || fail "缺少必要产物：$req"
done

echo "==> 1/5 EROFS 完整性、压缩算法、属主与确定性校验"
fsck.erofs "$IMG_PATH"
dump.erofs "$IMG_PATH" | grep -qi "lz4" || fail "$IMG_PATH 未使用 lz4 压缩"

stat_erofs_uid_gid() {
    local p="$1" out
    out="$(dump.erofs --path="$p" "$IMG_PATH")" || fail "dump.erofs 读取 $p 失败"
    grep -oE 'Uid:\s*[0-9]+\s+Gid:\s*[0-9]+' <<<"$out" | head -n1
}

grep -Eq 'Uid:\s*0\s+Gid:\s*0' <<<"$(stat_erofs_uid_gid /)" || fail "/ 属主非 0:0"
grep -Eq 'Uid:\s*0\s+Gid:\s*0' <<<"$(stat_erofs_uid_gid /usr/bin/mount)" || fail "/usr/bin/mount 属主非 0:0"
grep -Eq 'Uid:\s*0\s+Gid:\s*0' <<<"$(stat_erofs_uid_gid /usr/bin/login)" || fail "/usr/bin/login 属主非 0:0"
shadow_ug="$(stat_erofs_uid_gid /etc/shadow)"
grep -Eq 'Uid:\s*0\s+Gid:\s*[1-9][0-9]*' <<<"$shadow_ug" || fail "/etc/shadow 属主异常：$shadow_ug"

img_sha="$(sha256sum "$IMG_PATH" | cut -d' ' -f1)"
img_uuid="$(dump.erofs "$IMG_PATH" | sed -n 's/^Filesystem UUID:[[:space:]]*//p' | head -n1)"
repro_args=(--tar=f -zlz4 -T 0)
if [ -n "$img_uuid" ]; then
    repro_args+=(-U "$img_uuid")
fi
mkfs.erofs "${repro_args[@]}" "$WORK/repro.img" "$TAR_PATH" >/dev/null
repro_sha="$(sha256sum "$WORK/repro.img" | cut -d' ' -f1)"
[ "$img_sha" = "$repro_sha" ] || fail "EROFS 非确定性构建：$img_sha != $repro_sha"
rm -f "$WORK/repro.img"
echo "  ok  EROFS 可复现 SHA256=$img_sha (UUID=${img_uuid:-auto})"

echo "==> 2/5 解包根文件系统树并检验首启纯净度与配置契约"
mkdir -p "$WORK/root"
tar --numeric-owner --xattrs --xattrs-include='*' -xf "$TAR_PATH" -C "$WORK/root"

python3 - "$MANIFEST_PATH" <<'PY'
import json, re, sys
data = json.load(open(sys.argv[1]))
names = {p["name"] for p in data.get("packages", [])}
banned = re.compile(r"^(snapd|cloud-init.*|firefox.*|thunderbird.*|ubuntu-pro.*|ubuntu-advantage-tools|yaru-.*|ubuntu-session|ubuntu-settings|ubuntu-minimal|ubuntu-desktop.*|apport.*|whoopsie|unattended-upgrades|update-notifier.*|update-manager.*|gnome-software.*|yelp.*|ubuntu-docs)$")
hits = sorted(n for n in names if banned.match(n))
if hits:
    sys.exit(f"manifest 出现禁装包: {hits}")
print(f"  ok  manifest 共 {len(names)} 个包，零禁装包")
PY

if compgen -G "$WORK/root/etc/ssh/ssh_host_*_key*" >/dev/null; then
    fail "镜像树内残留了 SSH 主机密钥"
fi
mid="$(cat "$WORK/root/etc/machine-id" 2>/dev/null || true)"
[ -z "$mid" ] || [ "$mid" = "uninitialized" ] || fail "/etc/machine-id 已预生成：$mid"

if compgen -G "$WORK/root/var/cache/apt/archives/*.deb" >/dev/null; then
    fail "/var/cache/apt/archives 存在未清理的 .deb 缓存"
fi
if find "$WORK/root/tmp" -mindepth 1 -maxdepth 1 2>/dev/null | grep -q .; then
    fail "/tmp 目录应为空，实际存在残留"
fi
if [ -d "$WORK/root/lib/modules" ]; then
    mod_dirs="$(find "$WORK/root/lib/modules" -mindepth 1 -maxdepth 1 -type d | wc -l)"
    [ "$mod_dirs" -le 1 ] || fail "/lib/modules 存在多于 1 个内核目录（$mod_dirs）"
fi

grep -q '^ID=praxos$' "$WORK/root/etc/os-release" || fail "/etc/os-release 缺少 ID=praxos"
grep -q '^ID_LIKE="ubuntu debian"$' "$WORK/root/etc/os-release" || fail "/etc/os-release 缺少 ID_LIKE"
grep -q '^VERSION_CODENAME=resolute$' "$WORK/root/etc/os-release" || fail "/etc/os-release 缺少 VERSION_CODENAME=resolute"
grep -q '^UBUNTU_CODENAME=resolute$' "$WORK/root/etc/os-release" || fail "/etc/os-release 缺少 UBUNTU_CODENAME=resolute"

if awk '!/^[[:space:]]*(#|$)/ { if ($2 == "/") exit 1 }' "$WORK/root/etc/fstab"; then :; else
    fail "/etc/fstab 不得包含 / 挂载条目"
fi

echo "==> 3/5 生成并校验 licenses.tsv 合规清单"
python3 "$REPO/scripts/licenses.py" --output "$WORK/licenses.tsv" --tree "$WORK/root"
python3 "$REPO/scripts/licenses.py" --check "$WORK/licenses.tsv" --tree "$WORK/root"
if [ -n "${LICENSES_OUT:-}" ]; then
    mkdir -p "$(dirname "$LICENSES_OUT")"
    cp -f "$WORK/licenses.tsv" "$LICENSES_OUT"
fi
pkg_total="$(( $(wc -l < "$WORK/licenses.tsv") - 1 ))"

echo "==> 4/5 使用 systemd-nspawn 启动系统并轮询服务就绪"
cat > "$WORK/host0.network" <<'EOF'
[Match]
Name=host0

[Network]
Address=10.99.0.2/24
Gateway=10.99.0.1
LinkLocalAddressing=no
IPv6AcceptRA=no
EOF

cat > "$WORK/netplan-container.conf" <<'EOF'
[Unit]
ConditionVirtualization=!container
EOF

start_ts="$(date +%s)"
systemd-run --quiet --collect --unit="$MACHINE" \
    systemd-nspawn --quiet --directory="$WORK/root" --machine="$MACHINE" --boot \
    --network-veth \
    --bind-ro="$WORK/host0.network:/run/systemd/network/10-host0.network" \
    --bind-ro="$WORK/netplan-container.conf:/run/systemd/system/netplan-configure.service.d/10-nspawn.conf"

i=0
until ip link show "$VETH" >/dev/null 2>&1; do
    i=$((i + 1))
    [ "$i" -le 30 ] || fail "systemd-nspawn 未创建 $VETH"
    sleep 1
done
ip link set "$VETH" up
ip address replace 10.99.0.1/24 dev "$VETH"

i=0
until [ -n "$(systemctl -M "$MACHINE" is-system-running 2>/dev/null || true)" ]; do
    i=$((i + 1))
    if [ "$i" -gt 60 ]; then
        journalctl -u "${MACHINE}.service" --no-pager -n 100 || true
        fail "容器内 D-Bus 在 60s 内未响应"
    fi
    sleep 1
done

state="$(timeout 180 systemctl -M "$MACHINE" is-system-running --wait 2>/dev/null || true)"
boot_secs="$(( $(date +%s) - start_ts ))"
echo "  system state: ${state:-no-answer} (${boot_secs}s)"
if [ "$state" != "running" ]; then
    systemctl -M "$MACHINE" list-jobs --no-pager || true
    failed_units="$(systemctl -M "$MACHINE" list-units --failed --plain --no-legend | awk '{print $1}' | paste -sd, -)"
    while IFS= read -r unit; do
        [ -n "$unit" ] && systemctl -M "$MACHINE" status "$unit" --no-pager --full --lines=30 || true
    done < <(systemctl -M "$MACHINE" list-units --failed --plain --no-legend | awk '{print $1}')
    systemd-run -M "$MACHINE" --quiet --wait --pipe journalctl -b --no-pager -n 40 >&2 || true
    fail "systemd 状态为 '${state:-no-answer}'，失败单元：${failed_units:-none}"
fi

echo "==> 5/5 校验首启服务、命令执行与 logind 登录会话"
systemd-run -M "$MACHINE" --quiet --wait /bin/sh -c 'ls /etc/ssh/ssh_host_*_key >/dev/null' \
    || fail "未在首启生成 SSH 主机密钥"
nm_state="$(systemctl -M "$MACHINE" is-active NetworkManager.service 2>/dev/null || true)"
[ "$nm_state" = "active" ] || fail "NetworkManager.service 状态为 ${nm_state:-unknown}，预期 active"
ssh_svc_state="$(systemctl -M "$MACHINE" is-active ssh.service 2>/dev/null || true)"
ssh_sock_state="$(systemctl -M "$MACHINE" is-active ssh.socket 2>/dev/null || true)"
if [ "$ssh_svc_state" != "active" ] && [ "$ssh_sock_state" != "active" ]; then
    fail "ssh.service (${ssh_svc_state:-unknown}) 与 ssh.socket (${ssh_sock_state:-unknown}) 均未 active"
fi
systemd-run -M "$MACHINE" --quiet --wait /usr/bin/true || fail "systemd-run -M 执行命令失败"

# shellcheck disable=SC2016
probe='
missing=
[ -n "${XDG_SESSION_ID:-}" ] || missing="$missing logind-session"
[ -n "${XDG_RUNTIME_DIR:-}" ] || missing="$missing runtime-directory"
[ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ] || missing="$missing session-bus"
manager=$(systemctl --user is-system-running --wait 2>&1 | head -n 1 || true)
[ "$manager" = "running" ] || missing="$missing user-manager($manager)"
echo "missing:${missing:- nothing}"
'
systemd-run -M "$MACHINE" --quiet --wait /bin/sh -c 'useradd -m ci-smoke' || fail "useradd ci-smoke 失败"
for user in root ci-smoke; do
    out="$(timeout 120 machinectl shell -q "${user}@${MACHINE}" /bin/sh -c "$probe" </dev/null 2>&1 | tr -d '\r' || true)"
    missing="$(printf '%s\n' "$out" | sed -n 's/.*missing: //p' | tail -n 1)"
    if [ "$missing" != "nothing" ]; then
        printf '%s\n' "$out" >&2
        systemd-run -M "$MACHINE" --quiet --wait --pipe journalctl -b --no-pager -n 40 >&2 || true
        fail "以 ${user} 登录失败，缺少：${missing:-no-shell}"
    fi
done

img_bytes="$(stat -c %s "$IMG_PATH")"
echo "boot-check: ALL PASS (packages=${pkg_total}, state=${state}, boot=${boot_secs}s, erofs=${img_bytes}B)"

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    cat >> "$GITHUB_STEP_SUMMARY" <<EOF
## ARM64 Boot Smoke 报告（\`ci-smoke\`）

| 检查项 | 结果 | 详情 |
| :--- | :--- | :--- |
| EROFS 完整性与 LZ4 | PASS | ${img_bytes} 字节，可复现 SHA256 \`${img_sha}\` |
| 首启纯净度与契约 | PASS | ${pkg_total} 个已装包，零禁装包，无残留密钥/\`machine-id\` |
| \`systemd-nspawn\` 启动 | PASS | 状态 \`${state}\`，耗时 ${boot_secs}s，\`ssh\` / \`NetworkManager\` active |
| 登录会话 (\`root\` & \`ci-smoke\`) | PASS | \`XDG_SESSION_ID\` + \`XDG_RUNTIME_DIR\` + \`user-manager=running\` |
EOF
fi
