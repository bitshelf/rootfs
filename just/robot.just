# ROS 2 Lyrical 与 Rockchip rkros 硬件加速包构建。
# 变量写在配方名后面（just robot-debs ROBOT_SDK_ROOT=/path/to/rk_linux6.12_robot）。

robot_builder_image := "rootfs-robot-builder:local"

# 构建 bsp-ros2、rkros-accel 与 bsp-robot 三个 deb 放进 mkosi.packages/。
# 变量：ROBOT_SDK_ROOT=<机器人 SDK 根目录>
[group('机器人')]
[positional-arguments]
robot-debs *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    . '{{justfile_directory()}}/scripts/lib.sh'
    load_env
    vars ROBOT_SDK_ROOT="${robot_sdk_root:-}" -- "$@"
    cd "$REPO"

    [ -n "$ROBOT_SDK_ROOT" ] || die "请传 ROBOT_SDK_ROOT=<机器人 SDK 根目录>（如环境变量或配方参数）"
    [ -d "$ROBOT_SDK_ROOT/robot/rkros/src" ] || die "找不到 rkros 源码：$ROBOT_SDK_ROOT/robot/rkros/src"
    [ -f mkosi.sandbox/etc/apt/keyrings/ros2.gpg ] || die "缺少 mkosi.sandbox/etc/apt/keyrings/ros2.gpg"

    for pat in 'librga2_*_arm64.deb' 'librga-dev_*_arm64.deb' 'librockchip-mpp1_*_arm64.deb' 'librockchip-mpp-dev_*_arm64.deb' 'librknnrt2_*_arm64.deb' 'librknnrt-dev_*_arm64.deb'; do
        compgen -G "$packages_dir/$pat" >/dev/null || die "缺少加速包 $packages_dir/$pat，先跑 just accel-debs"
    done

    ctx=".work/robot/ctx"
    rm -rf "$ctx" && mkdir -p "$ctx"
    cp packages/robot/rkros/Containerfile "$ctx/"
    cp mkosi.sandbox/etc/apt/keyrings/ros2.gpg "$ctx/"
    docker build --platform linux/arm64 --file "$ctx/Containerfile" \
        --build-arg BASE="{{base_image}}" --tag "{{robot_builder_image}}" "$ctx"

    stage="$REPO/.work/robot/stage"
    ws="$REPO/.work/robot/ws"
    rm -rf "$stage" "$ws" && mkdir -p "$stage/opt/rkros" "$ws/src" "$ws/debs" "$REPO/$packages_dir"
    cp "$packages_dir"/lib{rga,rockchip-mpp,rknnrt}*_arm64.deb "$ws/debs/"
    cp packages/robot/rkros/ament-compat.cmake "$ws/ament-compat.cmake"
    cp -a "$ROBOT_SDK_ROOT/robot/rkros/src/common" "$ws/src/"
    cp -a "$ROBOT_SDK_ROOT/robot/rkros/src/msgs" "$ws/src/"
    cp -a "$ROBOT_SDK_ROOT/robot/rkros/src/hw-accel" "$ws/src/"

    # GCC 15 (Ubuntu 26.04) 将隐式函数声明视为错误：为 image_drawing.c 补 <math.h> 并为 imagedrawing 链接 libm
    draw_c="$ws/src/hw-accel/rkros_npu2_utils/utils/image_drawing.c"
    draw_cm="$ws/src/hw-accel/rkros_npu2_utils/CMakeLists.txt"
    if [ -f "$draw_c" ] && ! grep -q '<math\.h>' "$draw_c"; then
        sed -i '1i #include <math.h>' "$draw_c"
    fi
    if [ -f "$draw_cm" ] && ! grep -q 'target_link_libraries(imagedrawing' "$draw_cm"; then
        sed -i 's/^# imageutils$/target_link_libraries(imagedrawing PRIVATE m)\n\n# imageutils/' "$draw_cm"
    fi

    pcl_mount=()
    pcl_arg=""
    if [ -d "$ROBOT_SDK_ROOT/robot/common_algorithm/pcl/rkALG_PCL" ]; then
        pcl_mount=(-v "$ROBOT_SDK_ROOT/robot/common_algorithm/pcl/rkALG_PCL:/rkalg_pcl:ro")
        pcl_arg="-DRKALG_PCL_DIR=/rkalg_pcl"
    else
        rm -rf "$ws/src/hw-accel/rkros_pcl"
    fi

    docker run --rm --platform linux/arm64 \
        -v "$ws:/ws" \
        -v "$stage/opt/rkros:/opt/rkros" \
        "${pcl_mount[@]}" \
        "{{robot_builder_image}}" bash -c "
            set -euo pipefail
            trap 'chown -R $(id -u):$(id -g) /opt/rkros 2>/dev/null || true' EXIT
            apt-get update -qq
            apt-get install -y --no-install-recommends /ws/debs/*.deb >/dev/null
            set +u
            . /opt/ros/lyrical/setup.bash
            set -u
            cd /ws
            colcon --log-base /tmp/rkros-log build \
                --build-base /tmp/rkros-build \
                --install-base /opt/rkros \
                --cmake-args -DBUILD_TESTING=OFF -DCMAKE_PROJECT_INCLUDE=/ws/ament-compat.cmake $pcl_arg
        "

    # 生成 copyright（引用机器人 SDK 许可证原文，不进源码仓）
    lic_file="$ROBOT_SDK_ROOT/robot/docs/software/LICENSE"
    [ -f "$lic_file" ] || die "找不到机器人 SDK 许可证声明：$lic_file"
    python3 - packages/robot/rkros/copyright.in "$lic_file" "$stage/copyright" <<'PY'
    import sys
    from pathlib import Path
    tmpl = Path(sys.argv[1]).read_text()
    lic = "\n".join(" " + l if l.strip() else " ." for l in Path(sys.argv[2]).read_text().splitlines())
    Path(sys.argv[3]).write_text(tmpl.replace("@VENDOR_LICENSE@", lic))
    PY

    rev="$(git -C "$ROBOT_SDK_ROOT/robot/rkros/src/common" rev-parse --short=8 HEAD 2>/dev/null || echo 0)"
    ver="1.0.0+sdk${rev}"

    mkdir -p .work/robot/nfpm
    sed -e "s|@REPO@|$REPO|g" packages/robot/bsp-ros2/nfpm.yaml > .work/robot/nfpm/bsp-ros2.yaml
    sed -e "s|@REPO@|$REPO|g" packages/robot/bsp-robot/nfpm.yaml > .work/robot/nfpm/bsp-robot.yaml
    sed -e "s|@VERSION@|$ver|g" -e "s|@STAGE@|$stage|g" packages/robot/rkros/nfpm.yaml > .work/robot/nfpm/rkros-accel.yaml

    rm -f "$packages_dir"/bsp-ros2_*.deb "$packages_dir"/bsp-robot_*.deb "$packages_dir"/rkros-accel_*.deb
    for cfg in bsp-ros2.yaml rkros-accel.yaml bsp-robot.yaml; do
        just in-container nfpm pkg --config ".work/robot/nfpm/$cfg" --packager deb --target "$packages_dir/"
    done
    echo "robot-debs: OK"
    ls -lh "$packages_dir"/{bsp-ros2,rkros-accel,bsp-robot}_*.deb
