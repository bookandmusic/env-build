# env-build

Ubuntu 24.04 开发环境 Docker 镜像，预装 Node/Python/Go/Rust/Tauri v2/Android 完整工具链，支持 Tauri 桌面与 Android 构建及远程无线调试。专为远程 SSH 开发场景设计：容器作为常驻开发环境，宿主机通过 SSH 连入。

## 内置工具链

| 类别 | 工具 |
|------|------|
| 语言 | Node.js 24、Python 3.13、Go 1.25（via mise）、Rust stable（rustup，含 4 个 Android targets） |
| Tauri v2 | `tauri` CLI（npm `@tauri-apps/cli`）+ webkit2gtk-4.1 等系统依赖 |
| Android | JDK 17、Android SDK（API 36、build-tools 36.0.0、NDK 27.3.13750724）、ADB |
| 网络 | ncat（NMAP 版，支持 HTTP/SOCKS 代理隧道，用于 SSH `ProxyCommand`）|
| 终端 | Zsh + Oh My Zsh + Starship |
| 编辑器 | Vim（精简配置） |
| 容器 | Docker CLI |
| 换源 | chsrc |
| 服务 | sshd（端口 22，容器主进程） |

## 快速开始

```bash
# 拉取镜像
docker pull ghcr.io/bookandmusic/env-build:latest

# 运行（仅暴露 SSH 端口）
docker run -d \
  --name dev \
  -p 2222:22 \
  -v ~/workspace:/home/ubuntu/workspace \
  ghcr.io/bookandmusic/env-build:latest

# SSH 连接（用户名/密码：ubuntu/ubuntu）
ssh -p 2222 ubuntu@localhost
```

> [!TIP]
> 生产环境请用 SSH 密钥替代密码登录，并通过 `-v` 挂载你自己的 `~/.ssh` 目录覆盖默认配置。

## 目录约定

镜像按「装在哪」分两个阶段构建，挂卷覆盖 `$HOME` 时系统级工具链不受影响：

- **系统级**（`/opt`，root 阶段安装）：JDK 17（`/opt/jdk-17`）、Rust（`/opt/rustup`、`/opt/cargo`）、Android SDK（`/opt/android-sdk`）
- **用户级**（`$HOME`，user 阶段安装）：mise 工具链（`~/.local/share/mise`）、AI 工具（`~/.local/bin`）、shell 配置（`.zshrc`、`.vimrc`、`.oh-my-zsh`、starship）

## AI 工具管理

AI 工具不预装在镜像中，通过配置文件管理，运行时手动安装/更新：

```bash
ai-tools install    # 首次安装所有 AI 工具
ai-tools update     # 更新到最新版
ai-tools list       # 查看已安装工具及版本
```

配置文件位于 `~/.config/ai-tools/ai-tools.yaml`：

```yaml
tools:
  - name: opencode
    type: npm
    package: opencode-ai

  - name: codex
    type: npm
    package: "@openai/codex"

  - name: dsh
    type: npm
    package: "@deepseek-ai/dsh"

  - name: cc-switch
    type: binary
    repo: SaladDay/cc-switch-cli
    filename:
      x86_64: cc-switch-linux-amd64
      aarch64: cc-switch-linux-arm64
```

支持两种类型：`npm`（全局安装）和 `binary`（从 GitHub Release 下载到 `~/.local/bin/`）。

## Tauri v2 开发

环境变量（`ANDROID_HOME` / `ANDROID_SDK_ROOT` / `NDK_HOME` / `JAVA_HOME`）已在镜像内设好：

```bash
# 桌面（Linux）开发：容器内运行 GUI 需 X11/Wayland 转发
npm create tauri-app@latest my-app
cd my-app && npm install
tauri dev

# Android
tauri android init
CI=true tauri android build   # 非交互环境建议加 CI=true
```

- Rust Android targets（aarch64/armv7/x86_64/i686-linux-android）已预装
- SDK licenses 已预接受；首次 Android 构建如缺组件，Gradle 会自动补下
- NDK/平台版本由构建参数控制，见「本地构建」

## 无线调试（Android）

```bash
adb tcpip 5555
adb connect <手机IP>:5555
adb devices
```

## 本地构建

```bash
# 基础构建
docker build -t env-build:local .

# 带代理构建（适用于网络受限环境）
docker build --build-arg HTTP_PROXY=http://host:port -t env-build:local .

# 覆盖 Android 组件版本（默认值与 Dockerfile ARG 一致）
docker build \
  --build-arg ANDROID_CMDLINE_TOOLS=13114758 \
  --build-arg ANDROID_NDK_VERSION=27.3.13750724 \
  --build-arg ANDROID_API_LEVEL=36 \
  --build-arg ANDROID_BUILD_TOOLS=36.0.0 \
  -t env-build:local .

# 运行测试
bash test/build-and-test.sh
```

## 发布

打 `v*` tag 自动触发 CI 构建并推送到 GHCR，也支持 `workflow_dispatch` 手动触发。多架构：`linux/amd64` + `linux/arm64`。

```bash
git tag v1.0.0
git push origin v1.0.0
```

## 项目结构

```
├── Dockerfile                     # 单一镜像构建
├── .github/workflows/build.yaml   # CI 构建推送 GHCR
├── scripts/
│   ├── setup.sh                   # 主入口（公共函数 + root/user 阶段分发）
│   ├── root-stage.sh              # Root 阶段：系统依赖/JDK/Rust/Android SDK/Docker CLI/chsrc/starship/sshd
│   ├── user-stage.sh              # User 阶段：Oh My Zsh/starship/vim 配置 + mise 工具链 + Tauri CLI
│   └── configs/
│       └── vimrc
├── ai-tools/
│   ├── ai-tools                   # 管理脚本
│   └── ai-tools.yaml              # 工具配置
└── test/
    └── build-and-test.sh
```
