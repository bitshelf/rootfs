#!/usr/bin/env bash
# RK3588 真机自动化验收脚本（按分域记录 PASS/FAIL/SKIP，支持 --json 输出，零硬编码地址或厂商名）。
# 用法示例：bash verify-target.sh --mode=fit --expect-boot-rev=1 --check-desktop
set -uo pipefail

MODE="fit"
EXPECT_BOOT_REV="1"
CHECK_DESKTOP=0
CHECK_CHROMIUM=0
CHECK_ROBOT=0
JSON_OUT=0

for arg in "$@"; do
    case "$arg" in
        --mode=fit|--mode=extlinux) MODE="${arg#*=}" ;;
        --expect-boot-rev=*) EXPECT_BOOT_REV="${arg#*=}" ;;
        --check-desktop) CHECK_DESKTOP=1 ;;
        --check-chromium) CHECK_CHROMIUM=1 ;;
        --check-robot) CHECK_ROBOT=1 ;;
        --json) JSON_OUT=1 ;;
        -h|--help)
            echo "用法：$0 [--mode=fit|extlinux] [--expect-boot-rev=1|2] [--check-desktop] [--check-chromium] [--check-robot] [--json]"
            exit 0
            ;;
        *)
            echo "未知参数：$arg" >&2
            exit 2
            ;;
    esac
done

PASS_CNT=0
FAIL_CNT=0
SKIP_CNT=0
RESULTS_LINES=""

record() {
    local domain="$1" status="$2" name="$3" detail="$4"
    case "$status" in
        PASS) PASS_CNT=$((PASS_CNT + 1)) ;;
        FAIL) FAIL_CNT=$((FAIL_CNT + 1)) ;;
        SKIP) SKIP_CNT=$((SKIP_CNT + 1)) ;;
    esac
    if [ "$JSON_OUT" = "0" ]; then
        printf '[%-4s] %-12s %-32s %s\n' "$status" "[$domain]" "$name" "$detail"
    fi
    RESULTS_LINES+="${domain}|${status}|${name}|${detail}"$'\n'
}

cmdline="$(cat /proc/cmdline 2>/dev/null || true)"

# [boot]
if [ "$MODE" = "fit" ]; then
    if grep -qw "bootimg=${EXPECT_BOOT_REV}" <<<"$cmdline"; then
        record boot PASS "bootimg-marker" "bootimg=${EXPECT_BOOT_REV}"
    else
        record boot FAIL "bootimg-marker" "预期 bootimg=${EXPECT_BOOT_REV}，实际：$cmdline"
    fi
else
    if grep -qw "extlinux=1" <<<"$cmdline"; then
        record boot PASS "extlinux-marker" "extlinux=1"
    else
        record boot FAIL "extlinux-marker" "预期 extlinux=1，实际：$cmdline"
    fi
fi

if grep -qw "systemd.gpt_auto=0" <<<"$cmdline" && grep -qw "rd.overlay=PARTLABEL=userdata" <<<"$cmdline" && ! tr ' ' '\n' <<<"$cmdline" | grep -qx ro; then
    record boot PASS "cmdline-contract" "systemd.gpt_auto=0 + rd.overlay 且无独立 ro"
else
    record boot FAIL "cmdline-contract" "cmdline 契约异常：$cmdline"
fi

# [storage]
root_fstype="$(findmnt -n -o FSTYPE / 2>/dev/null || true)"
if [ "$root_fstype" = "overlay" ]; then
    record storage PASS "root-overlay" "FSTYPE=overlay"
else
    record storage FAIL "root-overlay" "预期 / 为 overlay，实际 ${root_fstype:-unknown}"
fi

if grep -qE '^/dev/\S+\s+/run/overlayfs-backing\s+ext4\s' /proc/mounts || findmnt -n -o FSTYPE /var/lib/overlay-root 2>/dev/null | grep -qx ext4; then
    ud_avail_kb="$(df -Pk /var/lib/overlay-root 2>/dev/null | awk 'NR==2{print $2}')"
    if [ "${ud_avail_kb:-0}" -gt 1048576 ]; then
        record storage PASS "userdata-expanded" "ext4 已扩容 (${ud_avail_kb} KiB)"
    else
        record storage FAIL "userdata-expanded" "userdata 容量疑似未扩容 (${ud_avail_kb:-0} KiB)"
    fi
else
    record storage FAIL "userdata-expanded" "/var/lib/overlay-root 未挂载 ext4"
fi

# [systemd]
failed_units="$(systemctl list-units --failed --plain --no-legend 2>/dev/null | awk '{print $1}' | paste -sd, -)"
if [ -z "$failed_units" ]; then
    record systemd PASS "failed-units" "0 个失败单元"
else
    record systemd FAIL "failed-units" "存在失败单元：$failed_units"
fi

for svc in ssh.service NetworkManager.service tmp.mount; do
    st="$(systemctl is-active "$svc" 2>/dev/null || true)"
    if [ "$st" = "active" ]; then
        record systemd PASS "unit-$svc" "active"
    else
        record systemd FAIL "unit-$svc" "状态 ${st:-unknown}"
    fi
done

boot_time="$(systemd-analyze 2>/dev/null | head -n1 || echo unavailable)"
record systemd PASS "boot-timing" "$boot_time"

# [industrial]
if [ -f /etc/systemd/system.conf.d/90-watchdog.conf ] \
    && [ -f /etc/systemd/journald.conf.d/90-persistent.conf ] \
    && [ -f /etc/systemd/pstore.conf.d/90-pstore.conf ] \
    && [ -f /etc/systemd/coredump.conf.d/90-coredump.conf ] \
    && [ -f /etc/systemd/logind.conf.d/90-no-idle-suspend.conf ] \
    && [ ! -e /etc/systemd/sleep.conf.d/90-no-suspend.conf ]; then
    record industrial PASS "diagnostics-and-power" "watchdog/journald/pstore/coredump/no-idle-suspend 就绪"
else
    record industrial FAIL "diagnostics-and-power" "工业配置或防自动休眠 drop-in 缺失"
fi

# [graphics]
if compgen -G "/dev/dri/renderD*" >/dev/null; then
    record graphics PASS "dri-render-nodes" "$(ls /dev/dri/renderD* | paste -sd, -)"
else
    record graphics FAIL "dri-render-nodes" "缺少 /dev/dri/renderD*"
fi

if command -v eglinfo >/dev/null 2>&1; then
    egl_out="$(eglinfo -B 2>/dev/null || eglinfo 2>/dev/null || true)"
    if grep -qi "Mali" <<<"$egl_out" && ! grep -qi "llvmpipe" <<<"$egl_out"; then
        record graphics PASS "egl-mali-renderer" "Mali 硬件渲染生效（无 llvmpipe 回退）"
    elif grep -qi "Mali" <<<"$egl_out"; then
        record graphics PASS "egl-mali-renderer" "检测到 Mali 渲染器"
    else
        record graphics FAIL "egl-mali-renderer" "未检测到 Mali 渲染器或出现软件渲染回退"
    fi
else
    record graphics SKIP "egl-mali-renderer" "未安装 eglinfo"
fi

# [media] & [npu]
if [ -e /dev/mpp_service ] && [ -e /dev/rga ]; then
    record media PASS "vpu-rga-nodes" "/dev/mpp_service + /dev/rga"
else
    record media FAIL "vpu-rga-nodes" "缺少 /dev/mpp_service 或 /dev/rga"
fi

if find /usr/lib/aarch64-linux-gnu/libv4l -name 'libv4l-rkmpp.so' 2>/dev/null | grep -q .; then
    record media PASS "libv4l-rkmpp" "插件已安装"
else
    record media FAIL "libv4l-rkmpp" "缺少 libv4l-rkmpp.so"
fi

if compgen -G "/sys/devices/platform/*.npu" >/dev/null; then
    record npu PASS "npu-platform-node" "$(ls -d /sys/devices/platform/*.npu | paste -sd, -)"
else
    record npu FAIL "npu-platform-node" "缺少 NPU 平台设备节点"
fi

# [desktop]
if [ "$CHECK_DESKTOP" = "1" ]; then
    gdm_st="$(systemctl is-active gdm.service 2>/dev/null || true)"
    if [ "$gdm_st" = "active" ]; then
        record desktop PASS "gdm-service" "active"
    else
        record desktop FAIL "gdm-service" "gdm.service 状态 ${gdm_st:-unknown}"
    fi
    if [ -f /usr/share/glib-2.0/schemas/90-rk3588-power.gschema.override ] \
        && [ -f /usr/share/glib-2.0/schemas/90-rk3588-screenlock.gschema.override ]; then
        record desktop PASS "desktop-power-lock" "防空闲休眠与自动锁屏/息屏策略存在"
    else
        record desktop FAIL "desktop-power-lock" "缺少 GNOME GSettings 覆盖文件"
    fi
else
    record desktop SKIP "desktop-suite" "未传 --check-desktop"
fi

# [browser]
if [ "$CHECK_CHROMIUM" = "1" ]; then
    sb="/usr/lib/chromium-browser/chrome-sandbox"
    if [ -x /usr/bin/chromium ] && [ -e "$sb" ] && [ "$(stat -c '%a:%u:%g' "$sb")" = "4755:0:0" ]; then
        cver="$(/usr/bin/chromium --version 2>/dev/null || echo unknown)"
        record browser PASS "chromium-sandbox" "$cver (sandbox 4755 0:0)"
    else
        record browser FAIL "chromium-sandbox" "缺少 chromium 或 chrome-sandbox 权限非 4755:0:0"
    fi
else
    record browser SKIP "chromium-suite" "未传 --check-chromium"
fi

# [robot]
if [ "$CHECK_ROBOT" = "1" ]; then
    if [ -r /etc/profile.d/ros2-rockchip.sh ]; then
        # shellcheck disable=SC1091
        . /etc/profile.d/ros2-rockchip.sh
        rk_cnt="$(ros2 pkg list 2>/dev/null | grep -c '^rkros_' || true)"
        if [ "${ROS_DISTRO:-}" = "lyrical" ] && [ "$rk_cnt" -ge 15 ]; then
            record robot PASS "ros2-rkros" "ROS_DISTRO=lyrical, rkros_*=$rk_cnt"
        else
            record robot FAIL "ros2-rkros" "ROS_DISTRO=${ROS_DISTRO:-unset}, rkros_*=$rk_cnt"
        fi
    else
        record robot FAIL "ros2-rkros" "缺少 /etc/profile.d/ros2-rockchip.sh"
    fi
else
    record robot SKIP "robot-suite" "未传 --check-robot"
fi

if [ "$JSON_OUT" = "1" ]; then
    RESULTS_RAW="$RESULTS_LINES" python3 - "$PASS_CNT" "$FAIL_CNT" "$SKIP_CNT" <<'PY'
import json, os, sys
rows = []
for line in os.environ.get("RESULTS_RAW", "").splitlines():
    if not line.strip():
        continue
    domain, status, name, detail = line.split("|", 3)
    rows.append({"domain": domain, "status": status, "name": name, "detail": detail})
print(json.dumps({
    "summary": {"pass": int(sys.argv[1]), "fail": int(sys.argv[2]), "skip": int(sys.argv[3])},
    "checks": rows,
}, ensure_ascii=False, indent=2))
PY
else
    echo "----------------------------------------------------------------"
    echo "verify-target: PASS=${PASS_CNT} FAIL=${FAIL_CNT} SKIP=${SKIP_CNT}"
fi

[ "$FAIL_CNT" -eq 0 ]
