#!/usr/bin/env bash
set -euo pipefail
set -E
# ============================================================
# 镜像验证：静态检查 + 运行时断言。
# 任一断言失败即返回非 0，CI 中同时写成 annotation 与 step summary。
# ============================================================

# CI 中任何未捕获的中断也写成注解，否则只能看到 "exit code 1"
# shellcheck disable=SC2154  # rc 由 trap 内的 $? 赋值，静态分析追不到
trap 'rc=$?; if [ "${GITHUB_ACTIONS:-}" = "true" ]; then echo "::error title=测试脚本中断::line $LINENO exit $rc"; if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then echo "- ✗ 脚本中断：line $LINENO exit $rc" >> "$GITHUB_STEP_SUMMARY"; fi; fi' ERR

IMAGE="${1:-env-build:test}"
FAILED=0
PASSED=0

pass() { echo "  ✓ $*"; PASSED=$((PASSED + 1)); }
fail() {
    echo "  ✗ $*" >&2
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
    for f in scripts/*.sh test/*.sh; do
        [ -f "$f" ] || continue
        if bash -n "$f" 2>/dev/null; then
            pass "语法：$f"
        else
            fail "语法：$f"
        fi
    done

    # shell 静态分析：抓语法正确但行为会出错的写法
    if command -v shellcheck >/dev/null 2>&1; then
        if shellcheck --severity=warning scripts/*.sh test/*.sh; then
            pass "shellcheck 静态分析通过"
        else
            fail "shellcheck 发现问题（见上方输出）"
        fi
    else
        echo "  ! 未安装 shellcheck，跳过静态分析"
    fi

    # 凭据扫描：命中 `user:pass@host` 即失败
    if grep -rqE "://[^/\"' ]+:[^/\"'@]+@[0-9]" scripts/ config/ test/ 2>/dev/null; then
        fail "发现硬编码凭据"
    else
        pass "无硬编码凭据"
    fi

    # 构建期资源必须存在（缺失会导致构建静默降级）
    for f in config/apt-packages.txt config/sshd_config \
             config/zshrc config/vimrc config/zshrc.local.example; do
        if [ -f "$f" ]; then
            pass "资源存在：$f"
        else
            fail "资源缺失：$f"
        fi
    done

    # 运行期脚本（会被 COPY 进镜像）
    for f in scripts/entrypoint.sh scripts/doctor.sh scripts/ai-tools.sh; do
        if [ -f "$f" ]; then
            pass "运行期脚本存在：$f"
        else
            fail "运行期脚本缺失：$f"
        fi
    done

    # 脚本必须可执行（CI 中按 ./xxx 调用）
    for f in scripts/build.sh scripts/entrypoint.sh \
             scripts/doctor.sh scripts/ai-tools.sh \
             test/build-and-test.sh; do
        if [ -x "$f" ]; then
            pass "可执行：$f"
        else
            fail "缺少可执行位：$f"
        fi
    done

    # 版本号只能出现在 Dockerfile 的 ARG 段，不允许散落在脚本里
    if grep -nE 'NODE_VERSION=|GO_VERSION=|PYTHON_VERSION=|JDK_VERSION=' scripts/build.sh 2>/dev/null \
        | grep -vqE '\$\{?[A-Z_]+'; then
        fail "build.sh 里出现了写死的版本号（应只从环境变量读取）"
    else
        pass "build.sh 不写死版本号"
    fi

    # 旧架构的痕迹必须清干净
    if grep -rqE 'mise' scripts/ config/ 2>/dev/null; then
        fail "scripts/ 或 config/ 里仍残留 mise 相关代码"
    else
        pass "无 mise 残留"
    fi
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

    # ---------- 语言运行时 ----------
    check "node 可运行"      node --version
    check "npm 可运行"       npm --version
    check "go 可运行"        go version
    check "java 可运行"      java -version
    check "javac 可运行"     javac -version
    check "pnpm 可运行"      pnpm --version
    check "uv 可运行"        uv --version
    check "python3 可运行"   python3 -V
    check "pip 可运行"       python3 -m pip --version
    check "venv 可用"        python3 -m venv --help

    check "GOROOT 目录存在"  test -d /usr/local/go
    check "JDK 软链存在"     test -d /usr/local/jdk
    check "JDK 软链指向版本目录" bash -c 'readlink -f /usr/local/jdk | grep -q "^/usr/local/jdk-"'

    # ---------- Docker 客户端（只装客户端，daemon 在宿主机）----------
    check "docker CLI 可运行"        docker --version
    check "docker compose 插件可用"  docker compose version
    check "docker buildx 插件可用"   docker buildx version

    # ---------- Android SDK ----------
    check "ANDROID_HOME 已注入"       bash -c '[ -n "$ANDROID_HOME" ] && [ -d "$ANDROID_HOME" ]'
    check "JAVA_HOME 已注入"          bash -c '[ -n "$JAVA_HOME" ] && [ -d "$JAVA_HOME" ]'
    check "android CLI 可运行"        android --version
    check "android sdk 子命令可用"    android sdk list
    check "adb 可运行"                adb version
    check "SDK licenses 已接受"       bash -c '[ -d "$ANDROID_HOME/licenses" ] && [ -n "$(ls -A "$ANDROID_HOME/licenses")" ]'
    check "SDK platform-tools"        test -d /usr/local/android-sdk/platform-tools
    check "SDK cmdline-tools/latest"  test -d /usr/local/android-sdk/cmdline-tools/latest

    local api
    for api in android-36 android-37.0; do
        check "SDK platform $api" test -d "/usr/local/android-sdk/platforms/$api"
    done
    check "SDK build-tools 36"  test -d /usr/local/android-sdk/build-tools/36.0.0

    # /etc/environment：SSH 会话（走 PAM）拿变量的唯一来源
    check "/etc/environment 含 ANDROID_HOME" bash -c 'grep -q "^ANDROID_HOME=/" /etc/environment'
    check "/etc/environment 含 JAVA_HOME"    bash -c 'grep -q "^JAVA_HOME=/" /etc/environment'
    check "/etc/environment 含 NPM_CONFIG_PREFIX" bash -c 'grep -q "^NPM_CONFIG_PREFIX=" /etc/environment'

    # ---------- 命令行工具 ----------
    check "gh 可运行"        gh --version
    check "fzf 可运行"       fzf --version
    check "bat 命令名已补"   bat --version
    check "fd 命令名已补"    fd --version
    check "ripgrep 可运行"   rg --version
    check "lsof 可运行"      lsof -v
    # nc 是 alternatives 链接，用测试可执行位而非 --version（netcat-openbsd 无版本参数）
    check "nc 已安装"        bash -c 'command -v nc >/dev/null'
    check "7z 可运行"        7z i
    check "zstd 可运行"      zstd --version
    check "sqlite3 可运行"   sqlite3 --version
    check "ncdu 可运行"      ncdu --version
    check "man 可运行"       man --version
    check "shellcheck 可运行" shellcheck --version

    # ---------- shell 与脚本 ----------
    check "zsh 已安装"             test -x /usr/bin/zsh
    check "shell 基线存在"         test -f /etc/skel/.zshrc
    check "个人层示例存在"         test -f /etc/skel/zshrc.local.example
    check "OMZ 在系统层"           test -d /opt/oh-my-zsh
    check "运行期脚本已装入镜像"   test -x /usr/local/sbin/doctor.sh
    check "ai-tools.sh 已装入"     test -x /usr/local/sbin/ai-tools.sh
    check "sshd 二进制存在"        test -x /usr/sbin/sshd

    # 反向断言：构建工具与编译链不进镜像
    if docker exec "$cid" bash -c 'command -v gradle || command -v g++ || command -v cc' &>/dev/null; then
        fail "镜像不应包含 Gradle 或 C/C++ 编译链"
    else
        pass "无 Gradle / 无编译链"
    fi

    # 反向断言：旧架构（mise）与 Rust 工具链一律不进镜像
    if docker exec "$cid" bash -c 'command -v mise || command -v cargo || command -v rustc' &>/dev/null; then
        fail "镜像不应包含 mise 或 Rust 工具链"
    else
        pass "无 mise / 无 Rust"
    fi

    # 反向断言：只装 Docker 客户端，daemon 留在宿主机
    if docker exec "$cid" bash -c 'command -v dockerd || command -v containerd' &>/dev/null; then
        fail "镜像不应包含 Docker daemon（只要客户端）"
    else
        pass "无 Docker daemon（仅客户端）"
    fi

    # 反向断言：AI CLI 不入镜像（它们由 ai-tools.sh 在运行期拉最新）
    if docker exec "$cid" bash -c 'command -v claude || command -v codex || command -v opencode' &>/dev/null; then
        fail "镜像不应预装 AI CLI"
    else
        pass "未预装 AI CLI"
    fi

    # doctor.sh 必须能真实跑通（以 ubuntu 身份，这才是用户看到的环境）
    if docker exec -u ubuntu "$cid" /usr/local/sbin/doctor.sh &>/dev/null; then
        pass "doctor.sh 自检通过（exit 0）"
    else
        fail "doctor.sh 自检失败（exit 非 0）"
        docker exec -u ubuntu "$cid" /usr/local/sbin/doctor.sh 2>&1 | tail -10 || true
    fi

    docker rm -f "$cid" &>/dev/null || true

    # ---------- 默认 CMD：entrypoint + sshd ----------
    local ssh_cid
    ssh_cid=$(docker run -d --rm "$IMAGE") || ssh_cid=""
    if [ -n "$ssh_cid" ]; then
        for _ in 1 2 3 4 5; do
            docker exec "$ssh_cid" bash -c 'ss -tln | grep -q ":22 "' &>/dev/null && break
            sleep 1
        done
        if docker exec "$ssh_cid" bash -c 'ss -tln | grep -q ":22 "' &>/dev/null; then
            pass "默认 CMD 启动 sshd 并监听 22"
        else
            fail "sshd 未监听 22（容器可能已退出）"
            docker logs "$ssh_cid" 2>&1 | tail -5 || true
        fi
        if docker exec "$ssh_cid" test -f /etc/ssh/ssh_host_ed25519_key &>/dev/null; then
            pass "运行期已生成 SSH host key"
        else
            fail "未生成 SSH host key"
        fi
        docker rm -f "$ssh_cid" &>/dev/null || true
    else
        fail "sshd 容器启动失败"
    fi

    # ---------- 挂载空目录：播种与可写 ----------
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
        # entrypoint 把 ubuntu 的 UID 对齐到挂载目录属主，所以播种文件的属主
        # 应当等于宿主机上该目录的 uid——GitHub runner 的 uid 未必是 1000
        host_uid="$(stat -c '%u' "$mount_dir")"
        if docker exec "$mount_cid" bash -c \
            '[ "$(stat -c %u /home/ubuntu/.zshrc)" = "'"${host_uid}"'" ]' &>/dev/null; then
            pass "播种文件属主与挂载目录属主一致（uid=${host_uid}）"
        else
            fail "播种文件属主与挂载目录属主不一致（期望 uid=${host_uid}）"
        fi
        if docker exec "$mount_cid" runuser -u ubuntu -- test -w /home/ubuntu &>/dev/null; then
            pass "挂载目录对 ubuntu 可写"
        else
            fail "挂载目录对 ubuntu 不可写"
        fi
        # 运行时目录：npm 全局包与 go install 的落点
        if docker exec "$mount_cid" test -d /home/ubuntu/.local/bin &>/dev/null; then
            pass "已创建 ~/.local/bin"
        else
            fail "未创建 ~/.local/bin"
        fi
        docker rm -f "$mount_cid" &>/dev/null || true
    else
        fail "挂载测试容器启动失败"
    fi
    # 容器内 chown 过的文件宿主机未必能删；清理失败不影响断言
    rm -rf "$mount_dir" 2>/dev/null || true

    # ---------- 挂载目录属主非 1000：UID 对齐 ----------
    local align_dir align_cid
    align_dir=$(mktemp -d)
    chmod 0777 "$align_dir"
    if [ "$(id -u)" = "0" ]; then
        chown 1234:1234 "$align_dir"
    else
        # 非 root 无法改属主，用 sudo 时才是真实场景；否则跳过
        if command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
            sudo chown 1234:1234 "$align_dir"
        fi
    fi

    if [ "$(stat -c '%u' "$align_dir")" = "1234" ]; then
        align_cid=$(docker run -d --rm -v "$align_dir:/home/ubuntu" "$IMAGE" sleep infinity) || align_cid=""
        if [ -n "$align_cid" ]; then
            sleep 1
            if docker exec "$align_cid" bash -c '[ "$(id -u ubuntu)" = "1234" ]' &>/dev/null; then
                pass "挂载目录属主非 1000 时自动对齐 UID"
            else
                fail "UID 未对齐（挂载属主 1234）"
            fi
            docker rm -f "$align_cid" &>/dev/null || true
        else
            fail "UID 对齐测试容器启动失败"
        fi
    else
        pass "跳过 UID 对齐断言（当前身份无法改变挂载目录属主）"
    fi
    rm -rf "$align_dir" 2>/dev/null || true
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
