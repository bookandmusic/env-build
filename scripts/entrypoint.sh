#!/usr/bin/env bash
set -euo pipefail
# ============================================================
# 容器入口（PID 1）。
#
# 职责：对齐挂载目录属主、播种家目录基线、准备 sshd、启动 CMD。
# 非致命问题只 warn，不阻止容器启动——容器起不来的排查成本远高于
# 少一个环境变量。
#
# 用户与家目录固定为 ubuntu / /home/ubuntu：环境变量已按此写死，
# 改变它们等于换镜像。可选注入：SSH_PASSWORD / SSH_PASSWORD_FILE。
# ============================================================

readonly USER_NAME=ubuntu
readonly USER_HOME=/home/ubuntu
readonly SKEL_DIR=/etc/skel
readonly HOME_SUBDIRS=(.local .local/bin .local/state .cache go)

info() { printf '[entrypoint] %s\n' "$*"; }
warn() { printf '[entrypoint] WARN: %s\n' "$*" >&2; }

# ---------------- 属主对齐 ----------------

# 挂载目录属主与容器内 ubuntu 不一致时改过来，否则写不进去。
# 属主已被其他账号占用时保持原样，只提示。
align_uid() {
    if [ ! -d "$USER_HOME" ]; then
        mkdir -p "$USER_HOME" 2>/dev/null \
            || { warn "$USER_HOME 无法创建，跳过属主对齐"; return 0; }
    fi

    local current target_uid target_gid
    current="$(id -u "$USER_NAME")"
    target_uid="$(stat -c '%u' "$USER_HOME" 2>/dev/null || echo 0)"
    target_gid="$(stat -c '%g' "$USER_HOME" 2>/dev/null || echo 0)"
    [ "$target_uid" = "0" ] && target_uid=1000
    [ "$target_gid" = "0" ] && target_gid="$target_uid"

    [ "$target_uid" = "$current" ] && return 0

    if getent passwd "$target_uid" >/dev/null 2>&1; then
        warn "$USER_HOME 属主 uid=$target_uid 已被其他账号占用，维持 uid=$current"
        return 0
    fi

    groupmod -g "$target_gid" "$USER_NAME" 2>/dev/null || true
    if usermod -u "$target_uid" -g "$target_gid" "$USER_NAME" 2>/dev/null; then
        chown -R "$USER_NAME:$USER_NAME" "$USER_HOME" 2>/dev/null || true
        info "已对齐属主：uid=$target_uid gid=$target_gid"
    else
        warn "属主对齐失败（目标 uid=$target_uid）"
    fi
}

# ---------------- 家目录播种 ----------------

seed_home() {
    local uid gid item
    uid="$(id -u "$USER_NAME")"
    gid="$(id -g "$USER_NAME")"

    # 挂载点是 root 所有的空目录时改归属；非空目录不动，避免误改宿主文件
    if [ "$(stat -c '%u' "$USER_HOME" 2>/dev/null)" = "0" ] \
        && [ -z "$(ls -A "$USER_HOME" 2>/dev/null)" ]; then
        chown "$uid:$gid" "$USER_HOME" 2>/dev/null || true
    fi

    for item in .zshrc .vimrc; do
        seed_file "$item" "$uid" "$gid"
    done

    for item in "${HOME_SUBDIRS[@]}"; do
        mkdir -p "$USER_HOME/$item" 2>/dev/null || continue
        chown "$uid:$gid" "$USER_HOME/$item" 2>/dev/null || true
    done
}

# 只在缺失时播种，绝不覆盖用户已有文件
seed_file() {
    local name="$1" uid="$2" gid="$3"
    [ -e "$USER_HOME/$name" ] && return 0
    [ -f "$SKEL_DIR/$name" ] || return 0

    if cp "$SKEL_DIR/$name" "$USER_HOME/$name" 2>/dev/null; then
        chown "$uid:$gid" "$USER_HOME/$name" 2>/dev/null || true
        info "已播种 $USER_HOME/$name"
    else
        warn "无法播种 $USER_HOME/$name（目录只读？）"
    fi
}

# ---------------- 可选注入 ----------------

apply_password() {
    local pass="${SSH_PASSWORD:-}"

    if [ -z "$pass" ] && [ -n "${SSH_PASSWORD_FILE:-}" ]; then
        if [ -r "$SSH_PASSWORD_FILE" ]; then
            pass="$(head -n1 "$SSH_PASSWORD_FILE")"
        else
            warn "SSH_PASSWORD_FILE 不可读：$SSH_PASSWORD_FILE"
        fi
    fi
    [ -n "$pass" ] || return 0

    if printf '%s:%s\n' "$USER_NAME" "$pass" | chpasswd; then
        info "已更新 $USER_NAME 的密码"
    else
        warn "更新密码失败"
    fi
}

# ---------------- sshd ----------------

prepare_sshd() {
    mkdir -p /run/sshd

    if compgen -G '/etc/ssh/ssh_host_*_key' >/dev/null; then
        return 0
    fi

    if ssh-keygen -A; then
        info "已生成 SSH host key"
    else
        warn "SSH host key 生成失败（容器需以 root 启动）"
    fi
}

# ---------------- 自检 ----------------

# 只查一项：家目录不可写时用户进去什么也做不了，且日志里没有任何线索。
# 其余环境项由 doctor.sh 负责，用户在容器里随时可跑。
check_home_writable() {
    if runuser -u "$USER_NAME" -- test -w "$USER_HOME" 2>/dev/null; then
        info "$USER_HOME 可写"
    else
        warn "$USER_HOME 对 $USER_NAME 不可写（宿主机执行：sudo chown -R 1000:1000 <挂载目录>）"
    fi
}

# ---------------- 主流程 ----------------

main() {
    align_uid
    seed_home
    apply_password
    prepare_sshd
    check_home_writable

    exec "$@"
}

main "$@"
