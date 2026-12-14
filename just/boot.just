# 启动链配方：SDK 准备、内核包、FIT 启动镜像、extlinux 覆盖套件、U-Boot 启动顺序。
# 配方变量写在配方名后面（just bootimg REV=2），bash 配方开头引入 scripts/lib.sh 和 boards/rk3588/common.sh。

# 宿主机幂等准备 SDK：留底 DTS 与 parameter.txt → 清理板级 DTS chosen/bootargs 根参数并重编 DTB → boot 扩到 128 MiB
[group('启动')]
sdk-prepare:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    . '{{justfile_directory()}}/boards/rk3588/common.sh'
    require_host sdk-prepare
    cd "$REPO"

    dts="$(board_dts)"
    param="$(parameter_file)"
    mkdir -p out/sdk

    # 1) 首次执行时留底原文件到 out/sdk/
    [ -f out/sdk/board.dts.orig ] || cp -a "$dts" out/sdk/board.dts.orig
    [ -f out/sdk/parameter.txt.orig ] || cp -a "$param" out/sdk/parameter.txt.orig

    # 2) 从板级 DTS 的 chosen/bootargs 去掉 root= / rootfstype= / rw，供 buildroot 共用（幂等）
    python3 - "$dts" <<'PY'
    import re, sys
    from pathlib import Path
    p = Path(sys.argv[1])
    text = p.read_text(encoding="utf-8")
    pat = re.compile(r'(chosen\s*\{[^}]*?bootargs\s*=\s*")([^"]*)(";)', re.S)
    m = pat.search(text)
    if not m:
        sys.exit(f"DTS 里找不到 chosen/bootargs: {p}")
    tokens = m.group(2).split()
    cleaned = [t for t in tokens if not t.startswith(("root=", "rootfstype=")) and t != "rw"]
    new_val = " ".join(cleaned)
    if new_val != m.group(2):
        new_text = text[:m.start(2)] + new_val + text[m.end(2):]
        p.write_text(new_text, encoding="utf-8")
        print(f"已更新 DTS chosen/bootargs: {p}")
    else:
        print(f"DTS chosen/bootargs 已是目标状态: {p}")
    PY

    # 3) 用 SDK 交叉工具链仅重编板级 DTB
    cc_dir="$(ls -d "$sdk_root"/prebuilts/gcc/linux-x86/aarch64/*-aarch64-none-linux-gnu/bin 2>/dev/null | sort -V | tail -n1)"
    [ -n "$cc_dir" ] || die "SDK 里找不到 aarch64 交叉编译器"
    dts_name="$(sdk_env RK_KERNEL_DTS_NAME)"
    arch="$(fact RK_KERNEL_ARCH arm64)"
    echo "==> 重编 DTB: ${arch}/boot/dts/rockchip/${dts_name}.dtb"
    make -C "$sdk_root/kernel" -j"$(nproc)" ARCH="$arch" CROSS_COMPILE="$cc_dir/aarch64-none-linux-gnu-" "rockchip/${dts_name}.dtb"

    # 4) 分区表 boot 从 64 MiB (0x20000) 扩到 128 MiB (0x40000)，从 rootfs 扣 64 MiB（幂等）
    tmp_param="$(mktemp)"
    trap 'rm -f "$tmp_param"' EXIT
    param_grow_boot "$param" 0x40000 rootfs > "$tmp_param"
    if ! cmp -s "$param" "$tmp_param"; then
        cp "$tmp_param" "$param"
        echo "已将 parameter.txt 的 boot 分区扩至 128 MiB（0x00040000 扇区）"
    else
        echo "parameter.txt 分区表已是目标状态"
    fi

# 用 nfpm 将 SDK 内核产物与元数据打成 linux-image-rk3588_<KVER>_arm64.deb 放进 mkosi.packages/
[group('启动')]
kernel-deb:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    . '{{justfile_directory()}}/boards/rk3588/common.sh'
    cd "$REPO"

    kver="$(kernel_release)"
    kver_deb="$(printf '%s' "$kver" | sed 's/[^0-9A-Za-z.+~:-]/-/g')"
    kimg="$(kernel_image)"
    kcfg="$sdk_root/kernel/.config"
    [ -s "$kimg" ] || die "找不到内核 Image：$kimg"
    [ -s "$kcfg" ] || die "找不到内核 .config：$kcfg"

    stage=".work/kernel-deb"
    rm -rf "$stage" && mkdir -p "$stage" "$packages_dir"
    cp "$sdk_root/kernel/modules.builtin" "$stage/modules.builtin"
    cp "$sdk_root/kernel/modules.builtin.modinfo" "$stage/modules.builtin.modinfo"
    : > "$stage/modules.dep"
    printf '%s\n' \
        'Format: https://www.debian.org/doc/packaging-manuals/copyright-format/1.0/' \
        'Upstream-Name: linux' \
        "Source: Rockchip Linux ${kver} SDK kernel tree" \
        '' \
        'Files: *' \
        'Copyright: Linux Kernel Contributors / Rockchip Electronics Co., Ltd.' \
        'License: GPL-2.0-only' \
        '' \
        'License: GPL-2.0-only' \
        ' On Debian systems, the complete text of the GNU General Public License' \
        ' version 2 can be found in /usr/share/common-licenses/GPL-2.' \
        > "$stage/copyright"

    rm -f "$packages_dir"/linux-image-rk3588_*_arm64.deb
    sed -e "s|@KVER@|$kver|g" \
        -e "s|@KVER_DEB@|$kver_deb|g" \
        -e "s|@KERNEL_IMG@|$kimg|g" \
        -e "s|@KERNEL_CFG@|$kcfg|g" \
        -e "s|@STAGE_DIR@|$stage|g" \
        packages/linux-image-rk3588/nfpm.yaml > "$stage/nfpm.yaml"
    nfpm pkg --config "$stage/nfpm.yaml" --packager deb --target "$packages_dir/"

# 生成 FIT 启动镜像 out/release/boot-r<REV>.img（< 128 MiB，含 fdt/kernel/ramdisk/resource 四节点）。变量：REV=1|2
[group('启动')]
[positional-arguments]
bootimg *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    . '{{justfile_directory()}}/boards/rk3588/common.sh'
    vars REV=1 -- "$@"
    cd "$REPO"

    kver="$(kernel_release)"
    param="$(parameter_file)"
    dtb_src="$(board_dtb)"
    kimg="$(kernel_image)"
    initrd="$(image_initrd "$kver")"
    res_orig="$sdk_root/kernel/resource.img"
    res_tool="$sdk_root/u-boot/tools/resource_tool"
    mkimg_bin="$sdk_root/rkbin/tools/mkimage"
    [ -s "$dtb_src" ] || die "找不到 DTB：$dtb_src"
    [ -s "$res_orig" ] || die "找不到 resource.img：$res_orig"
    [ -x "$res_tool" ] || die "找不到 resource_tool：$res_tool"
    [ -x "$mkimg_bin" ] || die "找不到 mkimage：$mkimg_bin"

    mkdir -p "$release_dir"
    work=".work/boot-r${REV}"
    rm -rf "$work" && mkdir -p "$work/res"
    cp -L "$dtb_src" "$work/rk-kernel.dtb"
    cmdline="$(board_cmdline "bootimg=${REV}" "$param")"
    fdtput -t s "$work/rk-kernel.dtb" /chosen bootargs "$cmdline"

    # 重建 resource.img：保证其中的 rk-kernel.dtb 与 FIT fdt 节点一致（SDK U-Boot 开启 CONFIG_ROCKCHIP_RESOURCE_IMAGE）
    (cd "$work/res" && "$res_tool" --unpack --image="$res_orig" >/dev/null)
    cp "$work/rk-kernel.dtb" "$work/res/out/rk-kernel.dtb"
    (cd "$work/res/out" && "$res_tool" --pack --image="$REPO/$work/resource.img" * >/dev/null)

    sed -e "s|@KERNEL_DTB@|$REPO/$work/rk-kernel.dtb|g" \
        -e "s|@KERNEL_IMG@|$kimg|g" \
        -e "s|@RAMDISK_IMG@|$REPO/$initrd|g" \
        -e "s|@RESOURCE_IMG@|$REPO/$work/resource.img|g" \
        boards/rk3588/boot.its > "$work/boot.its"

    out_img="$release_dir/boot-r${REV}.img"
    "$mkimg_bin" -f "$work/boot.its" -E -p 0x800 "$out_img"

    size="$(stat -c %s "$out_img")"
    max_bytes=$((128 * 1024 * 1024))
    [ "$size" -lt "$max_bytes" ] || die "$out_img 大小 (${size}B) 超出 128 MiB 上限 (${max_bytes}B)"
    echo "已生成 $out_img ($((size / 1024 / 1024)) MiB, ${size} 字节)"

# 在 out/extlinux/ 生成 userdata 分区覆盖套件（boot/extlinux/extlinux.conf + Image + DTB + initrd）
[group('启动')]
extlinux-kit:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    . '{{justfile_directory()}}/boards/rk3588/common.sh'
    cd "$REPO"

    kver="$(kernel_release)"
    param="$(parameter_file)"
    dtb_src="$(board_dtb)"
    dtb_base="$(basename "$dtb_src")"
    kimg="$(kernel_image)"
    initrd="$(image_initrd "$kver")"

    kit="out/extlinux"
    rm -rf "$kit" && mkdir -p "$kit/boot/extlinux" "$kit/boot/dtb/rockchip"
    cp -L "$kimg" "$kit/boot/Image"
    cp -L "$dtb_src" "$kit/boot/dtb/rockchip/$dtb_base"
    cp -L "$initrd" "$kit/boot/initrd.img-$kver"

    cmdline="$(board_cmdline "extlinux=1" "$param")"
    fdtput -t s "$kit/boot/dtb/rockchip/$dtb_base" /chosen bootargs "$cmdline"

    sed -e "s|@KERNEL_RELEASE@|$kver|g" \
        -e "s|@DTB_PATH@|rockchip/$dtb_base|g" \
        -e "s|@CMDLINE@|$cmdline|g" \
        boards/rk3588/extlinux.conf.in > "$kit/boot/extlinux/extlinux.conf"
    echo "已生成 extlinux 覆盖套件：$kit/"

# 留存 SDK 原厂 u-boot/uboot.img 到 out/uboot/uboot-stock.img（已存在则不覆盖）
[group('启动')]
uboot-stock-copy:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    cd "$REPO"
    mkdir -p out/uboot
    if [ -s out/uboot/uboot-stock.img ]; then
        echo "out/uboot/uboot-stock.img 已存在，保持不变"
        exit 0
    fi
    [ -s "$sdk_root/u-boot/uboot.img" ] || die "找不到原厂 U-Boot：$sdk_root/u-boot/uboot.img"
    cp -a "$sdk_root/u-boot/uboot.img" out/uboot/uboot-stock.img
    echo "已留存原厂 U-Boot：out/uboot/uboot-stock.img"

# 证明基线可复现：在未改源码下以固定 SOURCE_DATE_EPOCH 重编 U-Boot 两次并对比（宿主机执行）
[group('启动')]
uboot-baseline:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    . '{{justfile_directory()}}/boards/rk3588/common.sh'
    require_host uboot-baseline
    cd "$REPO"

    just uboot-stock-copy
    cfg="$(sdk_env RK_UBOOT_CFG)"
    cc_dir="$(ls -d "$sdk_root"/prebuilts/gcc/linux-x86/aarch64/*-aarch64-none-linux-gnu/bin 2>/dev/null | sort -V | tail -n1)"
    [ -n "$cc_dir" ] || die "SDK 里找不到 aarch64 交叉编译器"

    # 若头文件或 bootdev-uclass.c 之前被修改过，先从留底恢复干净基线再验证
    hdr="$(uboot_board_header)"
    bdev="$sdk_root/u-boot/boot/bootdev-uclass.c"
    [ -f out/sdk/uboot-board.h.orig ] || cp -a "$hdr" out/sdk/uboot-board.h.orig
    [ -f out/sdk/bootdev-uclass.c.orig ] || cp -a "$bdev" out/sdk/bootdev-uclass.c.orig
    cp -a out/sdk/uboot-board.h.orig "$hdr"
    cp -a out/sdk/bootdev-uclass.c.orig "$bdev"
    cp -a out/sdk/uboot-board.h.orig "$hdr"

    mkdir -p out/uboot
    export SOURCE_DATE_EPOCH=1700000000 TZ=UTC
    (cd "$sdk_root/u-boot" && ./make.sh "CROSS_COMPILE=$cc_dir/aarch64-none-linux-gnu-" "$cfg" >/dev/null)
    cp -a "$sdk_root/u-boot/uboot.img" out/uboot/uboot-baseline-1.img
    (cd "$sdk_root/u-boot" && ./make.sh "CROSS_COMPILE=$cc_dir/aarch64-none-linux-gnu-" "$cfg" >/dev/null)
    cp -a "$sdk_root/u-boot/uboot.img" out/uboot/uboot-baseline-2.img

    if cmp -s out/uboot/uboot-baseline-1.img out/uboot/uboot-baseline-2.img; then
        repro="基线可复现：相同 SOURCE_DATE_EPOCH 下两次构建逐字节一致"
    else
        repro="$(python3 - out/uboot/uboot-baseline-1.img out/uboot/uboot-baseline-2.img <<'PY'
    import gzip, subprocess, sys, tempfile
    from pathlib import Path

    def unpack(img, out_dir):
        res = []
        for i in range(16):
            p = out_dir / f"node{i}"
            r = subprocess.run(["dumpimage", "-T", "flat_dt", "-p", str(i), "-o", str(p), img],
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            if r.returncode != 0:
                break
            raw = p.read_bytes()
            if raw[:2] == b"\x1f\x8b":
                res.append((i, raw[:4] + b"\x00\x00\x00\x00" + raw[8:], gzip.decompress(raw)))
            else:
                res.append((i, raw, raw))
        return res

    with tempfile.TemporaryDirectory() as d:
        dp = Path(d)
        (dp / "a").mkdir(); (dp / "b").mkdir()
        a = unpack(sys.argv[1], dp / "a")
        b = unpack(sys.argv[2], dp / "b")
        if a and len(a) == len(b) and all(x[1] == y[1] and x[2] == y[2] for x, y in zip(a, b)):
            print("差异只来自时间戳：SDK fit_nodes.sh gzip -kf9 未带 -n 写入的 mtime 及其 FIT hash，全部解压载荷与 DTB 逐字节一致")
        else:
            sys.exit("两次基线构建存在载荷级非时间戳差异")
    PY
    )"
    fi
    stock_sha="$(sha256sum out/uboot/uboot-stock.img | cut -d' ' -f1)"
    base_sha="$(sha256sum out/uboot/uboot-baseline-1.img | cut -d' ' -f1)"
    printf 'reproducible=%s\nstock_sha256=%s\nbaseline_sha256=%s\n' "$repro" "$stock_sha" "$base_sha" > out/uboot/baseline.txt
    cat out/uboot/baseline.txt

# 打上单分区启动扫描补丁并重编 U-Boot → out/uboot/uboot-new.img（宿主机执行）
[group('启动')]
uboot:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    . '{{justfile_directory()}}/boards/rk3588/common.sh'
    require_host uboot
    cd "$REPO"

    just uboot-stock-copy
    mkdir -p out/sdk out/uboot
    hdr="$(uboot_board_header)"
    bdev="$sdk_root/u-boot/boot/bootdev-uclass.c"
    [ -f out/sdk/uboot-board.h.orig ] || cp -a "$hdr" out/sdk/uboot-board.h.orig
    [ -f out/sdk/bootdev-uclass.c.orig ] || cp -a "$bdev" out/sdk/bootdev-uclass.c.orig
    cp -a out/sdk/uboot-board.h.orig "$hdr"
    cp -a out/sdk/bootdev-uclass.c.orig "$bdev"

    param="$(parameter_file)"
    param_load "$param"
    ud_part="$(part_index userdata)"

    {
        python3 boards/rk3588/uboot/patch-bootcmd.py "$hdr" "$ud_part"
        python3 boards/rk3588/uboot/patch-bootdev.py "$bdev"
    } > /dev/null
    {
        diff -u out/sdk/uboot-board.h.orig "$hdr" || true
        diff -u out/sdk/bootdev-uclass.c.orig "$bdev" || true
    } > out/uboot/patch.diff

    cfg="$(sdk_env RK_UBOOT_CFG)"
    cc_dir="$(ls -d "$sdk_root"/prebuilts/gcc/linux-x86/aarch64/*-aarch64-none-linux-gnu/bin 2>/dev/null | sort -V | tail -n1)"
    [ -n "$cc_dir" ] || die "SDK 里找不到 aarch64 交叉编译器"

    (cd "$sdk_root/u-boot" && ./make.sh "CROSS_COMPILE=$cc_dir/aarch64-none-linux-gnu-" "$cfg")
    cp -a "$sdk_root/u-boot/uboot.img" out/uboot/uboot-new.img
    echo "已生成新 U-Boot：out/uboot/uboot-new.img（userdata 分区号=$ud_part）"

# 核对新编 U-Boot：仅修改预期文件、镜像含新 bootflow 命令且保留 boot_fit 回落、基线结论成立
[group('启动')]
uboot-check:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    . '{{justfile_directory()}}/boards/rk3588/common.sh'
    cd "$REPO"

    [ -s out/uboot/uboot-stock.img ] || die "缺少 out/uboot/uboot-stock.img"
    [ -s out/uboot/uboot-new.img ] || die "缺少 out/uboot/uboot-new.img"
    [ -f out/uboot/baseline.txt ] || die "缺少 out/uboot/baseline.txt，先跑 just uboot-baseline"
    grep -qE '逐字节一致|差异只来自时间戳' out/uboot/baseline.txt || die "uboot-baseline 结论未通过"

    hdr="$(uboot_board_header)"
    hdr_rel="${hdr#$sdk_root/u-boot/}"
    changed="$(git -C "$sdk_root/u-boot" diff --name-only | sort)"
    expected="$(printf '%s\n%s\n' "boot/bootdev-uclass.c" "$hdr_rel" | sort)"
    [ "$changed" = "$expected" ] || die "U-Boot 相对基线改动了非预期文件：$changed（预期仅 $expected）"

    param_load "$(parameter_file)"
    ud_part="$(part_index userdata)"
    ub_tmp="$(mktemp -d)"
    trap 'rm -rf "$ub_tmp"' EXIT
    dumpimage -T flat_dt -p 0 -o "$ub_tmp/uboot.bin" out/uboot/uboot-new.img >/dev/null
    s="$(gzip -dcf "$ub_tmp/uboot.bin" | strings)"
    grep -Fq "bootflow scan -b \${devtype}\${devnum}:${ud_part};" <<<"$s" || die "uboot-new.img 中找不到目标 bootflow scan 命令"
    grep -Fq "boot_fit;" <<<"$s" || die "uboot-new.img 中找不到 boot_fit 回落命令"
    echo "uboot-check: ALL PASS (modified=$hdr_rel, userdata_part=$ud_part)"

# 校验启动产物与分区表改动：FIT 四节点齐全、<128MiB、cmdline 合法、parameter.txt 仅改 boot 与 rootfs
[group('启动')]
check-boot:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    . '{{justfile_directory()}}/boards/rk3588/common.sh'
    cd "$REPO"

    boot_img="$release_dir/boot-r1.img"
    [ -s "$boot_img" ] || die "找不到 $boot_img"
    size="$(stat -c %s "$boot_img")"
    [ "$size" -lt $((128 * 1024 * 1024)) ] || die "$boot_img 超出 128 MiB"

    dump="$(dumpimage -l "$boot_img")"
    for node in "Image 0 (fdt)" "Image 1 (kernel)" "Image 2 (ramdisk)" "Image 3 (resource)"; do
        grep -Fq "$node" <<<"$dump" || die "$boot_img 缺少节点：$node"
    done

    dtb_work=".work/boot-r1/rk-kernel.dtb"
    [ -s "$dtb_work" ] || die "找不到工作区 DTB：$dtb_work"
    args="$(fdtget "$dtb_work" /chosen bootargs)"
    grep -q 'bootimg=1' <<<"$args" || die "DTB bootargs 缺少 bootimg=1：$args"
    grep -q 'systemd\.gpt_auto=0' <<<"$args" || die "DTB bootargs 缺少 systemd.gpt_auto=0：$args"
    grep -q 'rd\.overlay=PARTLABEL=userdata' <<<"$args" || die "DTB bootargs 缺少 rd.overlay=PARTLABEL=userdata：$args"
    if bootargs_has_ro "$dtb_work"; then
        die "DTB bootargs 中不应包含单独的 ro：$args"
    fi

    # 检查 resource.img 里的 rk-kernel.dtb 是否也同步了 bootargs
    res_check="$(mktemp -d)"
    trap 'rm -rf "$res_check"' EXIT
    (cd "$res_check" && "$sdk_root/u-boot/tools/resource_tool" --unpack --image="$REPO/.work/boot-r1/resource.img" >/dev/null)
    res_args="$(fdtget "$res_check/out/rk-kernel.dtb" /chosen bootargs)"
    [ "$res_args" = "$args" ] || die "resource.img 内 rk-kernel.dtb 的 bootargs 与 fdt 节点不一致"

    # 检查 parameter.txt 相对留底仅改了 boot 与 rootfs 两段
    [ -f out/sdk/parameter.txt.orig ] || die "缺少 out/sdk/parameter.txt.orig"
    python3 - out/sdk/parameter.txt.orig "$(parameter_file)" <<'PY'
    import re, sys
    from pathlib import Path
    def load(p):
        txt = Path(p).read_text().splitlines()
        cmd = next(l for l in txt if l.startswith("CMDLINE:"))
        other = [l for l in txt if not l.startswith("CMDLINE:")]
        parts = re.findall(r'(0x[0-9a-fA-F]+|-)@(0x[0-9a-fA-F]+)\(([^):]+)(:[^)]*)?\)', cmd)
        return other, [(name, size, start, opt) for size, start, name, opt in parts]
    o1, p1 = load(sys.argv[1])
    o2, p2 = load(sys.argv[2])
    assert o1 == o2, f"非 CMDLINE 行发生变化: {o1} != {o2}"
    assert [x[0] for x in p1] == [x[0] for x in p2], "分区列表变化"
    # boot 和 rootfs 尺寸应改变（+64M / -64M），boot 与 userdata 起点不变，中间分区顺延 +0x20000
    d = {n: (int(s, 16) if s != "-" else None, int(st, 16)) for n, s, st, _ in p1}
    d2 = {n: (int(s, 16) if s != "-" else None, int(st, 16)) for n, s, st, _ in p2}
    assert d2["boot"][0] == 0x40000 and d2["boot"][1] == d["boot"][1]
    assert d2["rootfs"][0] == d["rootfs"][0] - 0x20000
    assert d2["userdata"][1] == d["userdata"][1]
    print("parameter.txt 分区校验通过: boot=128MiB, userdata 起点保持不变")
    PY
    echo "check-boot: ALL PASS"
