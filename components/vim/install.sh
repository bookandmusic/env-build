#!/usr/bin/env bash
set -euo pipefail

COMPONENT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly COMPONENT_DIR
: "${VIM_RUNTIME_DIR:?由 Dockerfile ENV 提供}"
: "${VIM_RUNTIME_REPO:?由 Dockerfile ARG 提供}"
readonly VIM_RUNTIME_DIR VIM_RUNTIME_REPO

git clone --depth=1 "$VIM_RUNTIME_REPO" "$VIM_RUNTIME_DIR"
find "$VIM_RUNTIME_DIR" -name .git -prune -exec rm -rf {} +

# amix 默认把用户配置和 undo 写到 ~/.vim_runtime；系统级安装时改到用户可写路径。
sed -i \
    -e 's|~/.vim_runtime/my_configs.vim|~/.vimrc.local|g' \
    -e 's|~/.vim_runtime/temp_dirs/undodir|~/.cache/vim/undo|g' \
    "$VIM_RUNTIME_DIR/vimrcs/extended.vim"
sed -i "s|~/.vim_runtime|$VIM_RUNTIME_DIR|g" "$VIM_RUNTIME_DIR/vimrcs/plugins_config.vim"

install -m 0644 "$COMPONENT_DIR/vimrc.local" /etc/vim/vimrc.local
