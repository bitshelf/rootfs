#!/bin/sh
export CHROME_DESKTOP=chromium.desktop

rockchip_adapter_explicit=0
rockchip_ozone_explicit=0
rockchip_display="${XDG_SESSION_TYPE:-}"
for rockchip_arg do
    case "$rockchip_arg" in
        --use-webgpu-adapter=*) rockchip_adapter_explicit=1 ;;
        --ozone-platform=*)
            rockchip_ozone_explicit=1
            rockchip_display="${rockchip_arg#*=}"
            ;;
        --ozone-platform-hint=*) rockchip_ozone_explicit=1 ;;
    esac
done

rockchip_backend=
if [ -r /etc/chromium/rockchip-webgpu-backend ]; then
    IFS= read -r rockchip_backend </etc/chromium/rockchip-webgpu-backend || :
fi
if [ "$rockchip_adapter_explicit" = 0 ] && [ "$rockchip_backend" = gles-compat ]; then
    rockchip_angle=gl
    [ "$rockchip_display" != x11 ] || rockchip_angle=gles-egl
    set -- --use-angle="$rockchip_angle" --use-webgpu-adapter=opengles --force-webgpu-compat --disable-features=Vulkan "$@"
fi
if [ "$rockchip_ozone_explicit" = 0 ]; then
    set -- --ozone-platform-hint=auto "$@"
fi

exec /usr/lib/chromium-browser/chrome \
    --gpu-sandbox-start-early \
    --enable-features=AcceleratedVideoDecoder,PreferV4L2VideoAcceleration \
    "$@"
