#!/usr/bin/env bash
set -euo pipefail
# ============================================================
# AI 编码工具的安装与升级。
#
# 这几个工具周级更新，烘进镜像就等于「重建即降级」，所以由本脚本安装：
# 始终拉最新版，产物落在 $HOME/.local，随挂载的家目录持久。
#
#   ai-tools.sh install [工具...]   安装（缺省为全部）
#   ai-tools.sh update  [工具...]   升级到最新，与 install 同义
#   ai-tools.sh status              列出当前版本
#
# 退出码：0 成功；1 有工具安装失败；2 用法错误
# ============================================================

readonly BIN_DIR="${HOME}/.local/bin"
readonly CURL_OPTS=(--fail --silent --show-error --location --retry 3 --retry-delay 2)
readonly RELEASE_ASSET_SUFFIX="linux-x64.tar.gz"

# 工具 → 分发渠道。新增工具只改这两张表 + ALL_TOOLS。
# key 必须加引号：裸 key 会被静态分析当作未赋值的变量引用（SC2154）
readonly -A NPM_PACKAGES=(
    ["claude"]="@anthropic-ai/claude-code"
    ["codex"]="@openai/codex"
    ["opencode"]="opencode-ai"
)
readonly -A GITHUB_REPOS=(
    ["cc-switch-cli"]="SaladDay/cc-switch-cli"
)
readonly ALL_TOOLS=(claude codex opencode cc-switch-cli)

TMP_DIRS=()

info() { printf '[ai-tools] %s\n' "$*"; }
warn() { printf '[ai-tools] WARN: %s\n' "$*" >&2; }

cleanup_tmp() {
    local dir
    for dir in "${TMP_DIRS[@]}"; do
        [ -n "$dir" ] && rm -rf "$dir"
    done
}
trap cleanup_tmp EXIT

new_tmp() {
    local dir
    dir="$(mktemp -d)"
    TMP_DIRS+=("$dir")
    printf '%s\n' "$dir"
}

# ---------------- 网络 ----------------

fetch() {  # fetch <url> <目标文件>
    curl "${CURL_OPTS[@]}" -o "$2" "$1"
}

latest_tag() {  # latest_tag <owner/repo>
    curl "${CURL_OPTS[@]}" "https://api.github.com/repos/$1/releases/latest" \
        | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' | head -1
}

# ---------------- 安装 ----------------

npm_install() {  # npm_install <包名>
    local package="$1"
    info "npm install -g ${package}@latest"
    # 全局包落到 $HOME/.local（NPM_CONFIG_PREFIX 由 /etc/environment 设好），
    # 普通用户即可写入，且随家目录持久
    npm install -g "${package}@latest" --no-fund --no-audit
}

# 没有 npm 包的工具从 GitHub Release 取二进制；失败只影响单个工具
github_install() {  # github_install <工具名> <owner/repo>
    local tool="$1" repo="$2"
    local tag url tmp binary

    tag="$(latest_tag "$repo")"
    if [ -z "$tag" ]; then
        warn "$tool：取不到最新 tag（网络不通或 API 限流）"
        return 1
    fi

    url="https://github.com/${repo}/releases/download/${tag}/${tool}-${RELEASE_ASSET_SUFFIX}"
    info "下载 $url"

    tmp="$(new_tmp)"
    if ! fetch "$url" "$tmp/pkg.tar"; then
        warn "$tool：下载失败 $url"
        return 1
    fi
    if ! tar -xf "$tmp/pkg.tar" -C "$tmp"; then
        warn "$tool：解压失败"
        return 1
    fi

    binary="$(find "$tmp" -maxdepth 2 -type f -name "$tool*" -perm -u+x | head -1)"
    if [ -z "$binary" ]; then
        warn "$tool：压缩包里找不到可执行文件"
        return 1
    fi

    install -m 0755 "$binary" "$BIN_DIR/$tool"
}

install_tool() {  # install_tool <工具名>
    local tool="$1"

    if [ -n "${NPM_PACKAGES[$tool]:-}" ]; then
        npm_install "${NPM_PACKAGES[$tool]}"
    elif [ -n "${GITHUB_REPOS[$tool]:-}" ]; then
        github_install "$tool" "${GITHUB_REPOS[$tool]}"
    else
        warn "未知工具：$tool"
        return 1
    fi
}

# ---------------- 查询 ----------------

tool_version() {  # tool_version <工具名>：未安装时无输出
    local tool="$1"
    command -v "$tool" >/dev/null 2>&1 || return 0
    "$tool" --version 2>/dev/null | head -1
}

# ---------------- 命令 ----------------

cmd_install() {
    local tool failed=0

    mkdir -p "$BIN_DIR"
    for tool in "$@"; do
        info "安装 $tool"
        if install_tool "$tool"; then
            hash -r 2>/dev/null || true
            info "  $tool 完成：$(tool_version "$tool")"
        else
            warn "$tool 安装失败"
            failed=1
        fi
    done

    return "$failed"
}

cmd_status() {
    local tool version
    printf '%-16s %-8s %s\n' "工具" "状态" "版本"

    for tool in "${ALL_TOOLS[@]}"; do
        if command -v "$tool" >/dev/null 2>&1; then
            version="$(tool_version "$tool")"
            printf '%-16s %-8s %s\n' "$tool" "已安装" "${version:-未知}"
        else
            printf '%-16s %-8s %s\n' "$tool" "未安装" "-"
        fi
    done

    printf '\n安装位置：%s\n' "$BIN_DIR"
}

# ---------------- 主流程 ----------------

main() {
    local command="${1:-status}"
    if [ $# -gt 0 ]; then
        shift
    fi

    local -a tools=("$@")
    [ "${#tools[@]}" -gt 0 ] || tools=("${ALL_TOOLS[@]}")

    case "$command" in
        install|update)
            cmd_install "${tools[@]}"
            ;;
        status)
            cmd_status
            ;;
        *)
            printf '用法：ai-tools.sh {install|update|status} [工具...]\n' >&2
            printf '可用工具：%s\n' "${ALL_TOOLS[*]}" >&2
            exit 2
            ;;
    esac
}

main "$@"
