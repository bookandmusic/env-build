---
name: build-dev-container
description: Deploy or upgrade a development container from the published env-build image (ghcr.io/bookandmusic/dev-container:latest) without rebuilding it. Use when asked to create, start, migrate, troubleshoot, or verify a dev container based on this repository, including persistent bind mounts, GHCR mirror selection, SELinux, old-kernel user namespaces, sandbox runtime settings, and rollback.
---

# Build a dev container from the published image

本 skill 指导 AI 在通用 Linux 宿主机上，用仓库的 `compose.yaml` **直接拉取已发布镜像**，快速创建可持久化的开发容器。不要用临时派生 Dockerfile 或本地二次构建作为常规路径。

## 边界

- 镜像由 GitHub Actions 发布到 `ghcr.io/bookandmusic/dev-container:latest`；`compose.yaml` 默认只 `pull`，没有 `build`。
- 镜像只提供 Ubuntu 基础系统、字体基础设施、编译链、SSH、mise、Oh My Zsh、starship、amix/vimrc，以及 `bubblewrap`、`socat` 两个嵌套沙箱系统依赖。
- 不把 Node、Python、Go、Rust、Codex CLI、Claude Code 等运行时或 AI CLI 打进镜像。它们在容器启动后安装到持久化的 `/home/ubuntu`，登录凭据也随 Home 持久化。
- 不在 skill、`compose.yaml` 或文档中写死目标机 IP、密码、个人路径。部署差异放在目标机的 `.env` 或本机 `compose.override.yaml`，且不要提交。
- 不启用 `privileged`，不挂载宿主机 `/var/run/docker.sock`，不挂载宿主机用户 Home。默认只把 SSH 绑定在 `127.0.0.1`。

## 1. 读取仓库配置

先读仓库中的 `compose.yaml`、`README.md` 和 `.env`（若存在）。`compose.yaml` 使用这些变量：

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `DEV_CONTAINER_IMAGE` | `ghcr.io/bookandmusic/dev-container:latest` | 远程镜像；国内网络可覆盖为镜像加速地址 |
| `DEV_PASSWORD` | 必填，无默认值 | `ubuntu` 用户密码，每次启动都会重置 |
| `DEV_SSH_BIND` | `127.0.0.1` | SSH 绑定地址；仅在防火墙限制下才改为 `0.0.0.0` 或指定网卡 IP |
| `DEV_SSH_PORT` | `2222` | 宿主机 SSH 端口 |
| `DEV_T3_BIND` | `127.0.0.1` | T3 Code Web 端口宿主机绑定地址；容器内 `t3 serve` 需要监听 `0.0.0.0:3773` |
| `DEV_T3_PORT` | `3773` | 宿主机 T3 Code Web 端口，映射到容器 `3773` |
| `DEV_HOME_DIR` | `./data/home` | 宿主机持久化 Home 目录，挂载到 `/home/ubuntu` |
| `DEV_WORKSPACE` | `./workspace` | 宿主机工作区目录，挂载到 `/home/ubuntu/projects` |
| `DEV_SSH_HOST_KEYS_DIR` | `./data/ssh-host-keys` | 持久化 SSH Host Key 目录，挂载到 `/var/lib/ssh-host-keys` |
| `TZ` / `DEV_LANG` / `DEV_LC_ALL` | `Asia/Shanghai` / `zh_CN.UTF-8` | 时区与 locale |

三个 bind mount 都使用 `create_host_path: false`，目录必须先由宿主机创建；不会自动创建，也不会在运行期修改宿主机工作区属主。

## 2. 探测宿主机

按需执行并记录结果，不要盲目改系统配置：

```bash
uname -m                                  # 必须是 x86_64
uname -r                                  # 记录内核版本
docker version
docker compose version
sysctl -n user.max_user_namespaces 2>/dev/null || true
cat /proc/sys/kernel/unprivileged_userns_clone 2>/dev/null || true
getenforce 2>/dev/null || true
sestatus 2>/dev/null | head -20 || true
cat /sys/module/apparmor/parameters/enabled 2>/dev/null || true
test -c /dev/net/tun && echo tun-ok || echo tun-missing
ss -lntp | grep -E ':(2222)\b' || true
docker info --format 'root={{.DockerRootDir}} driver={{.Driver}}'
docker network inspect bridge --format '{{json .IPAM.Config}}' 2>/dev/null || true
ip route
df -h "$PWD"
test -r /dev/kmsg >/dev/null 2>&1 || true
```

检查并决定：

- **非 amd64**：镜像只构建 `linux/amd64`，停止并告知用户。
- **用户命名空间**：`user.max_user_namespaces` 为 `0` 或过小时，嵌套沙箱（`bubblewrap`）会失败。需要时提高到至少 `15000`（已更大则不要降低），并持久化。旧内核对 `unprivileged_userns_clone` 也需为 `1`。
- **SELinux**：`Enforcing` 时 bind mount 目录必须有 `container_file_t` 标签，否则容器内会 `Permission denied`。
- **AppArmor**：宿主机启用 AppArmor（`/sys/module/apparmor/parameters/enabled` 为 `Y`）时，`docker-default` profile 会拒绝 `bwrap` 的挂载，表现为 `bwrap: Failed to make / slave: Permission denied`。模板已包含 `apparmor=unconfined`；使用本地 override 或 `.env` 时需保留该项，不要改用 `privileged` 或 `SYS_ADMIN`。
- **端口**：`DEV_SSH_PORT` 冲突时换端口，不要停止宿主机已有服务。
- **`/dev/net/tun`**：缺失时先尝试 `modprobe tun`；仍无法提供时说明该设备不是本部署必需品，可去掉本地 override 中的 `devices`（仓库模板保留它用于可选网络工具）。
- **Docker 网段**：检查宿主机路由与已有 Docker bridge；若 Docker 默认网段与业务网冲突，先和用户确认再调整 daemon 配置，不要擅自重启生产 Docker。
- **旧内核**：例如 CentOS 7 / 3.10 内核，容器内 `bubblewrap` 通常无法挂载全新 `/proc`。不要通过添加 `SYS_ADMIN` 或 `privileged` 解决；按“验证与兼容”一节启用 Claude 的弱嵌套沙箱选项。

## 3. 准备镜像源

默认先验证直连：

```bash
docker manifest inspect ghcr.io/bookandmusic/dev-container:latest >/dev/null && echo ghcr-direct-ok
```

若超时、TLS 失败或很慢，改用已验证的国内加速地址并把 `DEV_CONTAINER_IMAGE` 写入目标机 `.env`：

```dotenv
DEV_CONTAINER_IMAGE=ghcr.dockerproxy.net/bookandmusic/dev-container:latest
```

写入前先用 `docker manifest inspect` 或 `docker pull` 验证该镜像源可访问。不要长期依赖来路不明的代理；镜像发布后应确认 `latest` 的发布时间或 digest 是新的。

## 4. 准备目录与系统配置

选择实际磁盘上的持久化路径（不要放在会随容器或临时目录清理的位置），并让用户确认。全新部署示例：

```bash
export DEV_HOME_DIR=/srv/dev-container/home
export DEV_WORKSPACE=/srv/dev-container/workspace
export DEV_SSH_HOST_KEYS_DIR=/srv/dev-container/ssh-host-keys

sudo install -d -o 1000 -g 1000 -m 0700 "$DEV_HOME_DIR"
sudo install -d -o 1000 -g 1000 -m 0755 "$DEV_WORKSPACE"
sudo install -d -o 0 -g 0 -m 0700 "$DEV_SSH_HOST_KEYS_DIR"
```

规则：

- `/home/ubuntu` 必须归 UID/GID `1000:1000` 所有，且组和其他用户不可写（`700` 或 `755` 都满足；不要 `777`）。
- 工作区必须允许 UID `1000` 写入；已有项目需要保留原内容和属主时，不要递归 `chown` 整个目录，只确认顶层和需要写入的路径权限。
- SSH host key 目录在容器启动时会被设为 `root:root 0700`；宿主机侧允许 root 写入即可。
- 迁移已有部署时，先备份当前 `compose.yaml`、`.env` 和目录，不要清空 Home / Workspace / SSH host key。

SELinux 为 `Enforcing` 时给三个目录打标签（对已有目录也执行）：

```bash
# 推荐持久化规则；没有 semanage 时退回 chcon（重新打标签后可能需要重做）
sudo semanage fcontext -a -t container_file_t "/srv/dev-container(/.*)?"
sudo restorecon -Rv /srv/dev-container
# 或立即生效：
sudo chcon -Rt container_file_t /srv/dev-container
```

用户命名空间不足时：

```bash
echo 'user.max_user_namespaces = 15000' | sudo tee /etc/sysctl.d/99-dev-container.conf
sudo sysctl --system
# 旧内核若需要：
sudo sysctl -w kernel.unprivileged_userns_clone=1
```

## 5. 生成 `.env` 并启动

在仓库目录（与 `compose.yaml` 同级）创建 `.env`，权限设为 `600`。密码用随机值，不回显到日志之外的地方，不提交到 Git：

```bash
umask 077
PW="$(openssl rand -hex 16 2>/dev/null || head -c 24 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 24)"
cat > .env <<EOF
DEV_PASSWORD=$PW
DEV_CONTAINER_IMAGE=ghcr.io/bookandmusic/dev-container:latest
DEV_SSH_BIND=127.0.0.1
DEV_SSH_PORT=2222
DEV_HOME_DIR=$DEV_HOME_DIR
DEV_WORKSPACE=$DEV_WORKSPACE
DEV_SSH_HOST_KEYS_DIR=$DEV_SSH_HOST_KEYS_DIR
EOF
chmod 600 .env
```

按宿主机检查结果调整 `DEV_CONTAINER_IMAGE`（镜像加速）、`DEV_SSH_BIND`、`DEV_SSH_PORT` 和三个目录变量。然后：

```bash
docker compose config >/dev/null
docker compose pull
docker compose up -d
docker compose ps
docker compose logs --tail=50 dev
```

等 `docker compose ps` 显示 `healthy`（镜像自带 30 秒间隔健康检查），再告诉用户 SSH 地址和密码获取位置（默认 `ssh -p 2222 ubuntu@127.0.0.1`）。不要把密码写进提交、文档或 skill。

## 6. 验证与兼容

容器健康后逐项验证：

```bash
CID="$(docker compose ps -q dev)"
docker inspect --format '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{end}}' "$CID"
docker inspect --format 'Privileged={{.HostConfig.Privileged}} CapAdd={{.HostConfig.CapAdd}} SecOpt={{.HostConfig.SecurityOpt}}' "$CID"
```

预期：`running healthy`、`Privileged=false`、`CapAdd=[NET_ADMIN NET_RAW]`、`SecOpt=[seccomp=unconfined apparmor=unconfined]`；未挂载 `docker.sock`。

通过 SSH 登录后验证工具和嵌套沙箱（`bubblewrap`、`socat` 应存在，`sudo` 应免密）：

```bash
command -v bwrap socat
sudo -n true && echo sudo-nopasswd-ok
bwrap --new-session --die-with-parent --unshare-user --unshare-pid --unshare-ipc --unshare-net \
  --ro-bind / / --ro-bind-try /proc /proc --dev /dev true && echo bwrap-ok
```

如果 Claude Code 已安装，配置文件位于持久化 Home 的 `~/.claude/settings.json`。旧内核或 `bwrap --proc /proc` 报 `Can't mount proc on /newroot/proc: Operation not permitted` 时，加入兼容项（现代内核且可挂载新 `/proc` 时不需要）：

```json
{
  "sandbox": {
    "enabled": true,
    "enableWeakerNestedSandbox": true
  }
}
```

这个选项会降低内层沙箱隔离（复用容器现有 `/proc`），只在容器宿主机需要时启用，并在交付说明中注明原因。不要用 `--disable-userns`、`SYS_ADMIN` 或 `privileged` 绕过旧内核问题。

验证持久化：

1. 在 Home 和工作区各创建标记文件，记录 `ssh-host-keys` 目录中 host key 的 `sha256sum`。
2. 执行 `docker compose restart`，再执行 `docker compose down && docker compose up -d`。
3. 等待 healthy，确认标记文件仍在、host key 校验和不变、SSH 仍可登录。
4. 删除测试标记文件和测试写出的只读测试文件。

如已安装 Codex CLI，可额外验证沙箱拒绝向工作区写入：

```bash
codex sandbox -- sh -c 'touch "$HOME/projects/.sandbox-test" && echo BAD || echo sandbox-readonly-ok'
```

## 7. 按需在容器内安装 AI CLI（不进入镜像）

这些工具和登录凭据都放在持久化 Home，容器重建后保留。示例：

```bash
mise use -g node@lts
npm config set prefix "$HOME/.local"
npm install -g @openai/codex @anthropic-ai/claude-code
grep -q '\.local/bin' "$HOME/.zshrc.local" 2>/dev/null || \
  echo 'export PATH="$HOME/.local/bin:$PATH"' >> "$HOME/.zshrc.local"
```

重新登录 shell 后执行 `codex login --device-auth` 或 `claude` 完成登录。凭据留在 `$HOME`，不要复制到宿主机或提交到仓库。若目标机没有 NPX/npm 镜像配置，镜像内已设置 `NPM_CONFIG_REGISTRY=https://registry.npmmirror.com`。

## 8. 升级、切换与回滚

升级前先记录当前镜像 digest 和配置，不要删除旧镜像或数据目录：

```bash
docker compose ps -q dev | xargs -r docker inspect --format '{{.Image}}' | xargs -r docker image tag old-dev-container:backup
cp -a compose.yaml .env /path/to/backup/
```

然后 `docker compose pull && docker compose up -d`，用第 6 节重新验收。若新镜像不健康、SSH 不可用或沙箱异常：

1. 用备份的旧 `compose.yaml` / `.env`（把 `DEV_CONTAINER_IMAGE` 指回备份的旧镜像 tag 或 digest）恢复。
2. `docker compose up -d` 重建旧容器。
3. 验证旧容器恢复健康后，再清理新镜像或临时容器；永不删除 `DEV_HOME_DIR`、`DEV_WORKSPACE`、`DEV_SSH_HOST_KEYS_DIR`。

对生产部署做破坏性较大的变更时，先使用独立测试项目名、备用端口和测试数据目录验证新镜像，通过后再切换当前项目。

## 常见故障定位

| 现象 | 处理 |
| --- | --- |
| `DEV_PASSWORD` 未设置 | 在 `.env` 或环境变量显式提供，不写默认值 |
| `bind source path does not exist` | 按第 4 节创建三个目录，或修正 `.env` 路径 |
| `Permission denied` 打开挂载目录 | 检查 SELinux 标签 `container_file_t`；检查 Home 所有者是否 UID 1000、Home 是否组/其他可写 |
| `bwrap` 创建 user namespace 失败 | 提高宿主机 `user.max_user_namespaces`，确认 Docker 使用 `seccomp=unconfined`，不要加 `privileged` |
| `bwrap: Failed to make / slave: Permission denied` | 宿主机 AppArmor 的 `docker-default` profile 拒绝挂载；确认 compose 的 `security_opt` 含 `apparmor=unconfined`，不要用 `privileged` |
| `Can't mount proc on /newroot/proc` | 旧内核限制；使用 `--ro-bind-try /proc /proc` 验证，并给 Claude 设 `enableWeakerNestedSandbox` |
| `cannot open /proc/sys/user/max_user_namespaces: Read-only file system` | 通常是旧版 `bubblewrap` 的 `--disable-userns` 触发；不要使用该参数，更新镜像内 `bubblewrap` |
| `port is already allocated` | 修改 `DEV_SSH_PORT` 后 `docker compose up -d` |
| 拉取 GHCR 超时/TLS 错误 | 用 `docker manifest inspect` 验证后切换 `ghcr.dockerproxy.net/...` 镜像源 |
| SSH 能连但提示 host key 变化 | 检查 `DEV_SSH_HOST_KEYS_DIR` 是否指向了旧目录、是否被误删；不要删除宿主机该目录 |

## 维护提醒

修改 `compose.yaml` 的环境变量名或挂载路径时，同步更新本 skill 与 `README.md`；镜像系统依赖只在 `Dockerfile` 维护，不把语言运行时或 AI CLI 加回镜像。
