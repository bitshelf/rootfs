#!/bin/bash

check() {
    return 0
}

depends() {
    echo "overlayfs"
}

install() {
    inst_multiple e2fsck resize2fs blkid
    # shellcheck disable=SC2154
    inst_script "$moddir/userdata-overlay-generator.sh" "$systemdutildir/system-generators/userdata-overlay-generator"
    inst_hook cmdline 60 "$moddir/parse-userdata.sh"
    inst_hook pre-mount 00 "$moddir/00-userdata-prep.sh"
    inst_hook pre-pivot 00 "$moddir/00-userdata-prep.sh"
}
