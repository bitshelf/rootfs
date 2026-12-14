# Chromium 浏览器（在 x86_64 宿主机交叉编译并打包为 arm64 deb）。
# 配方变量写在配方名后面（just chromium-deb CHROMIUM_SRC=... CHROMIUM_OUT=...）。

# 在 x86_64 环境下交叉编译并封装 Chromium ARM64 deb 到 mkosi.packages/。
# 变量：
#   CHROMIUM_SRC       可选，已有 Chromium src/ 源码目录（默认 .work/chromium/src）
#   CHROMIUM_OUT       可选，已有交叉编译输出目录（默认 $CHROMIUM_SRC/out/arm64-cross）
#   CHROMIUM_IMAGE     交叉编译容器镜像（默认 ubuntu-chromium-cross:26.04-156.0.8078.47）
#   CHROMIUM_BUILD=0|1 若已有 CHROMIUM_OUT/chrome 是否仍强制进容器增量编译（默认 0）
[group('浏览器')]
[positional-arguments]
chromium-deb *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    vars CHROMIUM_SRC="" CHROMIUM_OUT="" CHROMIUM_IMAGE="ubuntu-chromium-cross:26.04-156.0.8078.47" CHROMIUM_BUILD=0 -- "$@"
    cd "$REPO"

    [ "$(uname -m)" = "x86_64" ] || die "chromium-deb 必须在 x86_64 宿主机执行"

    src="${CHROMIUM_SRC:-$REPO/.work/chromium/src}"
    out="${CHROMIUM_OUT:-$src/out/arm64-cross}"

    if [ ! -x "$out/chrome" ] || [ "$CHROMIUM_BUILD" = "1" ]; then
        [ -f "$src/BUILD.gn" ] || die "找不到 Chromium 源码目录 ($src)；请通过 CHROMIUM_SRC=... 指定或准备 .work/chromium/src"
        docker image inspect "$CHROMIUM_IMAGE" >/dev/null 2>&1 || die "找不到交叉编译容器镜像：$CHROMIUM_IMAGE"
        depot="${CHROMIUM_DEPOT_TOOLS:-$(dirname "$src")/depot_tools}"
        [ -x "$depot/autoninja" ] || depot="$src/third_party/depot_tools"
        mkdir -p "$out" "$REPO/.work/chromium-cache"
        cp packages/heavy/chromium/args.gn "$out/args.gn"
        docker run --rm --platform linux/amd64 \
            --user "$(id -u):$(id -g)" \
            --entrypoint bash \
            -v "$src:/chromium/src" \
            -v "$out:/chromium/out" \
            -v "$REPO/.work/chromium-cache:/cache" \
            -e HOME=/cache -e XDG_CACHE_HOME=/cache \
            "$CHROMIUM_IMAGE" -c '
                set -euo pipefail
                cd /chromium/src
                ./buildtools/linux64/gn gen /chromium/out --root=/chromium/src
                ninja_bin=./third_party/ninja/ninja
                [ -x "$ninja_bin" ] || ninja_bin=/usr/bin/ninja
                "$ninja_bin" -C /chromium/out -j"$(nproc)" chrome chrome_sandbox chrome_crashpad_handler
            '
    fi

    [ -x "$out/chrome" ] || die "缺少编译产物：$out/chrome"
    [ -f "$src/chrome/VERSION" ] || die "缺少版本文件：$src/chrome/VERSION"
    ver="$(python3 - "$src/chrome/VERSION" <<'PY'
    import sys
    parts = dict(line.strip().split("=", 1) for line in open(sys.argv[1]) if "=" in line)
    print(".".join(parts[k] for k in ("MAJOR", "MINOR", "BUILD", "PATCH")))
    PY
    )"

    stage="$REPO/.work/chromium-stage"
    payload="$stage/payload"
    lib_dst="$payload/usr/lib/chromium-browser"
    rm -rf "$stage" && mkdir -p "$lib_dst/locales" "$payload/usr/share/icons/hicolor/256x256/apps" "$REPO/$packages_dir"

    for req in chrome chrome_sandbox chrome_crashpad_handler icudtl.dat resources.pak; do
        [ -e "$out/$req" ] || die "Chromium 产物缺失：$out/$req"
        cp -a "$out/$req" "$lib_dst/"
    done
    mv "$lib_dst/chrome_sandbox" "$lib_dst/chrome-sandbox"
    chmod 4755 "$lib_dst/chrome-sandbox"

    for opt in chromedriver libEGL.so libGLESv2.so libffmpeg.so snapshot_blob.bin \
               v8_context_snapshot.bin vk_swiftshader_icd.json libvk_swiftshader.so libvulkan.so.1; do
        [ ! -e "$out/$opt" ] || cp -a "$out/$opt" "$lib_dst/"
    done
    cp -a "$out"/*.pak "$lib_dst/" 2>/dev/null || true
    cp -a "$out/locales"/*.pak "$lib_dst/locales/"
    [ ! -d "$out/swiftshader" ] || cp -a "$out/swiftshader" "$lib_dst/"

    logo="$src/chrome/app/theme/chromium/linux/product_logo_256.png"
    [ -f "$logo" ] || die "找不到 Chromium 图标：$logo"
    cp -a "$logo" "$payload/usr/share/icons/hicolor/256x256/apps/chromium.png"

    # 校验全部 ELF 均为 AArch64
    while IFS= read -r -d '' elf; do
        if head -c4 "$elf" | grep -q $'\x7fELF'; then
            readelf -h "$elf" | grep -Eq 'Machine:[[:space:]]+AArch64$' || die "发现非 AArch64 ELF：$elf"
        fi
    done < <(find "$payload" -type f -print0)

    sed -e "s|@VERSION@|$ver|g" \
        -e "s|@PAYLOAD@|$payload|g" \
        -e "s|@REPO@|$REPO|g" \
        packages/heavy/chromium/nfpm.yaml > "$stage/nfpm.yaml"

    rm -f "$REPO/$packages_dir"/chromium_*_arm64.deb
    just in-container nfpm pkg --config "$stage/nfpm.yaml" --packager deb --target "$packages_dir/"
    echo "chromium-deb: OK ($(ls "$REPO/$packages_dir"/chromium_*_arm64.deb))"
