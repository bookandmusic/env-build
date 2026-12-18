# syntax=docker/dockerfile:1

FROM ubuntu:24.04

LABEL org.opencontainers.image.source="https://github.com/bookandmusic/env-build"
LABEL org.opencontainers.image.description="Ubuntu 24.04 base development image with mise, Oh My Zsh, Vim and SSH"

ARG MISE_VERSION=2026.11.14
ARG MISE_SHA256=fdf945a962cd4a3217f8f6bc8d6bbbbd1c600d0b252cbd05f87652887e020baa
ARG APT_MIRROR=http://mirrors.tuna.tsinghua.edu.cn/ubuntu
ARG MISE_DOWNLOAD_BASE=https://fastgit.cc/https://github.com/jdx/mise/releases/download
ARG OMZ_REPO=https://gitee.com/mirrors/oh-my-zsh.git
ARG ZSH_PLUGIN_REPO_BASE=https://fastgit.cc/https://github.com/zsh-users
ARG STARSHIP_VERSION=1.27.0
ARG STARSHIP_SHA256=10c8eb4cb3b761d9bf59ea828444c2dab36c900b7d69a69e08814b286969df89
ARG STARSHIP_DOWNLOAD_BASE=https://fastgit.cc/https://github.com/starship/starship/releases/download
ARG VIM_RUNTIME_REPO=https://fastgit.cc/https://github.com/amix/vimrc.git

ENV USER_NAME=ubuntu \
    USER_HOME=/home/ubuntu \
    WORKSPACE=/home/ubuntu/projects \
    SKEL_DIR=/etc/skel \
    VIM_RUNTIME_DIR=/opt/vim_runtime \
    STARSHIP_CONFIG=/etc/starship/starship.toml

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    TZ=Asia/Shanghai \
    MISE_DATA_DIR=${USER_HOME}/.local/share/mise \
    MISE_CACHE_DIR=${USER_HOME}/.cache/mise \
    MISE_NODE_MIRROR_URL=https://npmmirror.com/mirrors/node/ \
    NPM_CONFIG_REGISTRY=https://registry.npmmirror.com \
    YARN_REGISTRY=https://registry.npmmirror.com \
    GOPROXY=https://goproxy.cn,direct \
    PIP_INDEX_URL=https://pypi.tuna.tsinghua.edu.cn/simple \
    UV_INDEX_URL=https://pypi.tuna.tsinghua.edu.cn/simple \
    ANDROID_SDK_MIRROR_URL=https://mirrors.cloud.tencent.com/AndroidSDK \
    RUSTUP_DIST_SERVER=https://rsproxy.cn \
    RUSTUP_UPDATE_ROOT=https://rsproxy.cn/rustup \
    BASH_ENV=/etc/profile.d/mise.sh

SHELL ["/bin/bash", "-c"]

# 系统软件包只在这里维护。字体基础设施保留；语言运行时、Android SDK、AI CLI 等不进入镜像。
# bubblewrap 与 socat 只作为容器内 AI CLI 嵌套沙箱的系统依赖（bubblewrap 文件系统/命名空间隔离，socat 网络桥接），不预装 AI CLI。
RUN set -euxo pipefail; \
    [ "$(dpkg --print-architecture)" = amd64 ] || { echo "env-build 仅支持 amd64" >&2; exit 1; }; \
    if [ -n "${APT_MIRROR}" ]; then \
        mirror="${APT_MIRROR%/}"; \
        for file in /etc/apt/sources.list /etc/apt/sources.list.d/ubuntu.sources; do \
            [ -f "$file" ] || continue; \
            sed -i \
                -e "s|http://archive.ubuntu.com/ubuntu|$mirror|g" \
                -e "s|http://security.ubuntu.com/ubuntu|$mirror|g" \
                -e "s|https://archive.ubuntu.com/ubuntu|$mirror|g" \
                -e "s|https://security.ubuntu.com/ubuntu|$mirror|g" "$file"; \
        done; \
    fi; \
    apt-get -o Acquire::ForceIPv4=true -o Acquire::Retries=3 update -qq; \
    apt-get -o Acquire::ForceIPv4=true -o Acquire::Retries=3 install -y -qq --no-install-recommends \
        ca-certificates curl wget \
        iproute2 iputils-ping dnsutils \
        build-essential cmake ninja-build pkg-config autoconf automake libtool gdb patchelf \
        libatomic1 fontconfig \
        libnspr4 libnss3 libdbus-1-3 libgbm1 libdrm2 libasound2t64 libcups2t64 libvulkan1 fonts-liberation \
        libx11-6 libxext6 libxcomposite1 libxdamage1 libxfixes3 libxrandr2 libxi6 libxrender1 \
        libxcb1 libxcb-render0 libxcb-shm0 libxau6 libxdmcp6 \
        libcairo2 libpango-1.0-0 libharfbuzz0b libfribidi0 libthai0 libdatrie1 libgraphite2-3 libpixman-1-0 \
        libavahi-client3 libavahi-common3 libatk1.0-0t64 libatk-bridge2.0-0t64 libatspi2.0-0t64 libxkbcommon0 \
        git \
        openssh-server openssh-client sudo \
        bash zsh locales tzdata \
        tar unzip zip xz-utils zstd rsync \
        file less tree ripgrep fd-find fzf \
        procps psmisc lsof strace tmux htop \
        bubblewrap socat \
        jq vim nano; \
    ln -sfn "$(command -v fdfind)" /usr/local/bin/fd; \
    locale-gen zh_CN.UTF-8 en_US.UTF-8; \
    rm -rf /var/lib/apt/lists/*

RUN set -euxo pipefail; \
    [ "$(id -u "$USER_NAME")" = 1000 ]; \
    [ "$(id -g "$USER_NAME")" = 1000 ]; \
    usermod --shell /bin/zsh --append --groups sudo "$USER_NAME"; \
    echo "$USER_NAME ALL=(ALL) NOPASSWD:ALL" > "/etc/sudoers.d/90-$USER_NAME"; \
    chmod 0440 "/etc/sudoers.d/90-$USER_NAME"; \
    visudo -cf "/etc/sudoers.d/90-$USER_NAME"; \
    install -d -o "$USER_NAME" -g "$USER_NAME" -m 0755 "$WORKSPACE"

COPY components/ /tmp/components/
RUN set -euxo pipefail; \
    bash /tmp/components/mise/install.sh; \
    bash /tmp/components/shell/install.sh; \
    bash /tmp/components/vim/install.sh; \
    bash /tmp/components/ssh/install.sh; \
    rm -rf /tmp/components

WORKDIR ${USER_HOME}
EXPOSE 22

HEALTHCHECK --interval=30s --timeout=3s \
    CMD ss -tln | grep -q ':22 ' || exit 1

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["/usr/sbin/sshd", "-D", "-e"]
