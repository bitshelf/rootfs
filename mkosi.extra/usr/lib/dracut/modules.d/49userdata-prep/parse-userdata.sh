#!/bin/sh

command -v getarg > /dev/null || . /lib/dracut-lib.sh
command -v get_rd_overlay > /dev/null || . /lib/overlayfs-lib.sh

overlay=$(get_rd_overlay)
case "$overlay" in
    LABEL=* | UUID=* | PARTLABEL=* | PARTUUID=* | /dev/*)
        dev=$(label_uuid_to_dev "$overlay")
        wait_for_dev -n "$dev"
        ;;
esac
