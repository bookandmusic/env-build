#!/usr/bin/env bash
set -euo pipefail

COMPONENT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly COMPONENT_DIR
: "${OMZ_REPO:?由 Dockerfile ARG 提供}"
: "${ZSH_PLUGIN_REPO_BASE:?由 Dockerfile ARG 提供}"
: "${STARSHIP_VERSION:?由 Dockerfile ARG 提供}"
: "${STARSHIP_SHA256:?由 Dockerfile ARG 提供}"
: "${STARSHIP_DOWNLOAD_BASE:?由 Dockerfile ARG 提供}"
: "${SKEL_DIR:?由 Dockerfile ENV 提供}"
: "${STARSHIP_CONFIG:?由 Dockerfile ENV 提供}"

readonly ZSH_ROOT=/opt/oh-my-zsh
readonly ZSH_PLUGIN_ROOT="$ZSH_ROOT/custom/plugins"
readonly PLUGIN_BASE="${ZSH_PLUGIN_REPO_BASE%/}"
readonly DOWNLOAD_BASE="${STARSHIP_DOWNLOAD_BASE%/}"
TMP_DIR="$(mktemp -d)"
readonly TMP_DIR
trap 'rm -rf "$TMP_DIR"' EXIT

clone_repo() {
    local repo="$1" destination="$2" attempt
    for attempt in 1 2 3; do
        if git clone --depth=1 "$repo" "$destination"; then
            find "$destination" -name .git -prune -exec rm -rf {} +
            return 0
        fi
        rm -rf "$destination"
        sleep $((attempt * 2))
    done
    return 1
}

clone_repo "$OMZ_REPO" "$ZSH_ROOT"
install -d -m 0755 "$ZSH_PLUGIN_ROOT"
clone_repo "$PLUGIN_BASE/zsh-autosuggestions.git" "$ZSH_PLUGIN_ROOT/zsh-autosuggestions"
clone_repo "$PLUGIN_BASE/zsh-syntax-highlighting.git" "$ZSH_PLUGIN_ROOT/zsh-syntax-highlighting"
clone_repo "$PLUGIN_BASE/zsh-completions.git" "$ZSH_PLUGIN_ROOT/zsh-completions"

curl --fail --silent --show-error --location --ipv4 --retry 4 --retry-delay 3 \
    --retry-all-errors --connect-timeout 15 --max-time 300 \
    --user-agent "env-build/starship-$STARSHIP_VERSION" \
    -o "$TMP_DIR/starship.tar.gz" \
    "$DOWNLOAD_BASE/v$STARSHIP_VERSION/starship-x86_64-unknown-linux-musl.tar.gz"
printf '%s  %s\n' "$STARSHIP_SHA256" "$TMP_DIR/starship.tar.gz" | sha256sum --check
tar -xzf "$TMP_DIR/starship.tar.gz" -C "$TMP_DIR" starship
install -m 0755 "$TMP_DIR/starship" /usr/local/bin/starship

install -d -m 0755 "$(dirname -- "$STARSHIP_CONFIG")"
starship preset plain-text-symbols -o "$STARSHIP_CONFIG"
starship --version | grep -Fq "starship $STARSHIP_VERSION"

install -m 0644 "$COMPONENT_DIR/zshrc.local.example" "$SKEL_DIR/zshrc.local.example"
install -m 0644 "$COMPONENT_DIR/env-build.zshrc" /etc/zsh/env-build.zshrc
grep -Fq '/etc/zsh/env-build.zshrc' /etc/zsh/zshrc \
    || printf '\n# env-build 系统级默认配置\nsource /etc/zsh/env-build.zshrc\n' >> /etc/zsh/zshrc

# Ubuntu 的 zsh/newuser 模块在 Home 没有启动文件时强制弹出新用户向导。
# 默认配置在 /etc/zsh，Home 不生成 .zshrc，因此直接禁用该向导。
newuser_script="$(dpkg-query -L zsh-common | awk '/\/scripts\/newuser$/ { print; exit }')"
[ -n "$newuser_script" ] || { echo "未找到 zsh newuser 脚本" >&2; exit 1; }
printf '%s\n' '# dev-container: 新用户向导已禁用，默认配置由 /etc/zsh 提供。' > "$newuser_script"

printf '\n. /etc/profile.d/mise.sh\n' >> /etc/zsh/zshenv
sed -i '1i. /etc/profile.d/mise.sh' /etc/bash.bashrc
cat >> /etc/bash.bashrc <<'BASHRC'

if [ "$HOME" = "${USER_HOME:-/home/ubuntu}" ]; then
    eval "$(/usr/local/bin/mise activate bash)"
fi
BASHRC
