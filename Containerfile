# 构建容器（镜像名由 `just builder` 指定，默认 rootfs-builder:local）。
# 宿主机与容器共用仓库里的 .tools/（uv、mkosi、just），所以这里只装系统级依赖；
# nfpm 的版本号不在本文件里，由 `just builder` 从 Justfile 顶部经 --build-arg 传入，版本只有一个出处。
ARG BASE=docker.m.daocloud.io/library/ubuntu:26.04
FROM ${BASE}

ARG APT_MIRROR=http://mirrors.tuna.tsinghua.edu.cn/ubuntu
ARG NFPM_VERSION
ARG NFPM_SHA256

# 基础镜像里没有 CA 证书，第一次 apt 只能走 http；包的完整性由 Ubuntu 的 GPG 签名保证，不靠传输层。
# apt 的源必须显式改掉：官方源在本机网络下不可达，构建要能复现就得固定走镜像站。
RUN sed -i "s|http://archive.ubuntu.com/ubuntu/\?|${APT_MIRROR}/|; s|http://security.ubuntu.com/ubuntu/\?|${APT_MIRROR}/|" \
        /etc/apt/sources.list.d/ubuntu.sources

ENV DEBIAN_FRONTEND=noninteractive
# apt-utils 不在最初的任务清单里：mkosi 装本地 deb（PackageDirectories=）要靠它提供的 apt-ftparchive，缺了会直接报错。
RUN apt-get update && apt-get install -y \
        just \
        git \
        curl \
        ca-certificates \
        fakeroot \
        dpkg-dev \
        binutils \
        file \
        erofs-utils \
        e2fsprogs \
        squashfs-tools \
        systemd-repart \
        fdisk \
        util-linux \
        u-boot-tools \
        device-tree-compiler \
        reprepro \
        rsync \
        python3 \
        apt-utils \
    && rm -rf /var/lib/apt/lists/*

# nfpm 官方只发布二进制；校验值来自官方 release 的 checksums.txt，钉在 Justfile 顶部。
# 这一步要访问 GitHub，代理由 `just builder` 用 Docker 预定义的代理 build-arg 传入，不写进镜像。
RUN curl -fsSL --retry 3 -o /tmp/nfpm.tar.gz \
        "https://github.com/goreleaser/nfpm/releases/download/v${NFPM_VERSION}/nfpm_${NFPM_VERSION}_Linux_x86_64.tar.gz" \
    && echo "${NFPM_SHA256}  /tmp/nfpm.tar.gz" | sha256sum -c - \
    && tar -xzf /tmp/nfpm.tar.gz -C /usr/local/bin nfpm \
    && rm -f /tmp/nfpm.tar.gz \
    && nfpm --version

# 容器以宿主 UID/GID 运行，入口脚本启动时要把这个用户补进 passwd/group，所以这两个文件对运行用户可写。
COPY scripts/builder-entrypoint.sh /usr/local/bin/builder-entrypoint
RUN chmod 755 /usr/local/bin/builder-entrypoint && chmod 666 /etc/passwd /etc/group
ENTRYPOINT ["/usr/local/bin/builder-entrypoint"]

WORKDIR /work
