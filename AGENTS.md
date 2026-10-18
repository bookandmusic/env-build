# AGENTS.md

给 AI 编码代理的项目说明。修改本仓库前先读这一页。

## 这个仓库是什么

一个 Ubuntu 24.04 **基础开发镜像**。项目目的：`docker pull` → `docker run` → SSH 连入 → 项目里 `mise install` → 干活。

核心承诺：**SSH 连入即可开始配置**。镜像只预装 mise 本体与基础工具，**不预装语言运行时**；版本由项目 `mise.toml` 声明，首次 `mise install` 装进 `$HOME/.local/share/mise`（挂载 home 时随宿主持久）。Rust/Java 同样按需；Tauri/Android 产物不在本地构建。

## 关键约束（改动前必读）

1. **语言链单一真源 = mise，运行时按项目安装。** 运行时落在 `$HOME/.local/share/mise`（随挂载 home 持久），不要把语言装进镜像或 `/opt`；不要引入第二个安装来源（apt 的 nodejs/jdk、独立 rustup 等）。镜像里唯一写死的是 mise 本体 `/usr/local/bin/mise`。
2. **不要往 `$HOME` 写任何基线文件。** 用户可能挂载 `$HOME` 覆盖它。基线一律装系统层：`/etc/skel/`（shell 模板）、`/opt/oh-my-zsh`、`/etc/starship/`、`/usr/local/bin/mise`。运行时由用户自己的 home 承载，不属于基线。
3. **不要硬编码凭据。** 仓库不处理代理：构建依赖 CI 直连，运行期代理由用户写 `~/.zshrc.local`（不进入仓库、不自动注入）；token、密码同理。历史教训：`scripts/configs/zshrc` 曾提交过带密码的 `GH_PROXY`。
4. **模板缺失必须 `error`，不能 `warn`。** 静默降级曾导致 CI 产出的镜像没有 `.zshrc`。
5. **只构建 amd64。** CI 的 GH runner 与目标用户均为 amd64；镜像无多架构需求，暂不做多平台构建。
6. **`build.sh` 是构建期唯一入口，以 root 执行。** 不要拆出"root 阶段 / user 阶段"两个脚本叠着跑——旧架构的权限 bug 就源于此。
7. **登录 shell 必须能用工具链。** `profile.d` 把 `$HOME/.local/share/mise/shims` 放进 PATH，并设置 `MISE_TRUSTED_CONFIG_PATHS=$HOME`。非登录的 `docker exec` 不读 profile.d，需用 `-u ubuntu -lc` 或 `mise exec`；不要为了 docker exec 再把 shims 写死到全局 PATH。
8. **`docker/` 是扁平目录，所有构建期文件放同一层，不建子目录。** 运行期脚本放 `scripts/`，验证放 `test/`；一个文件只负责一件事。

## 目录结构

```
Dockerfile              镜像定义：COPY docker/ → 跑 build.sh → 设 ENTRYPOINT
docker/                 构建期资源
├── build.sh            构建主脚本（root 执行，唯一入口）
├── apt-packages.txt    apt 包清单（一行多个包名，支持注释）
├── zshrc               shell 基线 → /etc/skel/.zshrc
├── vimrc               vim 基线 → /etc/skel/.vimrc
├── zshrc.local.example 个人层示例
└── entrypoint.sh      运行期入口：按 SSH_USER 播种家目录、生成 host key、自检
scripts/                运行期辅助脚本（构建时同时装入镜像 /usr/local/sbin/）
└── doctor.sh           环境自检（只读）
test/build-and-test.sh  验证脚本（静态检查 + 运行时断言）
.github/workflows/      CI
```

## 构建期 vs 运行期

| 阶段 | 位置 | 职责 |
|------|------|------|
| 构建期 | `docker/` | apt 依赖、用户、sshd、OMZ、mise 本体、shell 基线、starship、profile.d |
| 运行期 | `scripts/`（+ 已装入镜像） | doctor.sh（诊断） |

判断标准：**拉下镜像后第一次干活会不会用到？会 → 构建期。** 语言运行时不在构建期安装，由项目在运行期声明。

## 工具链布局

| 工具 | 管理方 | 版本声明 | 落点 |
|------|--------|----------|------|
| 语言运行时（node/python/go/rust/java…） | mise（项目级） | 项目 `mise.toml` | `$HOME/.local/share/mise`（随 home 持久） |
| mise 本体 | build.sh 直装 | `docker/` | `/usr/local/bin/mise` |
| OMZ / starship | build.sh 直装 | `docker/` | `/opt/oh-my-zsh`、`/usr/local/bin` |

环境固化：`/etc/profile.d/env-build.sh` 写 `PATH=$HOME/.local/share/mise/shims:$PATH` 与 `MISE_TRUSTED_CONFIG_PATHS=$HOME`。SSH 登录会话不继承 Docker ENV，profile.d 是登录 shell 拿到 shims 的关键；非登录 `docker exec` 需 `-u ubuntu -lc` 或 `mise exec`。

### 项目级版本声明

项目目录放 `mise.toml`，首次 `mise install` 下载到 `$HOME/.local/share/mise`：

```toml
[tools]
node = "22"
python = "3.13"
```

版本层级只有两层，**不要新增镜像级基线**：项目 `mise.toml` > 个人全局 `~/.config/mise/config.toml`。`/etc/mise/config.toml` 必须不存在（测试有反向断言）；`doctor.sh` 若发现它只报警告，不阻断。

家目录下的项目已被 `MISE_TRUSTED_CONFIG_PATHS=$HOME` 覆盖，无需手动 `mise trust`；家目录之外的项目需要先 `mise trust`。不同项目版本共存，互不覆盖。

### 运行期用户

entrypoint 按 `SSH_USER`（默认 ubuntu）创建/复用登录用户：UID/GID 默认取挂载目录属主，没有挂载时用 1000；与 ubuntu 同 UID 时用 `useradd -o` 复用（Linux 允许多名同 UID，不改宿主属主）。密码只从 `SSH_PASSWORD` / `SSH_PASSWORD_FILE` 注入，不烘焙进镜像。挂载点必须等于 `TARGET_HOME`（默认 `/home/$SSH_USER`）。运行时装在该用户的 `$HOME/.local/share/mise`，UID 不同也能各自安装。

## 常用命令

```bash
# 构建并验证
docker build -t env-build:local .
./test/build-and-test.sh env-build:local

# 仅静态检查（无需 docker）
SKIP_RUNTIME=1 ./test/build-and-test.sh

# 无网络时跳过“按需安装 + home 持久化”断言
SKIP_INSTALL_TEST=1 ./test/build-and-test.sh

# 运行
docker run -d --name dev -p 2222:22 \
  -v /宿主机/路径:/home/ubuntu \
  env-build:local

# 容器内首次安装项目运行时
ssh -p 2222 ubuntu@localhost
cd my-project && mise install
```

## 代码规范

### Shell

- 头部 `set -eo pipefail`
- 输出用 `log()` / `error()` / `warn()`，不直接 `echo`
- 失败即退出用 `error`（`exit 1`），不要 `warn` 后继续
- 函数命名 `lower_snake_case`，文件命名 `kebab-case`

### 验证

- `test/build-and-test.sh` 必须能**真正失败**（旧版用 `&& echo ✓ || echo ✗`，永远 exit 0）
- 新增关键能力时同步加断言；反向断言（不该有的东西，如 Android 工具、预装运行时）同样重要
- 按需安装断言需要网络，无网络环境用 `SKIP_INSTALL_TEST=1` 跳过，但 CI 必须跑

### Git 提交

格式 `feat:` / `fix:` / `docs:` / `refactor:` / `test:` / `chore:`，中文描述。

## 已知未完成

- 按需 `mise install`、home 持久化、`MISE_TRUSTED_CONFIG_PATHS` 尚未在真实构建中验证（本机无 docker socket），需 CI 首跑确认
- 运行期 `useradd`、UID 映射、SSH 登录尚未在真实容器中验证，需 CI 首跑确认
