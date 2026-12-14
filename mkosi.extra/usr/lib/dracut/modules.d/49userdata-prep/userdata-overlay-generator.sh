#!/bin/sh

command -v getarg > /dev/null || . /lib/dracut-lib.sh
command -v dev_unit_name > /dev/null || . /lib/dracut-dev-lib.sh
command -v get_rd_overlay > /dev/null || . /lib/overlayfs-lib.sh

GENERATOR_DIR="$1"
[ -n "$GENERATOR_DIR" ] || exit 1

overlay=$(get_rd_overlay 2>/dev/null || getarg overlayroot 2>/dev/null || true)
case "$overlay" in
    LABEL=* | UUID=* | PARTLABEL=* | PARTUUID=* | /dev/*)
        dev=$(label_uuid_to_dev "$overlay")
        unit=$(dev_unit_name "$dev")

        mkdir -p \
            "$GENERATOR_DIR/initrd.target.wants" \
            "$GENERATOR_DIR/${unit}.device.d" \
            "$GENERATOR_DIR/dracut-pre-mount.service.d" \
            "$GENERATOR_DIR/dracut-pre-pivot.service.d"

        ln -sf "../${unit}.device" "$GENERATOR_DIR/initrd.target.wants/${unit}.device"

        cat > "$GENERATOR_DIR/${unit}.device.d/timeout.conf" <<EOF
[Unit]
JobTimeoutSec=15s
JobRunningTimeoutSec=15s
EOF

        cat > "$GENERATOR_DIR/dracut-pre-mount.service.d/after-userdata.conf" <<EOF
[Unit]
Wants=${unit}.device
After=systemd-udev-trigger.service ${unit}.device
EOF

        cat > "$GENERATOR_DIR/dracut-pre-pivot.service.d/after-userdata.conf" <<EOF
[Unit]
Wants=${unit}.device
After=${unit}.device
EOF
        ;;
esac

exit 0
