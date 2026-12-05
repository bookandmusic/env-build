#!/usr/bin/env bash
set -euo pipefail

: "${USER_NAME:?由 Dockerfile ENV 提供}"
: "${USER_HOME:?由 Dockerfile ENV 提供}"
: "${SKEL_DIR:?由 Dockerfile ENV 提供}"
readonly USER_NAME USER_HOME SKEL_DIR
readonly SSH_RUN_DIR=/run/sshd
readonly HOST_KEY_DIR=/var/lib/ssh-host-keys
readonly ENVIRONMENT_FILE=/etc/environment
readonly SSH_ENV_VARS=(TZ LANG LC_ALL USER_HOME MISE_DATA_DIR MISE_CACHE_DIR MISE_NODE_MIRROR_URL
    NPM_CONFIG_REGISTRY YARN_REGISTRY GOPROXY PIP_INDEX_URL UV_INDEX_URL
    ANDROID_SDK_MIRROR_URL RUSTUP_DIST_SERVER RUSTUP_UPDATE_ROOT)

info() { printf '[entrypoint] %s\n' "$*"; }
die() { printf '[entrypoint] ERROR: %s\n' "$*" >&2; exit 1; }

seed_home() {
    local home_mode
    if [ "$(stat -c %u "$USER_HOME")" = 0 ] && [ -z "$(ls -A "$USER_HOME")" ]; then
        chown "$USER_NAME:$USER_NAME" "$USER_HOME"
    fi
    home_mode="$(stat -Lc %a "$USER_HOME")"
    if [ "$(stat -Lc %u "$USER_HOME")" != "$(id -u "$USER_NAME")" ] || (( 8#$home_mode & 8#022 )); then
        die "$USER_HOME 的属主必须是 $USER_NAME，且组和其他用户不能写入（sshd StrictModes）"
    fi
    runuser -u "$USER_NAME" -- test -w "$USER_HOME" \
        || die "$USER_HOME 不可写，请检查挂载目录属主（UID/GID 1000）"

    runuser -u "$USER_NAME" -- bash -c '
        set -euo pipefail
        cd "$1"
        mkdir -p .ssh .config .local/share .cache .cargo
        chmod 700 .ssh
        for file in zshrc.local.example .cargo/config.toml; do
            [ -e "$file" ] || cp "$2/$file" "$file"
        done
    ' bash "$USER_HOME" "$SKEL_DIR"
}

ensure_ssh_keys() {
    local user_keys="$USER_HOME/.ssh/authorized_keys"
    local legacy_keys="$USER_HOME/.ssh/authorized_keys.compose"

    if [ -f "$user_keys" ]; then
        chmod 0600 "$user_keys"
    fi
    if [ ! -s "$user_keys" ]; then
        info "未提供 $user_keys，使用密码登录"
    fi
    if [ -e "$legacy_keys" ] || [ -L "$legacy_keys" ]; then
        rm -- "$legacy_keys"
        info "已移除旧的 $legacy_keys"
    fi
}

set_password() {
    local password
    [ -n "${DEV_PASSWORD:-}" ] || die "DEV_PASSWORD 必须设置"
    password="$DEV_PASSWORD"
    case "$password" in
        *$'\n'*|*$'\r'*) die "DEV_PASSWORD 不能包含换行" ;;
    esac
    printf '%s:%s\n' "$USER_NAME" "$password" | chpasswd
}

write_ssh_environment() {
    local name value tmp
    tmp="$(mktemp)"
    if [ -f "$ENVIRONMENT_FILE" ]; then
        cp "$ENVIRONMENT_FILE" "$tmp"
    else
        : > "$tmp"
    fi
    for name in "${SSH_ENV_VARS[@]}"; do
        sed -i "/^${name}=/d" "$tmp"
        [ -v "$name" ] || continue
        value="${!name}"
        case "$value" in
            *$'\n'*|*$'\r'*|*\"*|*\\*|*'#'*) die "$name 含 /etc/environment 不支持的字符" ;;
        esac
        printf '%s="%s"\n' "$name" "$value" >> "$tmp"
    done
    install -m 0644 "$tmp" "$ENVIRONMENT_FILE"
    rm -f "$tmp"
}

prepare_sshd() {
    local key="$HOST_KEY_DIR/ssh_host_ed25519_key"
    install -d -m 0755 "$SSH_RUN_DIR"
    install -d -o root -g root -m 0700 "$HOST_KEY_DIR"
    if [ ! -e "$key" ]; then
        ssh-keygen -q -t ed25519 -N '' -f "$key"
        info "已生成 SSH Host Key"
    fi
    /usr/sbin/sshd -t
}

restore_pm2() {
    local dump="$USER_HOME/.pm2/dump.pm2" status
    [ -s "$dump" ] || return 0

    if timeout 30 runuser -u "$USER_NAME" -- bash -lc '
        command -v pm2 >/dev/null 2>&1 || exit 3
        pm2 resurrect >/dev/null 2>&1
    '; then
        info "已从 $dump 恢复 PM2 进程"
    else
        status=$?
        [ "$status" -eq 3 ] || info "PM2 恢复失败，可在容器内执行 pm2 resurrect"
    fi
}

main() {
    write_ssh_environment
    seed_home
    ensure_ssh_keys
    set_password
    prepare_sshd
    restore_pm2
    exec "$@"
}

main "$@"
