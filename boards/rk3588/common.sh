# 启动（just/boot.just）和打包（just/pack.just）两个配方文件共用的小函数，配方里这样引入：
#     . '{{justfile_directory()}}/boards/rk3588/common.sh'
# 板级事实（芯片、设备树、分区表文件、U-Boot 配置名）只在这个文件里从 SDK 读：
# output/final.env、kernel/include/config/kernel.release、芯片目录下的 parameter.txt。
# 仓库里的其他文件一律不写这些名字，换 SDK 只改 SDK_ROOT。调用方先引入 scripts/lib.sh（REPO、sdk_root、die）。

# shellcheck disable=SC2154
final_env="$sdk_root/output/final.env"

# final.env 里有这个键就取它的值，没有用默认值：不是每份 SDK 的 final.env 都导出全部键
fact() { env_get "$final_env" "$1" 2>/dev/null || printf '%s\n' "$2"; }

# 要改 SDK、或要用宿主机工具链编译的配方不能进容器：容器里 SDK 只读，也没有 gcc 和 bc。
# 在容器里被调到时直接报错退出，不悄悄做一半。参数是配方名，用在报错提示里。
require_host() {
	[ -z "${IN_CONTAINER:-}" ] || die "just $1 要改 SDK 或调用宿主机工具链，必须在宿主机上直接执行"
}

# 内核版本（目录名、包版本号都用它）。读不到说明 SDK 的内核还没配置过，没法往下走。
kernel_release() {
	local v
	v="$(cat "$sdk_root/kernel/include/config/kernel.release" 2>/dev/null)" ||
		die "读不到 $sdk_root/kernel/include/config/kernel.release，SDK 的内核还没配置过"
	printf '%s\n' "$v"
}

# 板级设备树源文件。和 SDK 的 mk-kernel.sh 一样，在 arch/<arch>/boot/dts 的一级子目录里按名字找。
board_dts() {
	local found
	found="$(find "$sdk_root/kernel/arch/$(fact RK_KERNEL_ARCH arm64)/boot/dts" \
		-mindepth 2 -maxdepth 2 -name "$(sdk_env RK_KERNEL_DTS_NAME).dts" 2>/dev/null)"
	[ "$(printf '%s' "$found" | grep -c .)" = 1 ] ||
		die "SDK 内核树里找不到唯一的板级设备树 $(sdk_env RK_KERNEL_DTS_NAME).dts（找到：${found:-无}）"
	printf '%s\n' "$found"
}

# SDK 编出来的板级 DTB（kernel/<名字>.dtb，是指向 arch/…/boot/dts/… 的符号链接）
board_dtb() { printf '%s\n' "$sdk_root/$(sdk_env RK_KERNEL_DTB)"; }

# SDK 编出来的内核 Image
kernel_image() { printf '%s\n' "$sdk_root/$(sdk_env RK_KERNEL_IMG)"; }

# 芯片的分区表
parameter_file() {
	printf '%s\n' "$sdk_root/device/rockchip/.chips/$(sdk_env RK_CHIP)/$(fact RK_PARAMETER parameter.txt)"
}

# 板级 U-Boot 头文件（include/configs/<配置名>.h）和 defconfig（configs/<配置名>_defconfig）
uboot_board_header() { printf '%s\n' "$sdk_root/u-boot/include/configs/$(sdk_env RK_UBOOT_CFG).h"; }
uboot_board_defconfig() { printf '%s\n' "$sdk_root/u-boot/configs/$(sdk_env RK_UBOOT_CFG)_defconfig"; }

# 把 parameter.txt 的 CMDLINE 行拆进四个数组：PART_NAME、PART_START、PART_SIZE（扇区）、PART_OPT。
# 大小写 - 表示自动增长，PART_SIZE 里存成空串。只读文本、不 source：文件来自 SDK。
param_load() {
	local line entry entries=()
	local re='^(0x[0-9a-fA-F]+|-)@(0x[0-9a-fA-F]+)\(([A-Za-z0-9_]+)(:[^)]*)?\)$'
	PART_NAME=() PART_START=() PART_SIZE=() PART_OPT=()
	line="$(sed -n 's/^CMDLINE: mtdparts=[^:]*://p' "$1")"
	[ -n "$line" ] || die "$1 里没有 CMDLINE: mtdparts=… 行"
	IFS=',' read -r -a entries <<< "$line"
	for entry in "${entries[@]}"; do
		[[ "$entry" =~ $re ]] ||
			die "看不懂分区项：$entry"
		PART_SIZE+=("${BASH_REMATCH[1]#-}")
		PART_START+=("${BASH_REMATCH[2]}")
		PART_NAME+=("${BASH_REMATCH[3]}")
		PART_OPT+=("${BASH_REMATCH[4]#:}")
	done
}

# 分区在表里的序号（从 1 起）。U-Boot 标签 mmc0:8 里的 8 就是它。
part_index() {
	local i
	for i in "${!PART_NAME[@]}"; do
		[ "${PART_NAME[i]}" = "$1" ] && { printf '%d\n' "$((i + 1))"; return 0; }
	done
	die "分区表里没有 $1 分区"
}

# 分区大小（扇区）。自动增长的分区没有固定大小，调到这里就是调用方用错了。
part_sectors() {
	local i=$(( $(part_index "$1") - 1 ))
	[ -n "${PART_SIZE[i]}" ] || die "$1 是自动增长分区，表里没有固定大小"
	printf '%d\n' "$(( ${PART_SIZE[i]} ))"
}

# 按 SDK 的写法把数组拼回 CMDLINE 的分区表部分（不含 "CMDLINE: mtdparts=<设备>:" 前缀）
param_render() {
	local i size out=""
	for i in "${!PART_NAME[@]}"; do
		[ -n "${PART_SIZE[i]}" ] && size="$(printf '0x%08x' "$(( ${PART_SIZE[i]} ))")" || size=-
		[ "$i" -gt 0 ] && out+=","
		out+="${size}@$(printf '0x%08x' "$(( ${PART_START[i]} ))")"
		out+="(${PART_NAME[i]}${PART_OPT[i]:+:${PART_OPT[i]}})"
	done
	printf '%s\n' "$out"
}

# 把 boot 分区扩到 NEW 个扇区，多出来的从 DONOR 分区扣，新的 parameter.txt 写到标准输出。
# 分区是一个挨一个排的：boot 变大以后它后面的分区起点都要顺延，DONOR 扣掉同样的长度，
# 于是 DONOR 之后的分区起点不变。表不是连续排布时不敢挪，直接报错。
param_grow_boot() {
	local file="$1" new=$(( $2 )) donor="$3"
	local i b d delta last_start0
	param_load "$file"
	b=$(( $(part_index boot) - 1 ))
	d=$(( $(part_index "$donor") - 1 ))
	[ "$d" -gt "$b" ] || die "分区表里 $donor 不在 boot 后面，没法把空间匀给 boot"
	[ -n "${PART_SIZE[b]}" ] && [ -n "${PART_SIZE[d]}" ] || die "boot 和 $donor 都得有固定大小"
	if [ "$(( ${PART_SIZE[b]} ))" -eq "$new" ]; then cat "$file"; return 0; fi
	[ "$(( ${PART_SIZE[b]} ))" -lt "$new" ] ||
		die "boot 已经有 $(( ${PART_SIZE[b]} )) 个扇区，比目标的 $new 还大"
	delta=$(( new - ${PART_SIZE[b]} ))
	[ "$(( ${PART_SIZE[d]} ))" -gt "$delta" ] ||
		die "$donor 只有 $(( ${PART_SIZE[d]} )) 个扇区，匀不出 $delta 个给 boot"
	for ((i = 1; i < ${#PART_NAME[@]}; i++)); do
		[ -n "${PART_SIZE[i - 1]}" ] && [ "$(( ${PART_START[i]} ))" -eq "$(( ${PART_START[i - 1]} + ${PART_SIZE[i - 1]} ))" ] ||
			die "分区表不是连续排布（${PART_NAME[i - 1]} 和 ${PART_NAME[i]} 之间有空洞，或前一个自动增长），不敢挪分区"
	done
	last_start0="${PART_START[-1]}"
	PART_SIZE[b]="$new"
	for ((i = b + 1; i < ${#PART_NAME[@]}; i++)); do
		PART_START[i]=$(( ${PART_START[i - 1]} + ${PART_SIZE[i - 1]} ))
		[ "$i" -ne "$d" ] || PART_SIZE[i]=$(( ${PART_SIZE[i]} - delta ))
	done
	[ "$(( ${PART_START[-1]} ))" -eq "$(( last_start0 ))" ] ||
		die "挪完以后最后一个分区的起点变了（$(( last_start0 )) → $(( ${PART_START[-1]} ))），分区总长没有保持"
	line="CMDLINE: mtdparts=$(sed -n 's/^CMDLINE: mtdparts=\([^:]*\):.*/\1/p' "$file"):$(param_render)"
	awk -v line="$line" 'index($0, "CMDLINE: ") == 1 { print line; next } { print }' "$file"
}

# 内核命令行 = cmdline.d/ 的片段（按文件名排序）+ 根设备参数（取自分区表的 uuid:rootfs）+ 启动来源标记。
# 参数：标记（如 bootimg=1），分区表文件。片段文件里 # 后面是注释。
board_cmdline() {
	local f out="" uuid
	for f in "$REPO/boards/rk3588/cmdline.d"/*.conf; do
		[ -e "$f" ] || die "boards/rk3588/cmdline.d/ 下没有命令行片段"
		out+=" $(sed -e 's/#.*//' "$f" | tr '\n' ' ' | sed -e 's/[[:space:]]\+/ /g')"
	done
	uuid="$(sed -n 's/^uuid:rootfs=//p' "$2")"
	[ -n "$uuid" ] && [ "$(printf '%s\n' "$uuid" | wc -l)" = 1 ] || die "$2 里没有唯一的 uuid:rootfs 行"
	out+=" root=PARTUUID=$uuid rootfstype=erofs $1"
	# 多余的空白压成一个空格：片段文件行尾、注释删掉以后都会留下空格
	printf '%s\n' "$(printf '%s' "$out" | tr -s '[:space:]' ' ' | sed 's/^ //;s/ $//')"
}

# 镜像树里的 initrd。mkosi 的目录产物可能直接是 out/image/，也可能多一层 <ImageId>/，两处都找。
image_initrd() {
	local c
	# shellcheck disable=SC2154
	for c in "$image_tree/boot" "$image_tree"/*/boot; do
		[ -s "$c/initrd.img-$1" ] && { printf '%s\n' "$c/initrd.img-$1"; return 0; }
	done
	die "镜像树 $image_tree 里找不到 boot/initrd.img-$1：先跑 just image"
}

# DTB 的 /chosen/bootargs 里有没有单独的 ro（左右都是空白或行首尾）。根文件系统要读写挂载，
# 命令行由这里维护，不许夹带 ro。
bootargs_has_ro() { fdtget "$1" /chosen bootargs | tr ' ' '\n' | grep -qx ro; }
