#!/bin/bash
set -eo pipefail
# ============================================================
# 构建期入口（以 root 执行）
# 语言链单一真源 = mise：镜像只装 mise 本体，不预装运行时。
# 运行时由项目 mise.toml 声明，首次 mise install 装进
# $HOME/.local/share/mise（挂载 home 时随挂载持久）。
# Tauri/Android 产物不在本地构建。
# ============================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR

# mise 数据目录不写死：默认 $HOME/.local/share/mise，随挂载的 home 持久。

log()   { echo "[build $(date +'%H:%M:%S')] $*" >&2; }
error() { echo "[build ERROR $(date +'%H:%M:%S')] $*" >&2; exit 1; }
warn()  { echo "[build WARN $(date +'%H:%M:%S')] $*" >&2; }

install_apt_packages() {
    local packages=("$@")
    log "安装 APT 包：${packages[*]}"
    apt-get update -qq || error "apt-get update 失败"
    apt-get install -y -qq --no-install-recommends "${packages[@]}" \
        || error "APT 安装失败：${packages[*]}"
    rm -rf /var/lib/apt/lists/*
}

# ---------- 1. 系统依赖 ----------
install_system_deps() {
    log "安装系统依赖"
    # apt-packages.txt 允许一行多个包名与行内注释：逐行去注释后按空白拆分。
    # 不能直接 mapfile（会把整行当成一个包名传给 apt-get）。
    local -a packages=()
    local -a words=()
    local line
    while IFS= read -r line || [ -n "$line" ]; do
        line=${line%%#*}
        [ -n "${line//[[:space:]]/}" ] || continue
        words=()
        read -r -a words <<< "$line"
        packages+=("${words[@]}")
    done < "${SCRIPT_DIR}/apt-packages.txt"
    [ "${#packages[@]}" -gt 0 ] || error "apt-packages.txt 为空"
    install_apt_packages "${packages[@]}"
}

# ---------- 2. 用户 ----------
setup_user_account() {
    log "配置 ubuntu 用户"
    if ! id -u ubuntu &>/dev/null; then
        useradd -m -s /bin/zsh -G sudo ubuntu || error "创建用户失败"
    fi

    # 密码设置必须放在 if 之外：官方 ubuntu:24.04 已自带 ubuntu 用户，
    # 若只在"新建时"设密码，镜像的默认密码就是空的。
    echo "ubuntu:ubuntu" | chpasswd || error "设置密码失败"

    # 官方镜像的 ubuntu 用户默认 shell 未必是 zsh，显式设置
    usermod -s /bin/zsh ubuntu || error "设置登录 shell 失败"

    # 免密 sudo
    echo 'ubuntu ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/ubuntu
    chmod 0440 /etc/sudoers.d/ubuntu

    mkdir -p /home/ubuntu
    chown -R ubuntu:ubuntu /home/ubuntu
}

# ---------- 3. sshd ----------
setup_sshd() {
    log "配置 sshd"
    # 运行期生成 host key（构建期生成会导致所有容器共享同一密钥）
    rm -f /etc/ssh/ssh_host_*

    # 显式允许密码登录：Ubuntu 云镜像片段可能覆盖默认值，
    # README 承诺的 ubuntu/ubuntu 初次登录依赖这一项。
    mkdir -p /etc/ssh/sshd_config.d
    cat > /etc/ssh/sshd_config.d/00-env-build.conf << 'EOF'
PasswordAuthentication yes
PermitRootLogin no
EOF
    chmod 644 /etc/ssh/sshd_config.d/00-env-build.conf

    mkdir -p /run/sshd
}

# ---------- 4. mise 本体 ----------
install_mise() {
    log "安装 mise 到 /usr/local/bin"
    local script
    script=$(curl -fsSL https://mise.run) || error "下载 mise 安装脚本失败"
    echo "$script" | MISE_INSTALL_PATH=/usr/local/bin/mise sh || error "安装 mise 失败"
    /usr/local/bin/mise --version || error "mise 无法运行"
}

# ---------- 5. shell 基线 ----------
install_shell_baseline() {
    log "安装 shell 基线到系统层"
    local zshrc_src="${SCRIPT_DIR}/zshrc"
    [ -f "$zshrc_src" ] || error "zshrc 模板缺失：$zshrc_src"
    cp "$zshrc_src" /etc/skel/.zshrc

    local vimrc_src="${SCRIPT_DIR}/vimrc"
    [ -f "$vimrc_src" ] || error "vimrc 模板缺失：$vimrc_src"
    cp "$vimrc_src" /etc/skel/.vimrc

    local example_src="${SCRIPT_DIR}/zshrc.local.example"
    [ -f "$example_src" ] || error "个人层示例缺失：$example_src"
    cp "$example_src" /etc/skel/zshrc.local.example

    # 不往 /home/ubuntu 复制：$HOME 可能被挂载遮蔽，播种统一由 entrypoint 负责
}

# ---------- 8. Oh My Zsh（系统层） ----------
install_oh_my_zsh() {
    log "安装 Oh My Zsh 到 /opt/oh-my-zsh"
    if [ ! -d /opt/oh-my-zsh ]; then
        git clone --depth=1 https://github.com/ohmyzsh/ohmyzsh.git /opt/oh-my-zsh \
            || error "克隆 oh-my-zsh 失败"
    fi

    local plugins_dir="/opt/oh-my-zsh/custom/plugins"
    local repo
    for repo in zsh-autosuggestions zsh-syntax-highlighting zsh-completions; do
        if [ ! -d "$plugins_dir/$repo" ]; then
            git clone --depth=1 "https://github.com/zsh-users/${repo}.git" "$plugins_dir/$repo" \
                || error "克隆插件失败：$repo"
        fi
    done
}

# ---------- 9. starship ----------
install_starship() {
    log "安装 starship"
    # 官方安装脚本默认装到 /usr/local/bin（系统层）。
    # 不用 mise 安装：mise 会把它装进数据目录，与「系统级二进制」的定位不符。
    curl -fsSL https://starship.rs/install.sh | sh -s -- --yes \
        || error "安装 starship 失败"
    [ -x /usr/local/bin/starship ] || error "starship 未安装到 /usr/local/bin"

    # 配置放系统层：$HOME 挂载后 ~/.config 会被宿主目录遮蔽
    mkdir -p /etc/starship
    /usr/local/bin/starship preset plain-text-symbols -o /etc/starship/starship.toml \
        || error "生成 starship 配置失败"

    log "starship 已安装：$(/usr/local/bin/starship --version | head -1)"
}

# ---------- 10. 环境变量固化 ----------
# ---------- 9. 环境变量固化 ----------
install_env_profile() {
    log "固化 mise 环境变量到 /etc/profile.d"
    # SSH 登录会话不继承 Docker ENV，必须靠 profile.d 注入。
    # 工具链装在 $HOME/.local/share/mise（随挂载的 home 持久），因此 PATH
    # 用 $HOME 在登录时展开，不写死用户路径。
    cat > /etc/profile.d/env-build.sh <<'EOF'
# mise 数据目录默认在 $HOME/.local/share/mise；shims 进 PATH 后，
# 登录 shell 不经 mise activate 也能直接调用项目声明的运行时。
export PATH="$HOME/.local/share/mise/shims:$PATH"
# 信任家目录下的项目配置，省掉每个项目手动 mise trust（单用户容器场景）
export MISE_TRUSTED_CONFIG_PATHS="$HOME"
EOF
    chmod 644 /etc/profile.d/env-build.sh
    log "shims PATH 与 mise trust 路径已固化"
}

# ============================================================
main() {
    log "=== 构建开始 ==="

    install_system_deps
    setup_user_account
    setup_sshd
    install_oh_my_zsh
    install_mise
    install_shell_baseline
    install_starship
    install_env_profile

    # 清理构建期脚本，避免进入运行期
    rm -rf /tmp/docker

    log "=== 构建完成 ==="
}

main "$@"
