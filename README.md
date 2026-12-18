# env-build

Ubuntu 24.04 amd64 基础开发镜像：系统工具、字体基础设施、mise、Oh My Zsh、Vim 默认配置和 SSH。

镜像名为 `dev-container`；CI 发布到 `ghcr.io/bookandmusic/dev-container`。`compose.yaml` 默认直接拉取远程镜像，不需要本地构建。

镜像不预装 Node.js、Python、Go、Java、Rust、Android SDK、Chrome、Docker CLI 或 AI CLI。语言运行时通过 mise 安装到持久化 Home；AI CLI 由用户自行选择安装。镜像只额外提供 `bubblewrap` 和 `socat`，作为容器内 AI CLI 嵌套沙箱的系统依赖。`fontconfig` 作为系统字体发现依赖保留在镜像，用户字体放在 `~/.local/share/fonts`。

## 结构

```text
Dockerfile                系统软件包、用户、镜像参数
components/mise/          mise 本体、配置、环境变量、Cargo 镜像
components/shell/         Oh My Zsh、zsh 插件、starship 与系统级 zsh 配置
components/vim/           amix/vimrc 与系统级 Vim 配置
components/ssh/           sshd 配置与启动入口
compose.yaml              拉取远程镜像的 Compose 模板
.agents/skills/           AI 部署 skill（不进入镜像）
.claude/ .codex/ .opencode/  skill 兼容发现符号链接
```

## 使用

`compose.yaml` 的三个持久化目录都使用 bind mount，且 `create_host_path: false`，必须先创建目录：

```bash
sudo install -d -o 1000 -g 1000 -m 0700 /srv/dev-container/home
sudo install -d -o 1000 -g 1000 -m 0755 /srv/dev-container/workspace
sudo install -d -o 0 -g 0 -m 0700 /srv/dev-container/ssh-host-keys
```

在仓库目录创建 `.env`（权限 `600`，不要提交）：

```dotenv
DEV_PASSWORD=change-me
DEV_CONTAINER_IMAGE=ghcr.io/bookandmusic/dev-container:latest
DEV_SSH_BIND=127.0.0.1
DEV_SSH_PORT=2222
DEV_T3_BIND=127.0.0.1
DEV_T3_PORT=3773
DEV_HOME_DIR=/srv/dev-container/home
DEV_WORKSPACE=/srv/dev-container/workspace
DEV_SSH_HOST_KEYS_DIR=/srv/dev-container/ssh-host-keys
```

国内网络如无法稳定直连 GHCR，改用加速镜像源：

```dotenv
DEV_CONTAINER_IMAGE=ghcr.dockerproxy.net/bookandmusic/dev-container:latest
```

启动与升级：

```bash
docker compose config
docker compose pull
docker compose up -d
docker compose ps
ssh -p 2222 ubuntu@127.0.0.1
```

默认只绑定 `127.0.0.1:2222` 和 `127.0.0.1:3773`。需要局域网访问时设置 `DEV_SSH_BIND` / `DEV_T3_BIND`（例如 `0.0.0.0` 或指定网卡 IP），并在宿主机防火墙上限制来源。升级远程镜像时先 `docker compose pull` 再 `docker compose up -d`；升级前保留旧镜像与数据目录，验证不通过可回退。

T3 Code 是可选运行期工具，不在镜像内。在容器内用 mise 从 GitHub release 安装 `github:pingdotgg/t3code`，通过 PM2 启动 `t3 serve --host 0.0.0.0 --port 3773` 并 `pm2 save`，容器入口脚本会在重启后恢复 PM2 进程；宿主机通过 `DEV_T3_BIND:DEV_T3_PORT` 映射访问。

`ubuntu` 固定为 `1000:1000`，加入 `sudo` 组并配置免密 sudo（`/etc/sudoers.d/90-ubuntu`），默认工作目录是 `/home/ubuntu`。`DEV_HOME_DIR` 挂载到 `/home/ubuntu`，`DEV_WORKSPACE` 挂载到 `/home/ubuntu/projects`，`DEV_SSH_HOST_KEYS_DIR` 挂载到 `/var/lib/ssh-host-keys`。Home 目录必须归 UID/GID `1000:1000` 所有且组和其他用户不可写，否则 sshd 会拒绝登录；工作区需要允许 UID `1000` 写入，容器不会修改已挂载工作区的属主或权限。

SELinux 为 `Enforcing` 的宿主机需要给这三个目录打 `container_file_t` 标签（持久化规则示例）：

```bash
sudo semanage fcontext -a -t container_file_t "/srv/dev-container(/.*)?"
sudo restorecon -Rv /srv/dev-container
```

`DEV_PASSWORD` 必须显式设置，每次启动和重建都会重新写入该密码。密码登录和公钥登录同时启用。公钥统一放在持久化 Home 的 `~/.ssh/authorized_keys`，不再使用额外的 secrets 挂载；重建容器不会丢失该文件。

如果 Home 中存在 `~/.pm2/dump.pm2`，且用户已自行安装 PM2，容器启动时会自动执行 `pm2 resurrect`。PM2 不进入镜像；`pm2 startup` 生成的宿主机 init 脚本不适用于容器。

## 沙箱与 AI CLI

`compose.yaml` 不启用 `privileged`，不挂载宿主机的 `/var/run/docker.sock` 或用户 Home；为容器内嵌套沙箱和可选网络工具保留：

- `seccomp=unconfined`
- `apparmor=unconfined`
- `cap_add: [NET_ADMIN, NET_RAW]`
- `/dev/net/tun` 设备

宿主机启用 AppArmor 时，默认的 `docker-default` profile 会阻止 `bubblewrap` 挂载，因此 `security_opt` 同时设置 `apparmor=unconfined`。

宿主机需要允许非特权用户命名空间（旧内核或默认值过小时）：

```bash
echo 'user.max_user_namespaces = 15000' | sudo tee /etc/sysctl.d/99-dev-container.conf
sudo sysctl --system
```

Node、Codex CLI、Claude Code 等按需在容器内的持久化 Home 安装，不进入镜像。例如：

```bash
mise use -g node@lts
npm config set prefix "$HOME/.local"
npm install -g @openai/codex @anthropic-ai/claude-code
grep -q '\.local/bin' "$HOME/.zshrc.local" 2>/dev/null || \
  echo 'export PATH="$HOME/.local/bin:$PATH"' >> "$HOME/.zshrc.local"
```

Claude Code 的 Bash 沙箱需要 `bubblewrap` 和 `socat`。在旧内核（例如 CentOS 7 / 3.10）或容器内无法挂载全新 `/proc` 时，在 `~/.claude/settings.json` 启用兼容选项：

```json
{
  "sandbox": {
    "enabled": true,
    "enableWeakerNestedSandbox": true
  }
}
```

该选项会复用容器现有 `/proc`，降低内层隔离；仅在内核无法挂载新 `/proc` 时使用。不需要也不应通过添加 `SYS_ADMIN` 或 `privileged` 解决。

## AI Skill

仓库提供 `.agents/skills/build-dev-container/SKILL.md`，指导 AI 探测宿主机、选择镜像源、生成 `.env`、准备持久化目录、处理 SELinux / 旧内核 / 端口冲突、启动并验证、升级与回滚。`.claude/skills`、`.codex/skills`、`.opencode/skills` 下保留相对符号链接，便于不同 Agent 从仓库自动发现。

skill 只随仓库维护，不写入镜像；其中不包含目标机 IP、密码或个人路径。

## Shell 与 Vim 默认配置

zsh 默认配置安装在 `/etc/zsh/env-build.zshrc`，由 `/etc/zsh/zshrc` 加载；Oh My Zsh 和第三方插件安装在 `/opt/oh-my-zsh`，starship 配置在 `/etc/starship/starship.toml`。因此即使挂载一个已有内容的 Home，默认插件和功能也不会丢失。

Home 默认不生成 `.zshrc`。个人配置写入 `~/.zshrc.local`，它会在系统默认配置之后加载。系统默认配置与用户个人层分离，容器启动不向 Home 写 shell 入口文件。

Ubuntu 自带的 `zsh/newuser` 新用户向导已在镜像中禁用；首次 SSH 登录不会要求创建 `.zshrc`。

Vim 使用 `/opt/vim_runtime` 中的 amix/vimrc，由 `/etc/vim/vimrc.local` 全局加载。个人配置写入 `~/.vimrc.local`；无需在 Home 中放置 `.vim` 或 `.vim_runtime`。

## 字体

镜像提供 `fontconfig` 和 `fc-cache`，不预装字体文件。用户字体放入 `~/.local/share/fonts`，新增或替换字体后执行 `fc-cache -f` 刷新缓存。

## mise

```bash
mise --version
mise use -g node@lts
mise use -g python@3
mise use -g go@latest
mise ls
```

`/etc/mise/config.toml` 是镜像默认配置，`~/.config/mise/config.toml` 保存用户工具清单，项目目录的 `mise.toml` 覆盖版本。Node、Python、Go、Java、Rust、Android cmdline-tools 都通过 mise 按需安装。

## 镜像源

本地手工构建（仅维护者调试用，非常规部署路径）默认使用清华 Ubuntu APT、fastgit 的 mise/starship/amix 发布包、Gitee 的 Oh My Zsh 和 fastgit 的 zsh 插件。运行时下载和语言包仓库默认使用 npmmirror、清华 PyPI、goproxy.cn、rsproxy 和腾讯 AndroidSDK 镜像。

GitHub Actions 通过构建参数切回 Ubuntu、GitHub、Oh My Zsh 和 zsh 插件的官方源。Compose 的 `environment` 可以覆盖镜像内的默认镜像变量。
