# AGENTS.md

给 AI 编码代理的项目说明。修改本仓库前先读这一页。

## 这个仓库是什么

一个 Ubuntu 24.04 **开发容器镜像**。目标：`docker pull` → `docker run` → SSH 连入 → 直接构建；镜像自带的运行时与 SDK 都在系统 PATH 中，开箱可用。

镜像内置三套语言运行时（Node / Go / Python）、JDK 25、Android SDK、Docker 客户端三件套，全部装在 `/usr/local` 并暴露到系统 PATH。构建工具走项目 wrapper；AI CLI 由 `scripts/ai-tools.sh` 在运行期安装。

## 关键约束（改动前必读）

1. **版本号只写在 `Dockerfile` 的 ARG 段。** `scripts/build.sh` 从环境变量读取，自身不含版本号（测试有断言）；变量缺失必须 `error` 退出，不许 fallback 到默认值。
2. **构建在 GitHub Actions 上执行，下载源用各组件的官方渠道。** 本地网络不通不构成换源的理由——镜像的构建环境是 CI。
3. **Android 走 `android` CLI。** 包名用斜杠（`platforms/android-36`），许可在安装时自动接受，无 `--licenses` 步骤。CLI 二进制在 `cmdline-tools/latest/bin/android`，由 build.sh 包成 `/usr/local/bin/android` wrapper 固定 SDK 路径。
4. **运行时落 `/usr/local`，不用 `/opt`。** 能平铺的平铺（node 的 tarball 本身就是 prefix 布局），需要完整目录树的用子目录（`/usr/local/go`、`/usr/local/jdk`、`/usr/local/android-sdk`），可执行文件软链到 `/usr/local/bin`——该目录在默认 PATH 中，命令直接可用。
5. **环境变量单一真源是 Dockerfile 的 `ENV`**，`build.sh` 的 base 段把它投影到 `/etc/environment`。两份内容必须一致，且**值只能是绝对路径**：`/etc/environment` 不做变量展开，写 `$HOME` 会原样带进去。必须同时设两处，因为 SSH 会话只认 `/etc/environment`（经 PAM），`docker exec` 只认镜像 `ENV`。
6. **镜像只放稳定件。** AI CLI 走 `scripts/ai-tools.sh` 拉 latest；Gradle 归项目 wrapper；NDK 按需自行安装。这三类进镜像 = 重建即降级。
7. **编译链按需安装。** apt 清单只列基础工具；需要 g++ / cmake 时由使用者在容器内 `apt-get install build-essential`。
8. **凭据只写 `~/.zshrc.local`**，仓库与镜像内保持零凭据。
9. **模板缺失必须 `error`，不能 `warn`。** 静默降级会让 CI 产出的镜像缺 `.zshrc` 而不报错。
10. **只构建 amd64。** CI runner 与目标用户均为 amd64。
11. **`scripts/build.sh` 是构建期唯一入口**，以 root 执行，按四个子命令分发。辅助函数集中在此处共用——拆成多个并列脚本会让它们重复或再抽一层公共库。
12. **脚本与配置分目录。** `scripts/` 只放 shell 脚本，`config/` 只放配置与模板；两者都是扁平目录。是否进镜像由 Dockerfile 的 COPY 决定，与目录位置无关。
13. **用户与家目录固定为 `ubuntu` / `/home/ubuntu`**——环境变量按此写死，改变它们等于换镜像。入口脚本只做启动必需的事：UID 对齐挂载目录属主、播种 `/etc/skel` 基线、生成 host key、检查家目录可写。环境体检归 `scripts/doctor.sh`，那里才是用户主动诊断的入口。
14. **Docker 客户端三件套进镜像，daemon 留在宿主机。** CLI、compose 插件、buildx 插件走 Docker 官方 apt 源（`install_docker_cli` 负责），使用者用 `docker context` 连外部 daemon，socket 挂载因此省去，也避免「容器内进程等价于宿主 root」。测试有反向断言确保镜像里没有 `dockerd` / `containerd`。这三个包跟随 Docker 官方源的最新稳定版，不单独锁版本（客户端只需「不高于 daemon」，跟源走最省心）。

## 目录结构

```
Dockerfile              镜像定义：版本 ARG → COPY → 四层 RUN → ENTRYPOINT
scripts/                所有 shell 脚本
├── build.sh            构建期入口（root 执行），子命令 base|runtimes|android|shell
├── entrypoint.sh       → /usr/local/bin/entrypoint.sh（容器 PID 1）
├── doctor.sh           → /usr/local/sbin/（环境自检）
└── ai-tools.sh         → /usr/local/sbin/（AI CLI 管理）
config/                 配置与模板，构建期读取
├── apt-packages.txt    apt 包清单（一行多个包名，支持行内注释）
├── sshd_config         → /etc/ssh/sshd_config.d/00-env-build.conf
├── zshrc               → /etc/skel/.zshrc
├── vimrc               → /etc/skel/.vimrc
└── zshrc.local.example → /etc/skel/zshrc.local.example
test/build-and-test.sh  验证脚本（静态检查 + 运行时断言）
.github/workflows/      CI
```

## 构建期 vs 运行期

| 阶段 | 位置 | 职责 |
|------|------|------|
| 构建期 | `scripts/build.sh` + `config/` | apt 包、Docker 客户端三件套、用户、sshd、`/etc/environment`、三套运行时、JDK 25、Android SDK、shell 基线 |
| 运行期 | `scripts/` 其余三个 | entrypoint.sh（PID 1）、doctor.sh、ai-tools.sh |

判断标准：**脚本进 `scripts/`，配置与模板进 `config/`**。资源是否进镜像由 Dockerfile 的 COPY 决定，与所在目录无关。

## 工具链布局

| 组件 | 落点 | 版本来源 | 入口 |
|------|------|----------|------|
| Node | `/usr/local/{bin,lib,include}`（平铺） | `ARG NODE_VERSION` | `/usr/local/bin/node` |
| Go | `/usr/local/go` | `ARG GO_VERSION` | `/usr/local/bin/go`（软链） |
| Python | `/usr/local/cpython-<版本>-linux-x86_64-gnu/`（uv 拉的 standalone 构建） | `ARG PYTHON_VERSION` | `/usr/local/bin/python3`（软链） |
| uv | `/usr/local/bin/uv` | `ARG UV_VERSION`（GitHub Release） | 同上 |
| shellcheck | `/usr/local/bin/shellcheck`（静态二进制） | `ARG SHELLCHECK_VERSION` | 同上 |
| JDK | `/usr/local/jdk-<版本>`，软链 `/usr/local/jdk` | `ARG JDK_VERSION`（Adoptium） | `/usr/local/bin/java`（软链） |
| Android SDK | `/usr/local/android-sdk` | 三个 Android ARG | `adb`（软链）、`android`（wrapper） |
| Docker | `/usr/bin/docker` + cli-plugins（apt 装） | Docker 官方 apt 源最新稳定版 | `docker` |
| starship / Oh My Zsh | `/usr/local/bin`、`/opt/oh-my-zsh` | 官方安装器 | — |

`android` 用 wrapper 脚本而不是软链：CLI 需要知道 SDK 根，wrapper 把 `ANDROID_HOME` 和 `--sdk=` 一起固定住，调用者不必自己配环境。

Android SDK 目录权限是 `root:ubuntu` + 组可写，运行期补装新 API 用普通用户即可。

Python 交给 uv 下载 standalone 构建，省掉手写带日期戳的 python-build-standalone 地址。基础镜像不带 python3，所以 standalone 的 `python3` / `python3.13` / `pip3` 全部软链进 `/usr/local/bin` 即可，不存在与系统解释器冲突的问题。

## 分层与缓存

Dockerfile 的 `RUN` 顺序是 `base` → `runtimes` → `android` → `shell`，改动频率递增：调整 zshrc 只重跑最后一层，不连累 Android SDK 重新下载。`COPY` 按同样顺序拆开，否则改 `zshrc` 会让所有层失效。

## 常用命令

```bash
# 构建并验证
docker build -t env-build:local .
./test/build-and-test.sh env-build:local

# 仅静态检查（无需 docker）
SKIP_RUNTIME=1 ./test/build-and-test.sh

# 运行
docker run -d --name dev -p 2222:22 -v /宿主机/路径:/home/ubuntu env-build:local

# 容器内
ssh -p 2222 ubuntu@localhost
doctor.sh
ai-tools.sh install
android sdk list
android sdk install platforms/android-38 build-tools/38.0.0
```

## 代码规范

### Shell

四个脚本共用同一套骨架，新增脚本照抄：

```bash
#!/usr/bin/env bash
set -euo pipefail

# ---------------- 常量 ----------------
readonly ...          # 集中声明，正文不出现裸路径

# ---------------- 基础设施 ----------------
info() { ...; }       # 普通信息 → stdout
warn() { ...; }       # 警告 → stderr
die()  { ...; }       # 致命 → stderr + exit 1

# ---------------- 功能 ----------------
...

# ---------------- 主流程 ----------------
main() { ... }
main "$@"
```

- `set -euo pipefail` 是默认，唯一的例外是 `doctor.sh` 用 `set -uo pipefail`——它要在断言失败后继续跑完并汇总，而不是在第一处退出。
- 日志走 stdout，警告与错误走 stderr；退出码 1 表示运行失败，2 表示用法错误。
- 临时目录经 `new_tmp` 登记到数组，`trap ... EXIT` 统一清理——不要在失败分支里逐个 `rm -rf`。
- 同一件事只有一个实现：下载解压走 `fetch` / `fetch_tar` / `fetch_zip`，不要在各处手写 `curl && tar`。
- 函数内变量一律 `local`；变量引用一律加引号；函数名 `lower_snake_case`，动词开头；文件名 `kebab-case`。
- 新增工具或选项时优先改表（如 `ai-tools.sh` 里的 `NPM_PACKAGES` / `GITHUB_REPOS`），不要在 `case` 里堆分支。

### 验证

- `test/build-and-test.sh` 必须能**真正失败**（不要用 `cmd && echo ✓ || echo ✗`，那永远 exit 0）
- 新增关键能力时同步加断言；反向断言同样重要——当前断言镜像内**不存在** mise、Gradle、g++、cargo、AI CLI、Docker daemon
- 静态检查中有「`scripts/build.sh` 不写死版本号」与「`scripts/` 与 `config/` 无 mise 残留」两条守卫，重构时不要绕过
- 静态检查还跑 `shellcheck --severity=warning`，该级别必须零问题。门槛定在 warning 是有意的：info 级里 4 条属刻意为之（`SC1091` 来自 `. /etc/os-release`、3 条 `SC2016` 来自 `bash -c '...'`），把它们当失败会逼出无意义的 disable 注释

### Git 提交

格式 `feat:` / `fix:` / `docs:` / `refactor:` / `test:` / `chore:`，中文描述。

## 已实测确认

- CI 完整构建通过，镜像 **1534 MB**（约 6 分钟：apt + 三语言 + JDK 25 + Android SDK）
- 运行时断言 84 项全过（静态检查 22 项），含 `docker compose version` / `docker buildx version`——无 daemon 时只读本地版本信息，正常工作
- 两条环境变量路径都验证过：`docker exec` 走镜像 `ENV`，`su - ubuntu`（PAM）走 `/etc/environment`
- UID 对齐验证过：GitHub runner 的挂载目录属主是 uid 1001，`ubuntu` 与播种文件属主都跟着变成 1001
- `android sdk install` 会自动接受许可并写入 `licenses/`，且支持一次传多个包

## 已知事项

- npm 会对 pnpm 的 install script 打印 allow-scripts 警告，pnpm 仍可正常运行
- UID 对齐断言在测试环境无权修改挂载目录属主时会自动跳过，不是失败
- `sdkmanager` 仍在 cmdline-tools 目录里，但已弃用；仓库内一律走 `android sdk` 子命令
- `docker context` 的连通性未验证（属于使用者配置，需要目标 daemon 信息）
- Ubuntu 给 `bat` 装的命令叫 `batcat`、给 `fd-find` 装的叫 `fdfind`，`build.sh` 的 `setup_command_aliases` 在 `/usr/local/bin` 补回通用名。新增命令行工具时先 `dpkg -L <包>` 确认它到底提供什么命令
