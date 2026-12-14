#!/bin/sh

[ -e /run/userdata-prep.done ] && return 0

command -v getarg > /dev/null || . /lib/dracut-lib.sh
command -v get_rd_overlay > /dev/null || . /lib/overlayfs-lib.sh

getargbool 0 rd.overlay -d rd.live.overlay.overlayfs || return 0
overlay=$(get_rd_overlay 2>/dev/null || getarg overlayroot 2>/dev/null || true)
case "$overlay" in
    LABEL=* | UUID=* | PARTLABEL=* | PARTUUID=* | /dev/*)
        dev=$(label_uuid_to_dev "$overlay")
        ;;
    *)
        return 0
        ;;
esac

[ -b "$dev" ] || return 0
if ismounted "$dev"; then
    : > /run/userdata-prep.done
    return 0
fi

fstype=$(blkid -s TYPE -o value "$dev" 2>/dev/null || true)
if [ "$fstype" != "ext4" ]; then
    warn "userdata-prep: $dev filesystem is '${fstype:-unknown}', expected ext4; refusing to format"
    return 0
fi

info "userdata-prep: checking and expanding $dev"
e2fsck -p "$dev"
rc=$?
if [ "$rc" -ge 4 ]; then
    warn "userdata-prep: e2fsck on $dev failed (rc=$rc)"
    return 1
fi

resize2fs "$dev" || warn "userdata-prep: resize2fs on $dev returned $?"
: > /run/userdata-prep.done
