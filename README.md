# env-build

[![Build and Test](https://github.com/bookandmusic/env-build/actions/workflows/build.yaml/badge.svg)](https://github.com/bookandmusic/env-build/actions/workflows/build.yaml)

一个 Ubuntu 24.04 **开发容器镜像**，为远程 SSH 开发设计：容器常驻，宿主机连进去就能干活。

**拉取 → 运行 → SSH → 直接构建。** Node、Go、Python、JDK 25、Android SDK、Docker 客户端全部内置在系统路径，`docker exec` 与 SSH 会话都直接可用，无需初始化步骤。

## 内置能力

| 类别 | 内容 |
|------|------|
| 语言运行时 | Node 24、Go 1.25、Python 3.13（均装在 `/usr/local`） |
| 包管理 | pnpm、uv |
| Android | JDK 25（`/usr/local/jdk`）、SDK（`/usr/local/android-sdk`：cmdline-tools、platform-tools、API 36 / 37、build-tools 36）、`android` CLI |
| Docker | 客户端三件套：docker CLI、compose 插件、buildx 插件（**不含 daemon**） |
| Shell | Zsh + Oh My Zsh + Starship |
| 系统工具 | git、gh、curl、wget、jq、sqlite3、ripgrep、fd、fzf、bat、ncdu、rsync、zstd、7z、lsof、nc、psmisc、tmux、htop、less、vim、man、shellcheck… |
| 服务 | sshd（端口 22，容器主进程） |

构建在 GitHub Actions 上执行，下载源为各组件官方渠道。

## 快速开始

```bash
docker pull ghcr.io/bookandmusic/env-build:latest

# 推荐：挂载家目录，容器重建不丢数据
docker run -d --name dev -p 2222:22 \
  -v ~/docker-data/dev-home:/home/ubuntu \
  ghcr.io/bookandmusic/env-build:latest

ssh -p 2222 ubuntu@localhost      # 初始密码 ubuntu，请立刻改掉
```

> [!IMPORTANT]
> 挂载的宿主机目录属主不是 `uid 1000` 时，`entrypoint.sh` 会自动把容器内 `ubuntu` 的 UID 对齐过去，所以不必手工 `chown`。挂载空目录时，基线 `.zshrc` / `.vimrc` 会自动播种。

修改密码（运行期注入，不烘焙进镜像）：

```bash
docker run -d -p 2222:22 -e SSH_PASSWORD='<new-password>' ghcr.io/bookandmusic/env-build:latest
# 或用 Docker secret：-e SSH_PASSWORD_FILE=/run/secrets/ssh_pw -v ./pw:/run/secrets/ssh_pw:ro
```

## Docker Compose 部署

长期使用建议用 compose，下面这份可直接抄（把 `./dev-home` 换成本机路径即可）：

```yaml
services:
  dev:
    image: ghcr.io/bookandmusic/env-build:latest
    container_name: dev
    ports:
      - "2222:22"
    volumes:
      # 家目录必须挂到 /home/ubuntu（镜像里的用户名与家目录是固定的）
      - ./dev-home:/home/ubuntu
      # 需要长期保留的项目目录，按需再加
      # - /your/projects:/home/ubuntu/projects
    environment:
      # 镜像已内置 TZ=Asia/Shanghai；需要其他时区时在此覆盖
      - TZ=Asia/Shanghai
      # 可选：不设则用初始密码 ubuntu，建议首次登录后改掉
      # - SSH_PASSWORD=<new-password>
    restart: unless-stopped
    # Android 构建（Gradle + Kotlin）内存占用较高，按机器配置调整
    mem_limit: 12g
```

几个要点：

- **Docker 连接方式**：容器通过 `docker context` 连外部 daemon，见 [Docker](#docker)。
- **家目录挂载点必须是 `/home/ubuntu`。** 挂到别处时，`JAVA_HOME`、`GOPATH`、`NPM_CONFIG_PREFIX` 这些写死的路径会对不上。
- **挂载目录属主不必手动改。** `entrypoint.sh` 会把容器内 `ubuntu` 的 UID 对齐到挂载目录属主。

## 环境变量

全部写在 `/etc/environment`（SSH 会话经 PAM 读取）与镜像 `ENV`（`docker exec` / `docker run` 读取）两处，值完全一致：

| 变量 | 值 |
|------|-----|
| `JAVA_HOME` | `/usr/local/jdk` |
| `ANDROID_HOME` / `ANDROID_SDK_ROOT` | `/usr/local/android-sdk` |
| `GOROOT` / `GOPATH` | `/usr/local/go` / `/home/ubuntu/go` |
| `NPM_CONFIG_PREFIX` | `/home/ubuntu/.local` |
| `TZ` | `Asia/Shanghai`（镜像内置，可在 compose 中覆盖） |

`/usr/local/bin` 位于默认 PATH 中，node、go、java、python3、adb、android 直接可用。npm 全局包落在 `NPM_CONFIG_PREFIX`，即家目录，非 root 免 sudo，且随挂载持久。

## Android

SDK 已经装好，`clone` 完直接构建：

```bash
cd your-android-project
./gradlew assembleDebug      # Gradle 由项目 wrapper 提供
```

SDK 组件管理直接走 `android` CLI：

```bash
android sdk list                                    # 已安装组件
android sdk list --all 'platforms'                  # 仓库里有哪些平台
android sdk install platforms/android-38 build-tools/38.0.0
android sdk update                                  # 更新已安装组件
```

包名用**斜杠**分隔（`platforms/android-38`）。安装时许可自动接受，无需单独的 `--licenses` 步骤。

容器只做编译打包（模拟器需要 KVM 与图形栈）。签名时把 keystore 与 `keystore.properties` 放进项目，与在本地机器上一致。

## Docker

镜像提供 Docker **客户端**（CLI、compose、buildx），daemon 跑在你自己的机器上，容器通过 context 连过去。socket 挂载因此省去，「容器内进程等价于宿主 root」这个暴露面一并消失。

```bash
docker context create nas --docker "host=ssh://<user>@<host>:<port>"
docker context use nas
docker ps
docker compose version
docker buildx version
```

context 配置存在 `~/.docker/contexts`，随挂载的家目录持久，重建镜像不受影响。

未配置 context 时，`docker --version`、`docker compose version`、`docker buildx version` 仍能正常输出版本；访问 daemon 的命令会报连接失败。

## AI 编码工具

`claude` / `codex` / `opencode` / `cc-switch-cli` 由下面的脚本安装：它们周级更新，烘进镜像会变成「重建即降级」。脚本始终拉最新版，产物落在家目录：

```bash
ai-tools.sh install          # 安装全部
ai-tools.sh install claude   # 只装某一个
ai-tools.sh update           # 升级到最新
ai-tools.sh status           # 看当前版本
```

前三个走 npm（`@anthropic-ai/claude-code`、`@openai/codex`、`opencode-ai`），第四个是 GitHub Release 的二进制。

## 个人配置

镜像的 `.zshrc` 是**无凭据的基线**。代理、别名、密钥写 `~/.zshrc.local`（不入库、不被镜像覆盖）：

```bash
cp /etc/skel/zshrc.local.example ~/.zshrc.local
```

> [!CAUTION]
> 凭据只写 `~/.zshrc.local`，仓库文件保持零凭据。

## 自检

```bash
doctor.sh
```

检查语言运行时、Android SDK、`/etc/environment`、家目录可写性与挂载状态、运维脚本，区分「失败」（阻断，exit 1）与「警告」（提示）。

## 版本更新

版本号集中在 `Dockerfile` 顶部的 `ARG` 段，改一行即可——那是唯一的版本出处，本文档不重复列出。

`scripts/build.sh` 只读这些环境变量，自身不含版本号（测试有断言保证）。`ANDROID_CMDLINE_TOOLS_BUILD` 需要手工查：到 [repository2-3.xml](https://dl.google.com/android/repository/repository2-3.xml) 搜 `cmdline-tools;latest`。

## 本地构建

```bash
docker build -t env-build:local .

# 验证（静态检查 + 运行时断言，失败返回非 0）
./test/build-and-test.sh env-build:local

# 无 docker 环境时只跑静态检查
SKIP_RUNTIME=1 ./test/build-and-test.sh
```

构建分四层，改后期文件不会连累 Android SDK 重新下载：

| 改什么 | 重跑哪层 |
|--------|----------|
| `README.md` / `AGENTS.md` | 不重跑 |
| `config/zshrc` | `shell` |
| `config/apt-packages.txt` | `base` 及之后 |
| 语言版本 ARG | `runtimes` 及之后 |
| Android ARG | `android` 及之后 |

## 发布

打 `v*` tag 或手动触发 workflow，构建并推送到 GHCR。仅 `linux/amd64`。

```bash
git tag v1.0.0 && git push origin v1.0.0
```

## 项目结构

```
├── Dockerfile                    镜像定义
├── scripts/                      所有 shell 脚本
│   ├── build.sh                  构建期入口
│   ├── entrypoint.sh             容器入口（PID 1）
│   ├── doctor.sh                 环境自检
│   └── ai-tools.sh               AI CLI 安装与升级
├── config/                       配置与模板
│   ├── apt-packages.txt          apt 包清单
│   └── sshd_config · zshrc · vimrc · zshrc.local.example
├── test/build-and-test.sh        验证（静态 + 运行时断言）
└── .github/workflows/build.yaml  CI
```

## 许可

本仓库的代码（`Dockerfile`、`scripts/`、`config/`）采用 [MIT 许可](LICENSE)。

**镜像产物不等于本仓库。** 镜像内分发的第三方软件遵循各自的上游许可，与本仓库的 MIT 许可无关：

| 组件 | 许可 |
|------|------|
| Node.js | MIT |
| Go | BSD-3-Clause |
| Python | PSF-2.0 |
| uv | Apache-2.0 或 MIT |
| pnpm | MIT |
| Temurin JDK | GPL-2.0-with-classpath-exception |
| Android SDK / cmdline-tools | Google Android SDK 许可 |
| Docker CLI / compose / buildx | Apache-2.0 |
| shellcheck | GPL-3.0 |
| starship | ISC |
| Oh My Zsh | MIT |
| Ubuntu 基础镜像及其余 apt 包 | 各自的许可（含 GPL 系列） |

使用或再分发镜像前请确认上述条款，尤其是 GPL 组件的源码获取要求。
