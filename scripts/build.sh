#!/usr/bin/env bash
set -euo pipefail
# ============================================================
# 构建期入口（以 root 执行）。
#
# 用法：build.sh {base|runtimes|android|shell}
# 每个子命令对应 Dockerfile 里的一个构建层，顺序固定、可独立重跑。
#
# 版本号一律由 Dockerfile 的 ARG 经环境变量传入，本脚本不含任何
# 版本字面量；变量缺失即退出，不做静默降级。
# ============================================================

# ---------------- 常量 ----------------

# 构建期由 Dockerfile 把 config/ 拷到这里；本地调试可用环境变量覆盖
readonly CONFIG_DIR="${BUILD_CONFIG_DIR:-/tmp/config}"
readonly PREFIX=/usr/local
readonly BIN_DIR=/usr/local/bin
readonly USER_NAME=ubuntu
readonly USER_HOME=/home/ubuntu
readonly SKEL_DIR=/etc/skel
readonly OMZ_DIR=/opt/oh-my-zsh
readonly STARSHIP_DIR=/etc/starship
readonly ENVIRONMENT_FILE=/etc/environment
readonly SSHD_CONF=/etc/ssh/sshd_config.d/00-env-build.conf
readonly ANDROID_SDK_DIR="${ANDROID_HOME:-/usr/local/android-sdk}"

readonly CURL_OPTS=(--fail --silent --show-error --location --retry 3 --retry-delay 2)
readonly REQUIRED_ENV_VARS=(JAVA_HOME ANDROID_HOME ANDROID_SDK_ROOT GOROOT GOPATH NPM_CONFIG_PREFIX)

TMP_DIRS=()

# ---------------- 基础设施 ----------------

info() { printf '[build] %s\n' "$*" >&2; }
warn() { printf '[build] WARN: %s\n' "$*" >&2; }
die()  { printf '[build] ERROR: %s\n' "$*" >&2; exit 1; }

cleanup_tmp() {
    local dir
    for dir in "${TMP_DIRS[@]}"; do
        [ -n "$dir" ] && rm -rf "$dir"
    done
}
trap cleanup_tmp EXIT

# 登记的临时目录在脚本退出时统一清理，避免出错路径漏删
new_tmp() {
    local dir
    dir="$(mktemp -d)"
    TMP_DIRS+=("$dir")
    printf '%s\n' "$dir"
}

require_env() {
    local name
    for name in "$@"; do
        [ -n "${!name:-}" ] || die "环境变量 $name 未设置（应由 Dockerfile 的 ARG 传入）"
    done
}

fetch() {  # fetch <url> <目标文件>
    local url="$1" dest="$2"
    info "下载 $url"
    curl "${CURL_OPTS[@]}" -o "$dest" "$url" || die "下载失败：$url"
}

fetch_tar() {  # fetch_tar <url> <解压目标目录>
    local url="$1" dest="$2" tmp
    tmp="$(new_tmp)"
    fetch "$url" "$tmp/pkg.tar"
    tar -xf "$tmp/pkg.tar" -C "$dest" || die "解压失败：$url"
}

fetch_zip() {  # fetch_zip <url> <解压目标目录>
    local url="$1" dest="$2" tmp
    tmp="$(new_tmp)"
    fetch "$url" "$tmp/pkg.zip"
    unzip -q "$tmp/pkg.zip" -d "$dest" || die "解压失败：$url"
}

# 软链到 /usr/local/bin：那里在默认 PATH 中，docker exec 也能直接用
link_bin() {
    local src
    for src in "$@"; do
        [ -x "$src" ] || die "不可执行：$src"
        ln -sfn "$src" "$BIN_DIR/$(basename "$src")"
    done
}

# 安装后的统一验证：命令必须在 PATH 中且能成功运行
verify() {
    command -v "$1" >/dev/null 2>&1 || die "$1 不在 PATH"
    "$@" >/dev/null 2>&1 || die "验证失败：$*"
}

# ---------------- base ----------------

install_apt_packages() {
    info "安装 APT 包"
    local -a packages=() words=()
    local line

    # apt-packages.txt：一行多个包名 + 行内注释，按空白拆分
    while IFS= read -r line || [ -n "$line" ]; do
        line="${line%%#*}"
        [ -n "${line//[[:space:]]/}" ] || continue
        words=()
        read -r -a words <<< "$line"
        packages+=("${words[@]}")
    done < "$CONFIG_DIR/apt-packages.txt"

    [ "${#packages[@]}" -gt 0 ] || die "apt-packages.txt 为空"

    apt-get update -qq || die "apt-get update 失败"
    apt-get install -y -qq --no-install-recommends "${packages[@]}" || die "APT 安装失败"
    rm -rf /var/lib/apt/lists/*
}

alias_command() {  # alias_command <通用名> <发行版提供的名字>
    local name="$1" actual="$2" target
    target="$(command -v "$actual" 2>/dev/null)" || return 0
    ln -sfn "$target" "$BIN_DIR/$name"
}

# Debian/Ubuntu 给部分工具改了命令名（bat → batcat、fd → fdfind），
# 这里补回通用名，否则装了也用不上
setup_command_aliases() {
    info "补齐命令名"
    alias_command bat batcat
    alias_command fd fdfind
}

# 用 GitHub Release 的静态二进制：单文件、无运行时依赖；
# 版本与 CI workflow 的 SHELLCHECK_VERSION 保持一致
install_shellcheck() {
    require_env SHELLCHECK_VERSION
    info "安装 shellcheck $SHELLCHECK_VERSION"

    local tmp dir
    tmp="$(new_tmp)"
    fetch_tar "https://github.com/koalaman/shellcheck/releases/download/v${SHELLCHECK_VERSION}/shellcheck-v${SHELLCHECK_VERSION}.linux.x86_64.tar.xz" "$tmp"

    dir="$tmp/shellcheck-v${SHELLCHECK_VERSION}"
    [ -x "$dir/shellcheck" ] || die "解压结果不符合预期：$dir/shellcheck"
    install -m 0755 "$dir/shellcheck" "$BIN_DIR/shellcheck"

    verify shellcheck --version
}

# 只装客户端三件套：容器内用 docker context 连外部 daemon，daemon 在宿主机
install_docker_cli() {
    info "安装 Docker CLI / compose / buildx"

    install -m 0755 -d /etc/apt/keyrings
    fetch https://download.docker.com/linux/ubuntu/gpg /etc/apt/keyrings/docker.asc
    chmod 0644 /etc/apt/keyrings/docker.asc

    local codename
    codename="$(. /etc/os-release && echo "$VERSION_CODENAME")"
    [ -n "$codename" ] || die "取不到发行版代号"
    printf 'deb [arch=amd64 signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu %s stable\n' \
        "$codename" > /etc/apt/sources.list.d/docker.list

    apt-get update -qq || die "apt-get update 失败（Docker 源）"
    apt-get install -y -qq --no-install-recommends \
        docker-ce-cli docker-compose-plugin docker-buildx-plugin \
        || die "安装 Docker 客户端失败"
    rm -rf /var/lib/apt/lists/*

    verify docker --version
    verify docker compose version
    verify docker buildx version
}

setup_user() {
    info "配置 $USER_NAME 用户"

    id -u "$USER_NAME" >/dev/null 2>&1 || useradd -m -G sudo "$USER_NAME" || die "创建用户失败"
    usermod -s /bin/zsh "$USER_NAME" || die "设置登录 shell 失败"

    # 初始密码：未挂载 authorized_keys 时唯一的进门方式
    echo "$USER_NAME:$USER_NAME" | chpasswd || die "设置初始密码失败"

    printf '%s ALL=(ALL) NOPASSWD:ALL\n' "$USER_NAME" > "/etc/sudoers.d/$USER_NAME"
    chmod 0440 "/etc/sudoers.d/$USER_NAME"

    mkdir -p "$USER_HOME"
    chown "$USER_NAME:$USER_NAME" "$USER_HOME"
}

setup_sshd() {
    info "配置 sshd"

    # host key 在运行期生成，避免所有容器共享同一密钥
    rm -f /etc/ssh/ssh_host_*

    mkdir -p "$(dirname "$SSHD_CONF")" /run/sshd
    [ -f "$CONFIG_DIR/sshd_config" ] || die "sshd_config 模板缺失"
    cp "$CONFIG_DIR/sshd_config" "$SSHD_CONF"
    chmod 0644 "$SSHD_CONF"
}

setup_locale() {
    info "生成 en_US.UTF-8"
    locale-gen en_US.UTF-8 >/dev/null 2>&1 || warn "locale-gen en_US.UTF-8 失败"
}

# SSH 会话不继承 Docker ENV，靠 PAM 读这个文件补上；
# 值必须是绝对路径——该文件不做变量展开
setup_environment() {
    info "写入 $ENVIRONMENT_FILE"
    local name value

    : > "$ENVIRONMENT_FILE"
    for name in "${REQUIRED_ENV_VARS[@]}"; do
        value="${!name:-}"
        [ -n "$value" ] || die "环境变量 $name 为空，无法写入 $ENVIRONMENT_FILE"
        printf '%s=%s\n' "$name" "$value" >> "$ENVIRONMENT_FILE"
    done
    chmod 0644 "$ENVIRONMENT_FILE"
}

# ---------------- runtimes ----------------

install_node() {
    require_env NODE_VERSION
    info "安装 Node $NODE_VERSION"

    local tmp dir
    tmp="$(new_tmp)"
    fetch_tar "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-x64.tar.xz" "$tmp"

    dir="$tmp/node-v${NODE_VERSION}-linux-x64"
    [ -d "$dir" ] || die "解压结果不符合预期：$dir"

    # tarball 的 prefix 布局就是 /usr/local，直接平铺
    cp -a "$dir/." "$PREFIX/"

    verify node --version
}

install_go() {
    require_env GO_VERSION
    info "安装 Go $GO_VERSION"

    rm -rf "$PREFIX/go"
    fetch_tar "https://go.dev/dl/go${GO_VERSION}.linux-amd64.tar.gz" "$PREFIX"
    [ -x "$PREFIX/go/bin/go" ] || die "解压结果不符合预期：$PREFIX/go"

    link_bin "$PREFIX/go/bin/go" "$PREFIX/go/bin/gofmt"

    verify go version
}

install_uv() {
    require_env UV_VERSION
    info "安装 uv $UV_VERSION"

    local tmp dir
    tmp="$(new_tmp)"
    fetch_tar "https://github.com/astral-sh/uv/releases/download/${UV_VERSION}/uv-x86_64-unknown-linux-gnu.tar.gz" "$tmp"

    dir="$tmp/uv-x86_64-unknown-linux-gnu"
    [ -d "$dir" ] || die "解压结果不符合预期：$dir"

    install -m 0755 "$dir/uv" "$BIN_DIR/uv" || die "安装 uv 失败"
    [ -x "$dir/uvx" ] && install -m 0755 "$dir/uvx" "$BIN_DIR/uvx"

    verify uv --version
}

# 交给 uv 拉 standalone 构建，省掉手写带日期戳的 python-build-standalone 地址
install_python() {
    require_env PYTHON_VERSION
    info "安装 Python $PYTHON_VERSION"

    UV_PYTHON_INSTALL_DIR="$PREFIX" uv python install "$PYTHON_VERSION" \
        || die "安装 Python 失败"

    local bindir
    bindir="$(dirname "$(UV_PYTHON_INSTALL_DIR="$PREFIX" uv python find "$PYTHON_VERSION")")" \
        || die "定位 Python 安装目录失败"

    # 基础镜像不带 python3，standalone 的 python3 / python3.x / pip3 整体暴露即可
    local item
    for item in "$bindir"/python3* "$bindir"/pip3*; do
        [ -e "$item" ] && link_bin "$item"
    done

    verify python3 -V
}

install_pnpm() {
    require_env PNPM_VERSION
    info "安装 pnpm $PNPM_VERSION"

    # 镜像 ENV 里的 NPM_CONFIG_PREFIX 指向 home，会劫持构建期的全局安装，必须覆盖
    NPM_CONFIG_PREFIX="$PREFIX" npm install -g "pnpm@${PNPM_VERSION}" \
        --no-fund --no-audit || die "安装 pnpm 失败"

    verify pnpm --version
}

# ---------------- android ----------------

install_jdk() {
    require_env JDK_VERSION
    local major="${JDK_VERSION%%.*}"
    local release="jdk-${JDK_VERSION//+/%2B}"
    local archive="OpenJDK${major}U-jdk_x64_linux_hotspot_${JDK_VERSION//+/_}.tar.gz"
    info "安装 Temurin JDK $JDK_VERSION"

    rm -rf "${PREFIX:?}/jdk-${JDK_VERSION}"
    fetch_tar "https://github.com/adoptium/temurin${major}-binaries/releases/download/${release}/${archive}" "$PREFIX"

    local dir="$PREFIX/jdk-${JDK_VERSION}"
    [ -d "$dir" ] || die "解压结果不符合预期：$dir"

    # 软链名不带版本：JAVA_HOME 固定指向 /usr/local/jdk，升主版本只改 ARG
    ln -sfn "$dir" "$PREFIX/jdk"
    link_bin "$PREFIX/jdk/bin/java" "$PREFIX/jdk/bin/javac"

    verify java -version
}

install_android_sdk() {
    require_env ANDROID_CMDLINE_TOOLS_BUILD ANDROID_PLATFORM_VERSIONS ANDROID_BUILD_TOOLS
    info "安装 Android SDK 到 $ANDROID_SDK_DIR"

    local tmp
    tmp="$(new_tmp)"
    fetch_zip "https://dl.google.com/android/repository/commandlinetools-linux-${ANDROID_CMDLINE_TOOLS_BUILD}_latest.zip" "$tmp"

    mkdir -p "$ANDROID_SDK_DIR/cmdline-tools"
    rm -rf "$ANDROID_SDK_DIR/cmdline-tools/latest"
    # 必须落在 cmdline-tools/latest/，少一层 CLI 就找不到 SDK 根
    mv "$tmp/cmdline-tools" "$ANDROID_SDK_DIR/cmdline-tools/latest" || die "放置 cmdline-tools 失败"

    local cli="$ANDROID_SDK_DIR/cmdline-tools/latest/bin/android"
    [ -x "$cli" ] || die "android CLI 不存在：$cli"

    install_android_packages "$cli"
    finish_android_sdk "$cli"

    verify android sdk list
}

install_android_packages() {
    local cli="$1"
    local -a packages=(platform-tools)
    local version

    for version in $ANDROID_PLATFORM_VERSIONS; do
        packages+=("platforms/$version")
    done
    packages+=("build-tools/$ANDROID_BUILD_TOOLS")

    info "安装 SDK 组件：${packages[*]}"
    # CLI 在安装时自动接受许可并写入 licenses/
    "$cli" --sdk="$ANDROID_SDK_DIR" sdk install "${packages[@]}" >/dev/null \
        || die "安装 SDK 组件失败"
}

finish_android_sdk() {
    local cli="$1"

    # 组可写：运行期补装新 API 时不必 sudo
    chown -R "root:$USER_NAME" "$ANDROID_SDK_DIR"
    chmod -R g+w "$ANDROID_SDK_DIR"

    ln -sfn "$ANDROID_SDK_DIR/platform-tools/adb" "$BIN_DIR/adb"
    write_android_wrapper "$cli"
}

# CLI 用 --sdk 或环境变量定位 SDK，wrapper 把两者都固定住，调用者不必自己配环境
write_android_wrapper() {
    local cli="$1"
    cat > "$BIN_DIR/android" <<EOF
#!/bin/sh
export ANDROID_HOME="$ANDROID_SDK_DIR"
export ANDROID_SDK_ROOT="$ANDROID_SDK_DIR"
exec "$cli" --sdk="$ANDROID_SDK_DIR" "\$@"
EOF
    chmod 0755 "$BIN_DIR/android"
}

# ---------------- shell ----------------

install_oh_my_zsh() {
    info "安装 Oh My Zsh 到 $OMZ_DIR"

    if [ ! -d "$OMZ_DIR" ]; then
        git clone --depth=1 https://github.com/ohmyzsh/ohmyzsh.git "$OMZ_DIR" \
            || die "克隆 oh-my-zsh 失败"
    fi

    local plugins_dir="$OMZ_DIR/custom/plugins" repo
    for repo in zsh-autosuggestions zsh-syntax-highlighting zsh-completions; do
        [ -d "$plugins_dir/$repo" ] && continue
        git clone --depth=1 "https://github.com/zsh-users/${repo}.git" "$plugins_dir/$repo" \
            || die "克隆插件失败：$repo"
    done
}

install_starship() {
    info "安装 starship"

    local tmp
    tmp="$(new_tmp)"
    fetch https://starship.rs/install.sh "$tmp/install.sh"
    sh "$tmp/install.sh" --yes >/dev/null || die "安装 starship 失败"
    verify starship --version

    # 配置放系统层：$HOME 挂载后 ~/.config 会被宿主目录遮蔽
    mkdir -p "$STARSHIP_DIR"
    starship preset plain-text-symbols -o "$STARSHIP_DIR/starship.toml" \
        || die "生成 starship 配置失败"
}

install_shell_baseline() {
    info "安装 shell 基线到 $SKEL_DIR"
    local name src

    # 基线写入 /etc/skel，由 entrypoint 在运行期播种到 $USER_HOME（$HOME 可能被挂载遮蔽）
    for name in zshrc vimrc zshrc.local.example; do
        src="$CONFIG_DIR/$name"
        [ -f "$src" ] || die "模板缺失：$src"
    done

    cp "$CONFIG_DIR/zshrc" "$SKEL_DIR/.zshrc"
    cp "$CONFIG_DIR/vimrc" "$SKEL_DIR/.vimrc"
    cp "$CONFIG_DIR/zshrc.local.example" "$SKEL_DIR/zshrc.local.example"
    chmod 0644 "$SKEL_DIR/.zshrc" "$SKEL_DIR/.vimrc" "$SKEL_DIR/zshrc.local.example"
}

# ---------------- 阶段与主流程 ----------------

stage_base() {
    install_apt_packages
    setup_command_aliases
    install_shellcheck
    install_docker_cli
    setup_user
    setup_sshd
    setup_locale
    setup_environment
}

stage_runtimes() {
    install_node
    install_go
    install_uv
    install_python
    install_pnpm
}

stage_android() {
    install_jdk
    install_android_sdk
}

stage_shell() {
    install_oh_my_zsh
    install_starship
    install_shell_baseline
}

main() {
    case "${1:-}" in
        base)     stage_base ;;
        runtimes) stage_runtimes ;;
        android)  stage_android ;;
        shell)    stage_shell ;;
        *)
            printf '用法：build.sh {base|runtimes|android|shell}\n' >&2
            exit 2
            ;;
    esac
    info "阶段完成：${1:-}"
}

main "$@"
