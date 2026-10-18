#!/bin/bash
set -eo pipefail
# ============================================================
# 环境自检：定位「为什么这个容器不好用」
# 只读，不修改任何东西。任一关键项缺失即返回非 0。
# ============================================================

FAILED=0
WARNED=0

ok()   { echo "  ✓ $*"; }
bad()  { echo "  ✗ $*" >&2; FAILED=$((FAILED + 1)); }
warn() { echo "  ! $*" >&2; WARNED=$((WARNED + 1)); }

echo "== 系统层 =="
[ -x /usr/local/bin/mise ] && ok "mise：$(/usr/local/bin/mise --version 2>/dev/null || echo '版本未知')" \
    || bad "mise 缺失（应为 /usr/local/bin/mise）"

# 镜像不提供全局版本基线：版本由项目 mise.toml 声明。
# 若存在 /etc/mise/config.toml，说明有人手工加了系统层，只提示不阻断。
if [ -f /etc/mise/config.toml ]; then
    warn "检测到 /etc/mise/config.toml（镜像不应预置全局版本；确认是否手工添加）"
else
    ok "无镜像级版本基线（版本由项目 mise.toml 声明）"
fi

[ -d /opt/oh-my-zsh ] && ok "Oh My Zsh：/opt/oh-my-zsh" || bad "Oh My Zsh 缺失"

[ -f /etc/skel/.zshrc ] && ok "shell 基线：/etc/skel/.zshrc" || bad "shell 基线缺失"

echo
echo "== 用户层 =="
[ -f "$HOME/.zshrc" ] && ok "$HOME/.zshrc 存在" \
    || warn "$HOME/.zshrc 缺失（挂载空目录时由 entrypoint 播种）"

[ -w "$HOME" ] && ok "$HOME 可写" || bad "$HOME 不可写（检查挂载目录属主）"

case "$HOME" in
    /home/*) ok "HOME 路径正常：$HOME" ;;
    *)       warn "HOME 异常：$HOME" ;;
esac

if mountpoint -q "$HOME" 2>/dev/null; then
    ok "$HOME 是挂载点（持久化已生效）"
else
    warn "$HOME 不是挂载点——容器重建后用户数据会丢失"
fi

echo
echo "== 工具链（mise → \$HOME/.local/share/mise）==="
mise_dir="${MISE_DATA_DIR:-$HOME/.local/share/mise}"
if [ -d "$mise_dir/installs" ]; then
    local_count=$(find "$mise_dir/installs" -maxdepth 1 -mindepth 1 2>/dev/null | wc -l)
    ok "mise 数据目录：$mise_dir（$local_count 个运行时）"
else
    warn "尚未安装运行时：$mise_dir 不存在（进入项目后 mise install）"
fi

# 版本来源优先级：项目 mise.toml > 个人全局 ~/.config/mise/config.toml
if [ -f "$HOME/.config/mise/config.toml" ]; then
    ok "个人全局声明：$HOME/.config/mise/config.toml（项目 mise.toml 优先）"
fi

for tool in node python go uv; do
    if command -v "$tool" &>/dev/null; then
        ok "$tool：$(command -v "$tool")"
    else
        warn "$tool 未安装（项目里 mise install 后可用）"
    fi
done

echo
echo "== 配置 =="
if [ -f "$HOME/.zshrc.local" ]; then
    ok "个人层：$HOME/.zshrc.local"
    if grep -qE "://[^/\"' ]+:[^/\"'@]+@" "$HOME/.zshrc.local" 2>/dev/null; then
        warn "$HOME/.zshrc.local 含硬编码凭据（该文件不入库，但请注意泄露风险）"
    fi
else
    warn "个人层缺失：可复制 /etc/skel/zshrc.local.example"
fi

echo
echo "结果：失败 $FAILED 项，警告 $WARNED 项"
[ "$FAILED" -eq 0 ] || exit 1
