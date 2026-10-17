#!/bin/bash
set -eo pipefail
# ============================================================
# 容器入口：运行期用户、SSH 准备、$HOME 播种与自检
#
# 默认用户 ubuntu / 密码 ubuntu。部署时可用环境变量覆盖：
#   SSH_USER / SSH_PASSWORD / SSH_PASSWORD_FILE / SSH_UID / SSH_GID / TARGET_HOME
# 家目录挂载点必须与 TARGET_HOME 一致（默认 /home/$SSH_USER）。
# 语言运行时由项目声明、装进 $HOME/.local/share/mise；镜像不预装。
# ============================================================

SSH_USER="${SSH_USER:-ubuntu}"
TARGET_HOME="${TARGET_HOME:-/home/$SSH_USER}"
SSH_UID="${SSH_UID:-}"
SSH_GID="${SSH_GID:-}"

log()  { echo "[entrypoint] $*"; }
warn() { echo "[entrypoint] 警告：$*" >&2; }
die()  { echo "[entrypoint] 错误：$*" >&2; exit 1; }

validate_user() {
    [ "$SSH_USER" = "root" ] && die "SSH_USER 不能是 root（sshd 已禁用 root 登录）"
    [[ "$SSH_USER" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || die "SSH_USER 非法：$SSH_USER"
}

ensure_user() {
    if id -u "$SSH_USER" >/dev/null 2>&1; then
        # 镜像自带用户（默认 ubuntu）：只确保 shell，不重建
        usermod -s /bin/zsh "$SSH_USER" 2>/dev/null || true
        local actual_home
        actual_home=$(getent passwd "$SSH_USER" | cut -d: -f6)
        if [ "$actual_home" != "$TARGET_HOME" ]; then
            warn "$SSH_USER 已存在，home=$actual_home；挂载请放到该路径，或调整 TARGET_HOME"
        fi
        return 0
    fi

    # UID/GID 优先级：显式环境变量 > 挂载目录属主 > 1000
    # 与挂载目录属主一致，宿主机文件才可写。
    local uid="$SSH_UID" gid="$SSH_GID" owner
    if [ -z "$uid" ] && [ -d "$TARGET_HOME" ]; then
        owner=$(stat -c '%u' "$TARGET_HOME")
        [ "$owner" != "0" ] && uid="$owner"
    fi
    if [ -z "$gid" ] && [ -d "$TARGET_HOME" ]; then
        owner=$(stat -c '%g' "$TARGET_HOME")
        [ "$owner" != "0" ] && gid="$owner"
    fi
    uid="${uid:-1000}"
    gid="${gid:-$uid}"

    if ! getent group "$gid" >/dev/null; then
        groupadd -g "$gid" "$SSH_USER" || die "创建组失败：gid=$gid"
    fi

    # 镜像自带 ubuntu=1000；自定义用户与它同 UID 时用 -o（Linux 允许多名同 UID）
    local -a args=(-M -d "$TARGET_HOME" -s /bin/zsh -u "$uid" -g "$gid")
    getent passwd "$uid" >/dev/null && args+=(-o)
    useradd "${args[@]}" "$SSH_USER" || die "创建用户失败：$SSH_USER"
    log "已创建用户 $SSH_USER（uid=$uid gid=$gid home=$TARGET_HOME）"

    echo "$SSH_USER ALL=(ALL) NOPASSWD:ALL" > "/etc/sudoers.d/$SSH_USER"
    chmod 0440 "/etc/sudoers.d/$SSH_USER"
}

seed_home() {
    local uid gid
    uid=$(id -u "$SSH_USER")
    gid=$(id -g "$SSH_USER")

    # Docker 新建的挂载目录可能是 root 所有；空目录直接改归属，
    # 非空目录只提示，避免误改宿主机已有文件。
    if [ ! -d "$TARGET_HOME" ]; then
        if mkdir -p "$TARGET_HOME" 2>/dev/null; then
            chown "$uid:$gid" "$TARGET_HOME" 2>/dev/null || true
        else
            warn "$TARGET_HOME 不可写，跳过播种"
            return 0
        fi
    elif [ "$(stat -c '%u' "$TARGET_HOME" 2>/dev/null)" = "0" ] \
        && [ -z "$(ls -A "$TARGET_HOME" 2>/dev/null)" ]; then
        chown "$uid:$gid" "$TARGET_HOME" 2>/dev/null || true
    fi

    # 基线 shell 配置：缺失时播种，已有则不动（不覆盖用户定制）
    local f
    for f in .zshrc .vimrc; do
        if [ ! -e "$TARGET_HOME/$f" ] && [ -f "/etc/skel/$f" ]; then
            if cp "/etc/skel/$f" "$TARGET_HOME/$f" 2>/dev/null; then
                chown "$uid:$gid" "$TARGET_HOME/$f" 2>/dev/null || true
                log "已播种 $TARGET_HOME/$f"
            else
                warn "无法播种 $TARGET_HOME/$f（目录只读？）"
            fi
        fi
    done

    local dir
    for dir in "$TARGET_HOME/.local" "$TARGET_HOME/.local/bin" \
               "$TARGET_HOME/.local/state" "$TARGET_HOME/.cache"; do
        mkdir -p "$dir" 2>/dev/null || continue
        chown "$uid:$gid" "$dir" 2>/dev/null || true
    done
}

apply_password() {
    local pass="${SSH_PASSWORD:-}"
    if [ -z "$pass" ] && [ -n "${SSH_PASSWORD_FILE:-}" ]; then
        if [ -r "$SSH_PASSWORD_FILE" ]; then
            pass=$(head -n1 "$SSH_PASSWORD_FILE")
        else
            warn "SSH_PASSWORD_FILE 不可读：$SSH_PASSWORD_FILE"
        fi
    fi

    if [ -z "$pass" ]; then
        [ "$SSH_USER" = "ubuntu" ] || warn "未提供 SSH_PASSWORD / SSH_PASSWORD_FILE：$SSH_USER 只能密钥登录"
        return 0
    fi

    if printf '%s:%s\n' "$SSH_USER" "$pass" | chpasswd; then
        log "已更新 $SSH_USER 密码"
    else
        warn "更新 $SSH_USER 密码失败"
    fi
}

check_home() {
    if command -v runuser >/dev/null 2>&1; then
        runuser -u "$SSH_USER" -- test -w "$TARGET_HOME" 2>/dev/null \
            || warn "$TARGET_HOME 对 $SSH_USER 不可写（宿主机执行: sudo chown -R <uid>:<gid> <挂载目录>）"
    fi
}

prepare_sshd() {
    # host key 在构建期被删除（避免所有容器共享同一密钥），运行期生成
    mkdir -p /run/sshd
    if compgen -G '/etc/ssh/ssh_host_*_key' >/dev/null; then
        return 0
    fi
    if ssh-keygen -A; then
        log "已生成 SSH host keys"
    else
        warn "SSH host key 生成失败（容器需以 root 启动）"
    fi
}

check_env() {
    if command -v mise >/dev/null 2>&1; then
        log "mise 就绪：$(mise --version 2>/dev/null | head -1)"
    else
        warn "mise 不在 PATH——镜像异常"
    fi

    if [ -d "$TARGET_HOME/.local/share/mise/installs" ]; then
        log "已安装运行时：$(ls "$TARGET_HOME/.local/share/mise/installs" 2>/dev/null | tr '\n' ' ')"
    else
        log "尚未安装语言运行时——进入项目后执行 mise install"
    fi
}

validate_user
ensure_user
seed_home
apply_password
check_home
prepare_sshd
check_env

exec "$@"
