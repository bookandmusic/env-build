# env-build

[![Build and Test](https://github.com/bookandmusic/env-build/actions/workflows/build.yaml/badge.svg)](https://github.com/bookandmusic/env-build/actions/workflows/build.yaml)

一个 Ubuntu 24.04 **基础开发镜像**，为远程 SSH 开发设计：容器作为常驻环境，宿主机通过 SSH 连入。

**拉取 → 运行 → SSH → 项目里 `mise install`。** 镜像只预装 mise 本体与基础工具，不预装语言运行时；Node/Python/Go 等版本由项目 `mise.toml` 声明，首次安装后落在 `$HOME/.local/share/mise`，挂载 home 就随宿主持久。Tauri/Android 产物不在本地构建。

## 内置能力

| 类别 | 内容 |
|------|------|
| 工具链管理 | mise（唯一语言链真源；运行时由项目声明，装进 `$HOME/.local/share/mise`） |
| Shell | Zsh + Oh My Zsh + Starship |
| 基础工具 | curl、wget、git、gh、vim、jq、unzip、tmux、htop、lsof、ncat、dnsutils、file |
| 编译依赖 | build-essential、pkg-config、libssl-dev（node-gyp / 原生 npm 模块） |
| 服务 | sshd（端口 22，容器主进程） |

## 快速开始

```bash
# 拉取镜像
docker pull ghcr.io/bookandmusic/env-build:latest

# 最简运行（不挂载：运行时随容器丢弃，适合快速体验）
docker run -d --name dev -p 2222:22 ghcr.io/bookandmusic/env-build:latest

# 生产运行（挂载 $HOME，容器重建不丢数据）
docker run -d --name dev -p 2222:22 \
  -v ~/docker-data/dev-home:/home/ubuntu \
  ghcr.io/bookandmusic/env-build:latest

# 连接（默认 ubuntu/ubuntu）
ssh -p 2222 ubuntu@localhost

# 进入项目后按 mise.toml 安装运行时（首次）
cd my-project
mise install

# 改默认密码（运行期注入，不烘焙进镜像）
docker run -d -p 2222:22 -e SSH_PASSWORD='<new-password>' ghcr.io/bookandmusic/env-build:latest
```

> [!IMPORTANT]
> 若挂载 `$HOME`，宿主机目录属主必须是 `uid 1000`，否则容器内不可写：
> ```bash
> sudo chown -R 1000:1000 ~/docker-data/dev-home
> ```
> 启动时 `entrypoint.sh` 会检测并提示。挂载空目录时，基线 `.zshrc` / `.vimrc` 会自动播种。

## 自定义用户

默认 `ubuntu` / `ubuntu`。部署时可以用环境变量指定用户名、密码与 uid/gid：

```bash
SSH_USER=alice
docker run -d --name dev -p 2222:22 \
  -e SSH_USER="$SSH_USER" \
  -e SSH_PASSWORD_FILE=/run/secrets/ssh_password \
  -v /home/alice:/home/$SSH_USER \
  -v /path/to/password:/run/secrets/ssh_password:ro \
  ghcr.io/bookandmusic/env-build:latest

ssh -p 2222 "$SSH_USER"@localhost
```

- 用户不存在时由 entrypoint 创建并写入 sudoers；已存在（默认 ubuntu）时复用。
- UID/GID 默认取挂载目录属主；没有挂载时用 1000，也可用 `SSH_UID` / `SSH_GID` 显式指定。与 ubuntu 同 UID 时复用同一 UID（Linux 允许），不会改宿主属主。
- 家目录挂载点必须等于 `/home/$SSH_USER`（或显式设置 `TARGET_HOME`）。
- 密码优先用 `SSH_PASSWORD_FILE`（Docker secret）；`SSH_PASSWORD` 会出现在 `docker inspect` 里，只适合临时使用。
- UID 不是 1000 时，`$HOME/.local/share/mise` 仍可写（属于该用户），但 `docker exec -u ubuntu` 之外的用户看不到这些工具。

## 持久化

| 方式 | 适用场景 | 效果 |
|------|----------|------|
| 不挂载 | 快速体验、一次性任务 | 项目代码、已安装运行时都随容器销毁 |
| 挂载 `$HOME` | 日常开发（推荐） | 项目代码、`$HOME/.local/share/mise` 里的运行时、配置全部持久 |

挂载时 entrypoint 只播种缺失的 `.zshrc` / `.vimrc`，已有文件一律不动。

**运行时装在家目录**：`mise install` 落在 `$HOME/.local/share/mise`，挂载 home 后同一版本只装一次；换容器、重建镜像都不用重装。不挂载则每次新建容器都要重新 `mise install`。

## 版本管理

版本声明只有两层，**没有镜像级基线**：

| 层级 | 位置 | 作用 |
|------|------|------|
| 项目 | `<项目>/mise.toml` | 该项目的版本，优先级最高（推荐） |
| 个人全局 | `~/.config/mise/config.toml` | 你自己的默认版本，随挂载的 home 持久 |

项目级示例：

```toml
[tools]
node = "24"
python = "3.13"
go = "1.25"
```

```bash
mise install   # 首次进入项目时执行；之后 shims 直接可用
```

- 镜像里**不存在** `/etc/mise/config.toml`；`doctor.sh` 会确认这一点。若你手工加了，它只报警告、不阻断。
- `profile.d` 已把 `$HOME` 加入 `MISE_TRUSTED_CONFIG_PATHS`，家目录下的项目无需手动 `mise trust`；家目录之外的项目需要先 `mise trust`。
- `mise install` 需要网络；`~/.cache/mise` 会缓存下载包，重装同版本可加速。
- Rust/Java 同理：在项目 `mise.toml` 里加 `rust = "stable"` 或 `java = "temurin-17"`，镜像不预装。

## 个人配置

镜像的 `.zshrc` 是**无凭据的基线**。代理、别名、密钥等个人内容写 `~/.zshrc.local`（不会被镜像覆盖，也不入库）：

```bash
cp /etc/skel/zshrc.local.example ~/.zshrc.local
```

```bash
# ~/.zshrc.local（SSH 会话不继承 docker run -e，代理写这里）
export HTTP_PROXY="http://user:password@host:port"
export HTTPS_PROXY="$HTTP_PROXY"
export NO_PROXY="localhost,127.0.0.1,.internal"
export http_proxy="$HTTP_PROXY"
export https_proxy="$HTTPS_PROXY"
export no_proxy="$NO_PROXY"
alias up-cx="npm install -g @openai/codex@latest"
```

> [!CAUTION]
> 不要把凭据写进仓库文件。本仓库历史上曾提交过带密码的代理配置，虽已清理但应引以为戒。

## 自检

容器内任何异常，先跑：

```bash
doctor.sh    # 已装入镜像 PATH
```

检查系统层、`$HOME` 状态、mise 数据目录（`$HOME/.local/share/mise`）、个人配置，区分"失败"（阻断）与"警告"（提示）。

## 本地构建

```bash
docker build -t env-build:local .

# 验证（静态检查 + 运行时断言，失败返回非 0）
./test/build-and-test.sh env-build:local

# 无 docker 环境时只跑静态检查
SKIP_RUNTIME=1 ./test/build-and-test.sh

# 无网络时跳过“按需安装 + 持久化”断言
SKIP_INSTALL_TEST=1 ./test/build-and-test.sh
```

## 发布

打 `v*` tag 或手动触发 workflow，构建并推送到 GHCR。仅 `linux/amd64`。

```bash
git tag v1.0.0 && git push origin v1.0.0
```

## 项目结构

```
├── Dockerfile                    镜像定义
├── docker/                       构建期资源
│   ├── build.sh                  构建主脚本（装 mise 与基础配置）
│   ├── apt-packages.txt          apt 包清单
│   ├── zshrc / vimrc             shell 基线（→ /etc/skel）
│   ├── zshrc.local.example       个人层示例
│   └── entrypoint.sh             运行期播种、SSH 准备与自检
├── scripts/                      运行期辅助脚本（同时装入镜像 /usr/local/sbin）
│   └── doctor.sh                 环境自检
├── test/build-and-test.sh        验证（静态 + 运行时断言）
├── .github/workflows/build.yaml  CI
└── AGENTS.md                     给 AI 编码代理的说明
```
