# 分区种子与整机 update.img 打包配方。
# 变量写在配方名后面（just pack BOOT_REV=2 UBOOT=new），bash 配方开头引入 scripts/lib.sh 和 boards/rk3588/common.sh。

# 按 boards/rk3588/pack/seeds.conf 生成最小 ext4 数据分区种子（oem.img、userdata.img，仅含 lost+found）。
# 变量：BOOT_REV=1|2、UBOOT=stock|new（接受但不影响种子内容，方便流水线统一传参）
[group('发布件')]
[positional-arguments]
seeds *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    . '{{justfile_directory()}}/boards/rk3588/common.sh'
    vars BOOT_REV=1 UBOOT=stock -- "$@"
    cd "$REPO"

    param="$(parameter_file)"
    param_load "$param"
    mkdir -p "$release_dir"
    empty_dir="$(mktemp -d)"
    trap 'rm -rf "$empty_dir"' EXIT

    while read -r name fstype size label _rest; do
        [ -n "${name:-}" ] || continue
        case "$name" in \#*) continue ;; esac
        [ "$fstype" = "ext4" ] || die "seeds.conf 暂只支持 ext4：$name ($fstype)"
        if [ "$size" = "max" ]; then
            sectors="$(part_sectors "$name")"
            size_kb=$((sectors / 2))
        else
            case "$size" in
                *M) size_kb=$(( ${size%M} * 1024 )) ;;
                *K) size_kb=$(( ${size%K} )) ;;
                *)  die "无法解析种子大小：$size" ;;
            esac
        fi
        out_img="$release_dir/${name}.img"
        rm -f "$out_img"
        /sbin/mke2fs -t ext4 -d "$empty_dir" -E root_owner=0:0 -b 4096 -L "$label" "$out_img" "${size_kb}K" >/dev/null
        /sbin/tune2fs -c 0 -i 0 "$out_img" >/dev/null
        echo "已生成种子：$out_img (${size_kb} KiB, label=$label)"
    done < boards/rk3588/pack/seeds.conf

# 将本次产出的 boot/rootfs/oem/userdata/uboot 替换进 SDK output/firmware/ 打包成 update.img，再恢复原链接（宿主机执行）。
# 变量：BOOT_REV=1|2、UBOOT=stock|new
[group('发布件')]
[positional-arguments]
pack *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    . '{{justfile_directory()}}/boards/rk3588/common.sh'
    require_host pack
    vars BOOT_REV=1 UBOOT=stock -- "$@"
    cd "$REPO"

    [ "$UBOOT" = "stock" ] || [ "$UBOOT" = "new" ] || die "UBOOT 只能取 stock 或 new，收到：$UBOOT"
    just uboot-stock-copy

    boot_img="$REPO/$release_dir/boot-r${BOOT_REV}.img"
    rootfs_img="$REPO/$release_dir/rootfs.img"
    oem_img="$REPO/$release_dir/oem.img"
    userdata_img="$REPO/$release_dir/userdata.img"
    uboot_img="$REPO/out/uboot/uboot-${UBOOT}.img"
    param="$(parameter_file)"

    for f in "$boot_img" "$rootfs_img" "$oem_img" "$userdata_img" "$uboot_img" "$param"; do
        [ -s "$f" ] || die "打包缺少产物：$f"
    done

    fw_dir="$sdk_root/output/firmware"
    [ -d "$fw_dir" ] || die "找不到 SDK 固件目录：$fw_dir"

    # 记录原有链接目标并在退出时无条件恢复
    declare -A orig_target=()
    keys=(boot.img rootfs.img oem.img userdata.img uboot.img parameter.txt)
    for k in "${keys[@]}"; do
        if [ -L "$fw_dir/$k" ]; then
            orig_target[$k]="$(readlink "$fw_dir/$k")"
        fi
    done
    restore_links() {
        for k in "${!orig_target[@]}"; do
            ln -sfn "${orig_target[$k]}" "$fw_dir/$k"
        done
    }
    trap restore_links EXIT

    ln -sfn "$boot_img"     "$fw_dir/boot.img"
    ln -sfn "$rootfs_img"   "$fw_dir/rootfs.img"
    ln -sfn "$oem_img"      "$fw_dir/oem.img"
    ln -sfn "$userdata_img" "$fw_dir/userdata.img"
    ln -sfn "$uboot_img"    "$fw_dir/uboot.img"
    ln -sfn "$param"        "$fw_dir/parameter.txt"

    (cd "$sdk_root" && ./build.sh updateimg)

    out_upd="$REPO/$release_dir/update-r${BOOT_REV}-${UBOOT}.img"
    [ -s "$sdk_root/output/update/Image/update.img" ] || die "未找到打包结果：$sdk_root/output/update/Image/update.img"
    cp -f "$sdk_root/output/update/Image/update.img" "$out_upd"
    echo "已生成整包发布件：$out_upd"

# 校验打包清单里的所有镜像存在且不超过 parameter.txt 分区大小限制
[group('发布件')]
check-pack:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    . '{{justfile_directory()}}/boards/rk3588/common.sh'
    cd "$REPO"

    param="$(parameter_file)"
    param_load "$param"
    pkg_file="$sdk_root/tools/linux/Linux_Pack_Firmware/rockdev/rk3588-package-file"
    [ -s "$pkg_file" ] || die "找不到 package-file：$pkg_file"

    check_size() {
        local part="$1" file="$2"
        [ -s "$file" ] || die "分区 $part 镜像缺失或为空：$file"
        local i=$(( $(part_index "$part") - 1 ))
        if [ -n "${PART_SIZE[i]}" ]; then
            local max_bytes=$(( ${PART_SIZE[i]} * 512 ))
            local actual
            actual="$(stat -Lc %s "$file")"
            [ "$actual" -le "$max_bytes" ] || die "$part ($file) 大小 ${actual}B 超出分区上限 ${max_bytes}B"
            echo "  ok  $part: ${actual}B <= ${max_bytes}B ($file)"
        else
            echo "  ok  $part: $(stat -Lc %s "$file")B (grow partition, $file)"
        fi
    }

    check_size uboot "$REPO/out/uboot/uboot-stock.img"
    check_size boot "$REPO/$release_dir/boot-r1.img"
    check_size rootfs "$REPO/$release_dir/rootfs.img"
    check_size oem "$REPO/$release_dir/oem.img"
    check_size userdata "$REPO/$release_dir/userdata.img"
    [ -s "$REPO/$release_dir/update-r1-stock.img" ] || die "缺少整包：$release_dir/update-r1-stock.img"
    echo "check-pack: ALL PASS"
