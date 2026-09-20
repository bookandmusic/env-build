#!/bin/bash
set -eo pipefail
# ============================================================
# User 阶段：用户态配置（id -u != 0，即 ubuntu 用户）
# 包含：Oh My Zsh、starship 配置、vimrc、mise 工具链、gopls/dlv、Tauri CLI
# 公共函数（log/error/add_to_zshrc 等）由 setup.sh source 时注入
# ============================================================

# ---------- Shell 环境 ----------
setup_oh_my_zsh() {
    log "Installing Oh My Zsh..."
    if [ ! -d "$HOME/.oh-my-zsh" ]; then
        RUNZSH=no CHSH=no sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)"
    fi

    # 插件
    local plugins_dir="$HOME/.oh-my-zsh/custom/plugins"
    safe_git_clone "https://github.com/zsh-users/zsh-autosuggestions.git" "$plugins_dir/zsh-autosuggestions"
    safe_git_clone "https://github.com/zsh-users/zsh-syntax-highlighting.git" "$plugins_dir/zsh-syntax-highlighting"
    safe_git_clone "https://github.com/zsh-users/zsh-completions.git" "$plugins_dir/zsh-completions"

    # .zshrc
    create_config_file "$HOME/.zshrc" \
'export ZSH="$HOME/.oh-my-zsh"
ZSH_THEME="agnoster"
plugins=(git sudo z zsh-autosuggestions zsh-syntax-highlighting zsh-completions python golang)
source $ZSH/oh-my-zsh.sh'
}

setup_user_path() {
    # 用户级可执行目录：ai-tools/mise 在 ~/.local/bin，go install 产物在 ~/go/bin
    add_to_zshrc 'export PATH="$HOME/.local/bin:$HOME/go/bin:$PATH"'
}

setup_starship() {
    log "Configuring starship..."
    if [ ! -x /usr/local/bin/starship ]; then
        warn "starship binary not found at /usr/local/bin/starship, skipping config"
        return 0
    fi

    mkdir -p "$HOME/.config"
    /usr/local/bin/starship preset plain-text-symbols -o "$HOME/.config/starship.toml"
    add_to_zshrc 'eval "$(starship init zsh)"'
}

setup_vim() {
    log "Setting up vim config..."
    local vimrc_src="${SCRIPT_DIR}/configs/vimrc"
    if [ -f "$vimrc_src" ]; then
        cp "$vimrc_src" "$HOME/.vimrc"
    else
        warn "vimrc config not found at $vimrc_src, skipping"
    fi
}

# ---------- mise 工具链 ----------
setup_mise() {
    log "Installing mise..."
    mkdir -p "$HOME/.local/bin"

    local mise_script
    mise_script=$(curl -fsSL https://mise.run) || error "Failed to download mise installer"
    echo "$mise_script" | MISE_INSTALL_PATH="$HOME/.local/bin/mise" sh || error "Failed to install mise"

    add_to_zshrc 'eval "$($HOME/.local/bin/mise activate zsh)"'
    export PATH="$HOME/.local/bin:$PATH"
}

setup_languages() {
    log "Installing language toolchains via mise..."
    "$HOME/.local/bin/mise" settings set experimental true

    local tools=("python@3.13" "go@1.25" "node@24" "uv")
    for tool in "${tools[@]}"; do
        log "Installing $tool..."
        "$HOME/.local/bin/mise" use -g "$tool" || warn "Failed to install $tool, continuing..."
    done

    eval "$($HOME/.local/bin/mise activate bash)"

    # Go 工具
    log "Installing Go tools..."
    go install -v golang.org/x/tools/gopls@latest || warn "Failed to install gopls"
    go install -v github.com/go-delve/delve/cmd/dlv@latest || warn "Failed to install dlv"
}

setup_tauri_cli() {
    log "Installing Tauri v2 CLI (npm @tauri-apps/cli)..."
    if ! command -v npm &>/dev/null; then
        warn "npm not found (mise node missing?), skipping tauri CLI"
        return 0
    fi

    npm install -g "@tauri-apps/cli@^2" || warn "Failed to install @tauri-apps/cli, continuing..."
    command -v tauri &>/dev/null && log "tauri CLI installed: $(tauri --version)"
}

# ============================================================
# 执行
# ============================================================
run_user_stage() {
    log "=== User stage starting ==="
    # 确保用户目录存在
    mkdir -p "$HOME/.local/bin" "$HOME/.config"

    setup_oh_my_zsh
    setup_user_path
    setup_starship
    setup_vim
    setup_mise
    setup_languages
    setup_tauri_cli

    log "=== User stage completed ==="
}
