#!/bin/sh
# 构建容器的入口。容器以宿主 UID/GID 运行，镜像里没有这个用户的 passwd/group 记录，
# 而 mkosi 启动时要用 getpass 取用户名，查不到会直接崩，所以每次启动补一条记录。
# 之后把传入的命令原样交给 exec，不改变参数。
set -eu
getent group "$(id -g)" >/dev/null || echo "builder:x:$(id -g):" >> /etc/group
for g in $(id -G); do
    getent group "$g" >/dev/null || echo "builder-$g:x:$g:" >> /etc/group
done
getent passwd "$(id -u)" >/dev/null || echo "builder:x:$(id -u):$(id -g)::${HOME:-/tmp}:/bin/sh" >> /etc/passwd
exec "$@"
