# env-build

Ubuntu 24.04 开发环境 Docker 镜像。单一镜像，包含 Node/Python/Go/Rust/Tauri v2/Android 工具链。

## 架构

### 分层原则

- **Root 阶段**：装一切无用户态的内容（系统依赖、共享工具链、系统工具、服务）
- **User 阶段**：只装产物落在用户态目录的内容（mise 数据目录/npm 全局前缀、`go install` 产物、shell 个人定制）
- 判断标准是「用户态在哪」，不是「用什么装的」——rustup 虽独立安装但支持 `RUSTUP_HOME`/`CARGO_HOME` 重定向，故归 root；Oh My Zsh 虽非 mise 安装但属于个人定制，故归 user

### 脚本结构

`scripts/setup.sh` 是主入口（含公共函数 + `id -u` 阶段分发），按阶段拆两个文件：

- **`root-stage.sh`**（root 执行，顺序固定）：
  系统依赖（apt + Tauri v2 系统库 + JDK 17 + `/opt/jdk-17` 软链 + sshd host key）→ 创建 ubuntu 用户 → Rust（rustup → `/opt/rustup`、`/opt/cargo` + 4 个 Android targets）→ Android SDK/NDK → `/opt/android-sdk`（licenses 预接受）→ Docker CLI → chsrc + starship 二进制
- **`user-stage.sh`**（ubuntu 执行）：
  Oh My Zsh + 插件 + `.zshrc` + starship 配置 + vimrc → mise（Node/Python/Go/uv）+ gopls/dlv + Tauri CLI

### AI 工具

- 配置：`ai-tools/ai-tools.yaml`
- 脚本：`ai-tools/ai-tools`（install/update/list）
- 运行时安装到 `~/.local/bin/`，不在镜像构建时安装
- 支持 npm 和 binary（GitHub Release）两种类型

### 服务

- 仅保留 `sshd`（容器主进程，端口 22）
- host key 在 root 阶段由 `root-stage.sh` 的 `setup_sshd` 生成

### Dockerfile

- 单一镜像，无 WSL 变体
- 多阶段：base → root 阶段 → user 阶段 → ai-tools 文件 → 收尾
- 层缓存优化：系统依赖在前，AI 工具配置在最后

### 系统级工具链（JDK / Rust / Android）

- 路径约定：`JAVA_HOME=/opt/jdk-17`（root 阶段创建的软链，因 apt 真实路径 `java-17-openjdk-amd64/-arm64` 带架构后缀）、`RUSTUP_HOME=/opt/rustup`、`CARGO_HOME=/opt/cargo`、`ANDROID_HOME=/opt/android-sdk`、`NDK_HOME=$ANDROID_HOME/ndk/<version>`
- 版本由 Dockerfile ARG 控制：`ANDROID_CMDLINE_TOOLS` / `ANDROID_NDK_VERSION` / `ANDROID_API_LEVEL` / `ANDROID_BUILD_TOOLS`，`root-stage.sh` 的 `install_android_sdk` 内同名环境变量带默认值，两处需同步修改
- 变量全部由 Dockerfile ENV 提供（含 PATH 前置 `/opt/cargo/bin` 与 Android bins），`.zshrc` 不重复导出
- `/opt/rustup`、`/opt/cargo`、`/opt/android-sdk` 安装后 `chown -R ubuntu:ubuntu`：运行时 `rustup update`、`cargo install`、Gradle 补装组件均可写
- Tauri CLI 用 npm 版 `@tauri-apps/cli`（user 阶段经 mise node 安装，构建快），非交互 Android 构建加 `CI=true`

### CI

- `.github/workflows/build.yaml`
- 触发：tag `v*` + workflow_dispatch
- 推送到 GHCR，多架构（amd64 + arm64）
- 使用 GHA 缓存加速

## 代码规范

### Shell 脚本

- 头部 `set -eo pipefail`
- 使用 `log()` / `error()` / `warn()` 输出
- APT 安装用 `install_apt_packages()`
- git 克隆用 `safe_git_clone()`
- `.zshrc` 追加用 `add_to_zshrc()`（幂等）
- 文件命名：kebab-case（`root-stage.sh` / `user-stage.sh`），setup.sh 为主入口
- 函数命名：lower_snake_case

### 环境变量

- 常量：UPPER_SNAKE_CASE
- 构建期变量由 Dockerfile ARG/ENV 提供（`HTTP_PROXY` / `JAVA_HOME` / `ANDROID_HOME` / `NDK_HOME` 等）

### Git 提交

格式：`feat:` / `fix:` / `docs:` / `refactor:` / `test:` / `chore:`，中文描述。
