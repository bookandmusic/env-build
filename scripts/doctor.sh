#!/usr/bin/env bash
set -uo pipefail
# 不用 -e：断言失败要继续跑完并汇总，而不是在第一处退出
# ============================================================
# 容器环境自检：定位「为什么这个容器不好用」。
#
# 只读，不修改任何东西。把镜像承诺的东西逐项验一遍，输出
# 「失败」（阻断，退出码 1）与「警告」（提示）。
# ============================================================

readonly BIN_DIR=/usr/local/bin
readonly SBIN_DIR=/usr/local/sbin
readonly SKEL_DIR=/etc/skel
readonly OMZ_DIR=/opt/oh-my-zsh
readonly ANDROID_SDK_DIR="${ANDROID_HOME:-/usr/local/android-sdk}"
readonly ENVIRONMENT_FILE=/etc/environment
readonly SSHD_CONF=/etc/ssh/sshd_config.d/00-env-build.conf

readonly RUNTIME_COMMANDS=(node go java python3 pnpm uv)
readonly ANDROID_SUBDIRS=(platforms build-tools platform-tools cmdline-tools licenses)

failures=0
warnings=0

ok()      { printf '  ✓ %s\n' "$*"; }
bad()     { printf '  ✗ %s\n' "$*" >&2; failures=$((failures + 1)); }
warn()    { printf '  ! %s\n' "$*" >&2; warnings=$((warnings + 1)); }
section() { printf '\n== %s ==\n' "$*"; }

# ---------------- 断言 ----------------

check_cmd() {  # check_cmd <命令>
    if command -v "$1" >/dev/null 2>&1; then
        ok "$1：$(command -v "$1")"
    else
        bad "$1 不在 PATH"
    fi
}

check_run() {  # check_run <描述> <命令...>
    local desc="$1"
    shift
    if "$@" >/dev/null 2>&1; then
        ok "$desc"
    else
        bad "$desc"
    fi
}

check_dir() {  # check_dir <描述> <路径>
    if [ -d "$2" ]; then
        ok "$1：$2"
    else
        bad "$1 缺失：$2"
    fi
}

check_file() {  # check_file <描述> <路径>
    if [ -e "$2" ]; then
        ok "$1：$2"
    else
        bad "$1 缺失：$2"
    fi
}

check_env_dir() {  # check_env_dir <变量名>
    local name="$1" value="${!1:-}"
    if [ -n "$value" ] && [ -d "$value" ]; then
        ok "$name=$value"
    else
        bad "$name 未设置或目录不存在：${value:-空}"
    fi
}

# ---------------- 检查项 ----------------

check_runtimes() {
    section "语言运行时"
    local cmd
    for cmd in "${RUNTIME_COMMANDS[@]}"; do
        check_cmd "$cmd"
    done

    check_dir "GOROOT" /usr/local/go
    check_dir "JDK 软链" /usr/local/jdk
    check_run "python3 可执行" python3 -V
}

check_docker() {
    section "Docker 客户端"
    check_cmd docker
    check_run "compose 插件可用" docker compose version
    check_run "buildx 插件可用" docker buildx version

    # context 属于使用者配置：只提示，不判失败
    if docker context show >/dev/null 2>&1; then
        ok "当前 context：$(docker context show 2>/dev/null)"
    else
        warn "docker context 不可读（未配置外部 daemon 时属正常）"
    fi
}

check_android() {
    section "Android"
    check_env_dir JAVA_HOME
    check_env_dir ANDROID_HOME
    check_cmd android

    local sub
    for sub in "${ANDROID_SUBDIRS[@]}"; do
        check_dir "SDK 目录" "$ANDROID_SDK_DIR/$sub"
    done

    if grep -q '^ANDROID_HOME=' "$ENVIRONMENT_FILE" 2>/dev/null; then
        ok "$ENVIRONMENT_FILE 含 ANDROID_HOME（SSH 会话可见）"
    else
        bad "$ENVIRONMENT_FILE 缺少 ANDROID_HOME（SSH 会话拿不到）"
    fi
}

check_system() {
    section "系统层"
    check_dir "Oh My Zsh" "$OMZ_DIR"
    check_file "shell 基线" "$SKEL_DIR/.zshrc"
    check_file "个人层示例" "$SKEL_DIR/zshrc.local.example"
    check_file "sshd 二进制" /usr/sbin/sshd

    if grep -qs '^UsePAM yes' "$SSHD_CONF"; then
        ok "sshd UsePAM 已开启"
    else
        warn "$SSHD_CONF 未开启 UsePAM，SSH 会话拿不到 $ENVIRONMENT_FILE 里的变量"
    fi
}

check_home() {
    section "用户层"
    if [ -f "$HOME/.zshrc" ]; then
        ok "$HOME/.zshrc 存在"
    else
        warn "$HOME/.zshrc 缺失（挂载空目录时由 entrypoint 播种）"
    fi

    if [ -w "$HOME" ]; then
        ok "$HOME 可写"
    else
        bad "$HOME 不可写（检查挂载目录属主）"
    fi

    if mountpoint -q "$HOME" 2>/dev/null; then
        ok "$HOME 是挂载点（持久化已生效）"
    else
        warn "$HOME 不是挂载点——容器重建后用户数据会丢失"
    fi
}

check_scripts() {
    section "脚本"
    check_file "容器入口" "$BIN_DIR/entrypoint.sh"

    local name
    for name in doctor.sh ai-tools.sh; do
        check_file "运维脚本" "$SBIN_DIR/$name"
    done
}

check_personal() {
    section "个人配置"

    if [ ! -f "$HOME/.zshrc.local" ]; then
        warn "个人层缺失：可复制 $SKEL_DIR/zshrc.local.example"
        return 0
    fi

    ok "个人层：$HOME/.zshrc.local"
    if grep -qE "://[^/\"' ]+:[^/\"'@]+@" "$HOME/.zshrc.local" 2>/dev/null; then
        warn "$HOME/.zshrc.local 含硬编码凭据（该文件不入库，但注意泄露风险）"
    fi
}

# ---------------- 主流程 ----------------

main() {
    check_runtimes
    check_docker
    check_android
    check_system
    check_home
    check_scripts
    check_personal

    printf '\n结果：失败 %d 项，警告 %d 项\n' "$failures" "$warnings"
    [ "$failures" -eq 0 ] || exit 1
}

main "$@"
