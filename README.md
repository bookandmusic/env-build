# env-build

Ubuntu 24.04 amd64 基础开发镜像：系统工具、字体基础设施、mise、Oh My Zsh、Vim 默认配置和 SSH。

镜像名为 `dev-container`；本地构建产物是 `dev-container:latest`，CI 发布到 `ghcr.io/<owner>/dev-container`。

镜像不预装 Node.js、Python、Go、Java、Rust、Android SDK、Chrome、Docker CLI 或 AI CLI。语言运行时通过 mise 安装到持久化 Home；AI CLI 由用户自行选择安装。`fontconfig` 作为系统字体发现依赖保留在镜像，用户字体放在 `~/.local/share/fonts`。

## 结构

```text
Dockerfile                系统软件包、用户、镜像参数
components/mise/          mise 本体、配置、环境变量、Cargo 镜像
components/shell/         Oh My Zsh、zsh 插件、starship 与系统级 zsh 配置
components/vim/           amix/vimrc 与系统级 Vim 配置
components/ssh/           sshd 配置与启动入口
compose.yaml              Home、Workspace、Host Key 挂载与运行期密码
```

## 使用

```bash
mkdir -p workspace
DEV_PASSWORD='change-me' docker compose up -d --build
ssh -p 2222 ubuntu@127.0.0.1
```

默认只绑定 `127.0.0.1:2222`。需要局域网访问时设置 `DEV_SSH_BIND=0.0.0.0`，并限制宿主机防火墙。`ubuntu` 固定为 `1000:1000`，加入 `sudo` 组，默认工作目录是 `/home/ubuntu`，Home 使用持久化 Volume。项目目录通过 `DEV_WORKSPACE` 指定，默认 `./workspace`，挂载到 `/home/ubuntu/projects`；镜像内默认 `/home/ubuntu/projects` 归 `ubuntu` 所有，但挂载后以宿主机目录为准。该目录必须预先存在，Compose 不会创建它，也不会修改宿主机目录的属主或权限。宿主机需要允许 UID 1000 写入。

`DEV_PASSWORD` 必须显式设置，每次启动和重建都会重新写入该密码。密码登录和公钥登录同时启用。公钥统一放在持久化 Home 的 `~/.ssh/authorized_keys`，不再使用额外的 secrets 挂载；重建容器不会丢失该文件。

如果 Home 中存在 `~/.pm2/dump.pm2`，且用户已自行安装 PM2，容器启动时会自动执行 `pm2 resurrect`。PM2 不进入镜像；`pm2 startup` 生成的宿主机 init 脚本不适用于容器。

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

本地构建默认使用清华 Ubuntu APT、fastgit 的 mise/starship/amix 发布包、Gitee 的 Oh My Zsh 和 fastgit 的 zsh 插件。运行时下载和语言包仓库默认使用 npmmirror、清华 PyPI、goproxy.cn、rsproxy 和腾讯 AndroidSDK 镜像。

GitHub Actions 通过构建参数切回 Ubuntu、GitHub、Oh My Zsh 和 zsh 插件的官方源。Compose 的 `environment` 可以覆盖镜像内的默认镜像变量。
