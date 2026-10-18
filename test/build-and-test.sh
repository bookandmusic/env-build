#!/bin/bash
set -eo pipefail
set -E
# ============================================================
# 镜像验证：静态检查 + 运行时断言
# 任一断言失败即返回非 0（旧版用 `&& echo ✓ || echo ✗` 永远 exit 0）
# ============================================================

# CI 中任何未捕获的中断也写成注解，否则只能看到 "exit code 1"
trap 'rc=$?; if [ "${GITHUB_ACTIONS:-}" = "true" ]; then echo "::error title=测试脚本中断::line $LINENO exit $rc"; if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then echo "- ✗ 脚本中断：line $LINENO exit $rc" >> "$GITHUB_STEP_SUMMARY"; fi; fi' ERR

IMAGE="${1:-env-build:test}"
FAILED=0
PASSED=0

pass() { echo "  ✓ $*"; PASSED=$((PASSED + 1)); }
fail() {
    echo "  ✗ $*" >&2
    # CI 里把失败项写成 annotation / summary：无需登录也能看到具体断言
    if [ "${GITHUB_ACTIONS:-}" = "true" ]; then
        echo "::error title=断言失败::$*"
        if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
            echo "- ✗ $*" >> "$GITHUB_STEP_SUMMARY"
        fi
    fi
    FAILED=$((FAILED + 1))
}

# ---------- 静态检查 ----------
static_checks() {
    echo "== 静态检查 =="

    local f
    for f in docker/*.sh scripts/*.sh test/*.sh; do
        [ -f "$f" ] || continue
        if bash -n "$f" 2>/dev/null; then
            pass "语法：$f"
        else
            fail "语法：$f"
        fi
    done

    # 凭据扫描：仓库中不得出现硬编码的用户名:密码@主机 形式
    if grep -rqE "://[^/\"' ]+:[^/\"'@]+@[0-9]" docker/ scripts/ test/ 2>/dev/null; then
        fail "发现硬编码凭据"
    else
        pass "无硬编码凭据"
    fi

    # 构建期资源必须存在（缺失会导致构建静默降级）
    for f in docker/apt-packages.txt docker/zshrc docker/vimrc docker/entrypoint.sh; do
        if [ -f "$f" ]; then
            pass "资源存在：$f"
        else
            fail "资源缺失：$f"
        fi
    done

    # 脚本必须可执行（CI 中按 ./xxx 调用）
    for f in docker/build.sh docker/entrypoint.sh scripts/doctor.sh test/build-and-test.sh; do
        if [ -x "$f" ]; then
            pass "可执行：$f"
        else
            fail "缺少可执行位：$f"
        fi
    done
}

# ---------- 运行时断言 ----------
runtime_checks() {
    echo "== 运行时断言 =="

    if ! docker image inspect "$IMAGE" &>/dev/null; then
        fail "镜像不存在：$IMAGE"
        return 0
    fi

    local cid
    cid=$(docker run -d --rm "$IMAGE" sleep infinity) || { fail "容器启动失败"; return 0; }

    check() {
        local desc="$1"; shift
        if docker exec "$cid" "$@" &>/dev/null; then
            pass "$desc"
        else
            fail "$desc"
        fi
    }

    # 系统层能力
    check "sshd 二进制存在"        test -x /usr/sbin/sshd
    check "mise 在系统路径"        test -x /usr/local/bin/mise
    check "mise 可运行"            /usr/local/bin/mise --version
    check "shell 基线存在"         test -f /etc/skel/.zshrc
    check "OMZ 在系统层"           test -d /opt/oh-my-zsh
    check "个人层示例存在"         test -f /etc/skel/zshrc.local.example
    check "zsh 已安装"             test -x /usr/bin/zsh
    check "运行期脚本已装入镜像"   test -x /usr/local/sbin/doctor.sh
    check "GitHub CLI 可用"        gh --version
    check "环境 profile 固化"      test -f /etc/profile.d/env-build.sh
    check "登录 shell 的 shims PATH" bash -lc \
        'case ":$PATH:" in *":$HOME/.local/share/mise/shims:"*) exit 0;; *) exit 1;; esac'

    # 反向断言：镜像不提供全局版本基线（版本由项目 mise.toml 声明）
    if docker exec "$cid" test -f /etc/mise/config.toml &>/dev/null; then
        fail "镜像不应预置 /etc/mise/config.toml"
    else
        pass "无镜像级版本基线"
    fi

    # doctor.sh 必须能真实跑通（之前只断言文件存在，导致误报漏过 CI）
    # 用 ubuntu 用户跑：这才是用户真实看到的自检环境
    if docker exec -u ubuntu "$cid" /usr/local/sbin/doctor.sh &>/dev/null; then
        pass "doctor.sh 自检通过（exit 0）"
    else
        fail "doctor.sh 自检失败（exit 非 0）"
    fi

    # 反向断言：镜像不预装任何语言运行时（由项目 mise.toml 声明后安装）
    if docker exec "$cid" bash -c 'command -v node || command -v go || command -v uv' &>/dev/null; then
        fail "镜像不应预装语言运行时"
    else
        pass "未预装语言运行时"
    fi

    # 反向断言：Rust/Java 不预装（需要时项目 mise.toml 声明后 mise install）
    if docker exec "$cid" bash -c 'command -v cargo || command -v java' &>/dev/null; then
        fail "镜像不应预装 Rust/Java 工具链"
    else
        pass "未预装 Rust/Java 工具链"
    fi

    # 反向断言：Android 工具不进镜像（产物由 CI 构建，本地不需要 adb/SDK）
    if docker exec "$cid" bash -c 'command -v adb || [ -d /opt/android-sdk ]' &>/dev/null; then
        fail "镜像不应包含 Android 工具（adb / SDK）"
    else
        pass "未内置 Android 工具"
    fi

    # 真实 CMD：entrypoint 生成 host key，sshd 监听 22（镜像的核心承诺）
    local ssh_cid
    ssh_cid=$(docker run -d --rm "$IMAGE") || ssh_cid=""
    if [ -n "$ssh_cid" ]; then
        local attempt
        for attempt in 1 2 3 4 5; do
            docker exec "$ssh_cid" bash -c 'ss -tln | grep -q ":22 "' &>/dev/null && break
            sleep 1
        done
        if docker exec "$ssh_cid" bash -c 'ss -tln | grep -q ":22 "' &>/dev/null; then
            pass "默认 CMD 启动 sshd 并监听 22"
        else
            fail "sshd 未监听 22（容器可能已退出）"
            docker logs "$ssh_cid" 2>&1 | tail -5 || true
        fi
        check_ssh_cid() {
            local desc="$1"; shift
            if docker exec "$ssh_cid" "$@" &>/dev/null; then
                pass "$desc"
            else
                fail "$desc"
            fi
        }
        check_ssh_cid "运行期已生成 SSH host key" test -f /etc/ssh/ssh_host_ed25519_key
        check_ssh_cid "sshd 二进制存在" test -x /usr/sbin/sshd
        docker rm -f "$ssh_cid" &>/dev/null || true
    else
        fail "sshd 容器启动失败"
    fi

    # 挂载空目录：entrypoint 播种基线，并保证 ubuntu 可写
    local mount_dir mount_cid
    mount_dir=$(mktemp -d)
    chmod 0777 "$mount_dir"
    mount_cid=$(docker run -d --rm -v "$mount_dir:/home/ubuntu" "$IMAGE" sleep infinity) || mount_cid=""
    if [ -n "$mount_cid" ]; then
        sleep 1
        if docker exec "$mount_cid" test -f /home/ubuntu/.zshrc &>/dev/null; then
            pass "挂载空目录已播种 .zshrc"
        else
            fail "挂载空目录未播种 .zshrc"
        fi
        if docker exec "$mount_cid" bash -c '[ "$(stat -c %u /home/ubuntu/.zshrc)" = "1000" ]' &>/dev/null; then
            pass "播种文件属主为 uid 1000"
        else
            fail "播种文件属主不是 uid 1000"
        fi
        if docker exec "$mount_cid" runuser -u ubuntu -- test -w /home/ubuntu &>/dev/null; then
            pass "挂载目录对 ubuntu 可写"
        else
            fail "挂载目录对 ubuntu 不可写"
        fi
        docker rm -f "$mount_cid" &>/dev/null || true
    else
        fail "挂载测试容器启动失败"
    fi
    # 容器内 chown 过的文件属主可能是 1000，宿主 runner 未必能删；清理失败不影响断言
    rm -rf "$mount_dir" 2>/dev/null || true

    # 自定义用户：SSH_USER/SSH_PASSWORD + 挂载家目录
    local custom_dir custom_cid
    custom_dir=$(mktemp -d)
    chmod 0777 "$custom_dir"
    custom_cid=$(docker run -d --rm \
        -e SSH_USER=alice \
        -e SSH_PASSWORD=secret \
        -v "$custom_dir:/home/alice" \
        "$IMAGE" sleep infinity) || custom_cid=""
    if [ -n "$custom_cid" ]; then
        sleep 1
        if docker exec "$custom_cid" getent passwd alice &>/dev/null; then
            pass "SSH_USER 指定的用户已创建"
        else
            fail "SSH_USER 指定的用户未创建"
        fi
        if docker exec "$custom_cid" test -f /home/alice/.zshrc &>/dev/null; then
            pass "自定义用户家目录已播种 .zshrc"
        else
            fail "自定义用户家目录未播种 .zshrc"
        fi
        if docker exec "$custom_cid" bash -c \
            'h=$(getent shadow alice | cut -d: -f2); [ "${h:0:1}" = "\$" ]' &>/dev/null; then
            pass "SSH_PASSWORD 已写入 shadow"
        else
            fail "SSH_PASSWORD 未写入 shadow"
        fi
        if docker exec "$custom_cid" runuser -u alice -- test -w /home/alice &>/dev/null; then
            pass "自定义用户对挂载目录可写"
        else
            fail "自定义用户对挂载目录不可写"
        fi
        docker rm -f "$custom_cid" &>/dev/null || true
    else
        fail "自定义用户测试容器启动失败"
    fi
    rm -rf "$custom_dir" 2>/dev/null || true

    # 按需安装：项目 mise.toml → mise install → 重启容器后仍在（挂载 home 持久化）
    if [ "${SKIP_INSTALL_TEST:-0}" != "1" ]; then
        local proj_dir install_cid
        proj_dir=$(mktemp -d)
        chmod 0777 "$proj_dir"
        printf '[tools]\nnode = "24"\n' > "$proj_dir/mise.toml"

        install_cid=$(docker run -d --rm -v "$proj_dir:/home/ubuntu" "$IMAGE" sleep infinity) || install_cid=""
        if [ -n "$install_cid" ]; then
            if docker exec -u ubuntu -w /home/ubuntu \
                -e MISE_TRUSTED_CONFIG_PATHS=/home/ubuntu \
                "$install_cid" mise install &>/dev/null; then
                pass "项目 mise.toml 可按需安装运行时"
            else
                fail "项目 mise.toml 按需安装失败（网络？可 SKIP_INSTALL_TEST=1 跳过）"
            fi
            if docker exec -u ubuntu -w /home/ubuntu "$install_cid" bash -lc 'node --version' &>/dev/null; then
                pass "安装后 node 在登录 shell 可用"
            else
                fail "安装后 node 不可用"
            fi
            docker rm -f "$install_cid" &>/dev/null || true

            # 同一挂载、新容器：不重新安装也应可用（home 持久化）
            install_cid=$(docker run -d --rm -v "$proj_dir:/home/ubuntu" "$IMAGE" sleep infinity) || install_cid=""
            if [ -n "$install_cid" ] \
                && docker exec -u ubuntu -w /home/ubuntu "$install_cid" bash -lc 'node --version' &>/dev/null; then
                pass "重启容器后运行时仍在（home 持久化）"
            else
                fail "重启容器后运行时丢失"
            fi
            [ -n "$install_cid" ] && docker rm -f "$install_cid" &>/dev/null || true
        else
            fail "按需安装测试容器启动失败"
        fi
        rm -rf "$proj_dir" 2>/dev/null || true
    fi

    docker rm -f "$cid" &>/dev/null || true
}

# ---------- 主流程 ----------
static_checks

if [ "${SKIP_RUNTIME:-0}" != "1" ]; then
    runtime_checks
fi

echo
echo "结果：通过 $PASSED 项，失败 $FAILED 项"

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    {
        echo "## 断言结果"
        echo "- 通过：$PASSED"
        echo "- 失败：$FAILED"
    } >> "$GITHUB_STEP_SUMMARY"
fi

if [ "$FAILED" -gt 0 ]; then
    exit 1
fi
