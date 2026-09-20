#!/bin/bash
set -eo pipefail
# ============================================================
# Root 阶段：系统级安装（id -u == 0）
# 包含：系统依赖、ubuntu 用户、Rust、Android SDK、Docker CLI、额外工具、sshd
# 公共函数（log/error/install_apt_packages 等）由 setup.sh source 时注入
# ============================================================

# ---------- 系统依赖 ----------
install_system_deps() {
    log "Installing system dependencies..."
    install_apt_packages \
        curl wget sudo git vim unzip zip tar gnupg \
        ca-certificates zsh jq ncat procps \
        openssh-client openssh-server \
        iproute2 iputils-ping dnsutils \
        htop tmux lsof

    update-alternatives --install /usr/bin/editor editor /usr/bin/vim 100
    update-alternatives --set editor /usr/bin/vim
}

# Tauri v2 Linux 构建依赖 + Android SDK 所需 JDK 17
# 参考: https://v2.tauri.app/start/prerequisites/
install_tauri_and_java_deps() {
    log "Installing Tauri v2 system dependencies and JDK 17..."
    install_apt_packages \
        build-essential file pkg-config libssl-dev \
        libwebkit2gtk-4.1-dev \
        libxdo-dev \
        libayatana-appindicator3-dev \
        librsvg2-dev \
        openjdk-17-jdk-headless

    log "JDK installed: $(java -version 2>&1 | head -1)"
}

# JAVA_HOME 固定入口：apt 的真实 JVM 路径带架构后缀（java-17-openjdk-amd64 / -arm64），
# Dockerfile ENV 是静态文本无法按架构计算，镜像又是双架构构建，
# 因此在 root 阶段用 /opt/jdk-17 作为跨架构一致的稳定路径。
link_java_home() {
    local jvm_home
    jvm_home="$(dirname "$(dirname "$(readlink -f "$(command -v javac)")")")"
    [ -d "$jvm_home" ] || error "JVM home not found: $jvm_home"
    ln -sfn "$jvm_home" /opt/jdk-17
    log "JAVA_HOME stable link: /opt/jdk-17 -> $jvm_home"
}

# SSH host key 生成（openssh-server 在 install_system_deps 里装好）
setup_sshd() {
    mkdir -p /run/sshd
    ssh-keygen -A
    log "SSH host keys generated"
}

# ---------- 用户 ----------
setup_user_account() {
    if id -u ubuntu &>/dev/null; then
        log "User 'ubuntu' already exists, configuring..."
    else
        log "Creating user 'ubuntu'..."
        useradd -m -s /usr/bin/zsh -G sudo ubuntu
    fi

    # 确保 sudo 免密（无论用户是否已存在）
    echo "ubuntu ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/ubuntu
    chmod 440 /etc/sudoers.d/ubuntu

    # 确保 shell 是 zsh
    chsh -s /usr/bin/zsh ubuntu

    # 设置密码（SSH 登录用，生产环境应使用密钥）
    echo "ubuntu:ubuntu" | chpasswd

    # 创建常用目录
    su - ubuntu -c 'mkdir -p ~/.local/bin ~/.config'

    log "User 'ubuntu' configured (shell=zsh, sudo=nopasswd)"
}

# ---------- Rust ----------
# rustup 支持系统级安装：RUSTUP_HOME / CARGO_HOME 指向 /opt，
# 工具链与 crates 缓存不依赖用户家目录（挂卷覆盖 $HOME 不受影响）。
# 安装后归属 ubuntu 用户：运行时 rustup update / cargo install 可直接使用。
install_rust() {
    local rust_root="${RUSTUP_HOME:-/opt/rustup}"
    local cargo_root="${CARGO_HOME:-/opt/cargo}"

    log "Installing Rust (RUSTUP_HOME=${rust_root}, CARGO_HOME=${cargo_root})..."
    if [ ! -x "${cargo_root}/bin/rustc" ]; then
        curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs \
            | RUSTUP_HOME="$rust_root" CARGO_HOME="$cargo_root" sh -s -- -y --default-toolchain stable --no-modify-path \
            || error "Failed to install rustup"
    else
        log "rustup already installed, updating..."
        RUSTUP_HOME="$rust_root" CARGO_HOME="$cargo_root" "${cargo_root}/bin/rustup" update stable || true
    fi

    # Android 交叉编译 targets（Tauri Android 构建需要）
    log "Adding Android Rust targets..."
    RUSTUP_HOME="$rust_root" CARGO_HOME="$cargo_root" "${cargo_root}/bin/rustup" target add \
        aarch64-linux-android \
        armv7-linux-androideabi \
        x86_64-linux-android \
        i686-linux-android || error "Failed to add Android Rust targets"

    # 归 ubuntu 用户：运行时 rustup update / cargo install 可写
    chown -R ubuntu:ubuntu "$rust_root" "$cargo_root"

    log "Rust installed: $("${cargo_root}/bin/rustc" --version)"
}

# ---------- Android SDK ----------
# 共享工具链装到系统路径 /opt/android-sdk：不依赖用户家目录，挂卷覆盖 $HOME 不受影响。
# 版本由 Dockerfile ARG 注入，独立运行时使用默认值（与已验证的 Tauri Android 构建环境一致）。
install_android_sdk() {
    local cmdline_tools_ver="${ANDROID_CMDLINE_TOOLS:-13114758}"
    local ndk_ver="${ANDROID_NDK_VERSION:-27.3.13750724}"
    local api_level="${ANDROID_API_LEVEL:-36}"
    local build_tools="${ANDROID_BUILD_TOOLS:-36.0.0}"
    local sdk_dir="${ANDROID_HOME:-/opt/android-sdk}"

    log "Installing Android SDK to ${sdk_dir}..."
    export ANDROID_HOME="$sdk_dir"
    export ANDROID_SDK_ROOT="$sdk_dir"
    mkdir -p "$sdk_dir"

    # 下载 commandline-tools（固定版本号，定期更新）
    local cmdline_tools_dir="$sdk_dir/cmdline-tools"
    if [ ! -x "$cmdline_tools_dir/latest/bin/sdkmanager" ]; then
        log "Downloading Android commandline-tools (${cmdline_tools_ver})..."
        local url="https://dl.google.com/android/repository/commandlinetools-linux-${cmdline_tools_ver}_latest.zip"
        local tmp_zip="/tmp/cmdline-tools.zip"
        curl -fsSL "$url" -o "$tmp_zip" || error "Failed to download commandline-tools"
        mkdir -p "$cmdline_tools_dir"
        unzip -q "$tmp_zip" -d "$cmdline_tools_dir"
        mv "$cmdline_tools_dir/cmdline-tools" "$cmdline_tools_dir/latest"
        rm -f "$tmp_zip"
    fi

    export PATH="$sdk_dir/cmdline-tools/latest/bin:$sdk_dir/platform-tools:$PATH"

    # 清除空代理变量（Dockerfile ENV 未传 ARG 时为空字符串，Java sdkmanager 无法解析）
    [ -z "$HTTP_PROXY" ] && unset HTTP_PROXY http_proxy
    [ -z "$HTTPS_PROXY" ] && unset HTTPS_PROXY https_proxy
    [ -z "$ALL_PROXY" ] && unset ALL_PROXY all_proxy

    # 接受 license
    log "Accepting Android SDK licenses..."
    yes | sdkmanager --licenses > /dev/null 2>&1 || true

    # 安装组件
    log "Installing Android SDK components (API ${api_level}, build-tools ${build_tools}, NDK ${ndk_ver})..."
    sdkmanager --install \
        "platform-tools" \
        "platforms;android-${api_level}" \
        "build-tools;${build_tools}" \
        "ndk;${ndk_ver}" || error "Failed to install Android SDK components"

    # 归 ubuntu 用户：运行时 Gradle 可自动补装缺失组件
    chown -R ubuntu:ubuntu "$sdk_dir"

    log "Android SDK installed: $(ls "$sdk_dir" | tr '\n' ' ')"
    log "NDK_HOME=${sdk_dir}/ndk/${ndk_ver}"
}

# ---------- Docker CLI ----------
install_docker_cli() {
    log "Installing Docker CLI..."
    check_command "curl"

    # 添加 Docker 官方 apt 源，仅安装 CLI
    install -m 0755 -d /etc/apt/keyrings
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
    chmod a+r /etc/apt/keyrings/docker.asc

    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
        > /etc/apt/sources.list.d/docker.list

    apt-get update -qq
    apt-get install -y -qq --no-install-recommends docker-ce-cli
    rm -rf /var/lib/apt/lists/*

    # 将 ubuntu 用户加入 docker 组
    if getent group docker &>/dev/null; then
        usermod -aG docker ubuntu
    fi

    log "Docker CLI installed: $(docker --version)"
}

# ---------- 额外工具（chsrc + starship）----------
install_chsrc() {
    log "Installing chsrc..."
    check_command "curl"

    local script
    script=$(curl -fsSL https://chsrc.run/posix) || error "Failed to download chsrc installer"
    [ -n "$script" ] || error "Empty response from chsrc.run"
    echo "$script" | bash -s -- -d /usr/local/bin || error "Failed to install chsrc"
    [ -x /usr/local/bin/chsrc ] || error "chsrc binary not found after installation"
}

install_starship() {
    log "Installing starship..."
    check_command "curl"
    check_command "jq"

    local starship_arch asset_url
    case "$(uname -m)" in
        x86_64|amd64)   starship_arch="x86_64-unknown-linux-musl" ;;
        aarch64|arm64)  starship_arch="aarch64-unknown-linux-musl" ;;
        *)              error "Unsupported architecture for starship: $(uname -m)" ;;
    esac

    asset_url=$(curl -fsSL https://api.github.com/repos/starship/starship/releases/latest \
        | jq -r ".assets[].browser_download_url | select(endswith(\"${starship_arch}.tar.gz\"))") || \
        error "Failed to fetch starship release info"

    local tmp_dir
    tmp_dir=$(mktemp -d)
    curl -fsSL "$asset_url" | tar xz -C "$tmp_dir"
    mv "$tmp_dir/starship" /usr/local/bin/starship
    chmod +x /usr/local/bin/starship
    rm -rf "$tmp_dir"

    log "starship installed: $(/usr/local/bin/starship --version | head -1)"
}

# ============================================================
# 执行（按依赖顺序）
# ============================================================
run_root_stage() {
    log "=== Root stage starting ==="
    install_system_deps
    install_tauri_and_java_deps
    link_java_home
    setup_sshd
    setup_user_account
    install_rust
    install_android_sdk
    install_docker_cli
    install_chsrc
    install_starship
    log "=== Root stage completed ==="
}
