# AGENTS.md

## 边界

镜像只提供 Ubuntu 基础系统、字体基础设施（`fontconfig`）、编译链、SSH、mise、Oh My Zsh 及固定插件、starship 和 amix/vimrc。固定使用基础镜像自带的 `ubuntu` 用户：UID/GID `1000:1000`，Home `/home/ubuntu`，默认 Zsh，并加入 `sudo` 组。语言运行时、Android SDK、Chrome、Docker CLI、AI CLI 和项目依赖都不进入镜像，由用户按需安装。

## 结构

- `Dockerfile` 维护系统软件包、构建参数、用户和组件安装顺序。
- `components/<name>/` 保存单个组件的配置与 `install.sh`，新增组件时保持同样的目录边界。
- `compose.yaml` 负责 Home、Workspace、SSH Host Key 挂载和运行期 `DEV_PASSWORD`。
- `components/ssh/entrypoint.sh` 负责 Home 缺失文件初始化、可选公钥导入、每次启动设置密码、环境变量投影和 sshd 启动。

## 规则

- mise 版本和 SHA-256 只写在 Dockerfile 的 `ARG` 段。
- OMZ、zsh 插件、starship 和 amix/vimrc 的仓库或发布包地址只写在 Dockerfile 的 `ARG` 段。
- 本地构建使用国内镜像；GitHub CI 通过 build-args 切回官方源。
- 不覆盖用户已有的 `~/.zshrc`、`~/.vimrc`、`~/.zshrc.local` 和 `authorized_keys`。
- zsh 默认配置必须放 `/etc/zsh/env-build.zshrc` 并由 `/etc/zsh/zshrc` 加载；Home 挂载后也必须生效。
- 镜像和启动流程不得在 Home 生成 `.zshrc`；个人配置只写 `~/.zshrc.local`。
- 必须禁用 Ubuntu `zsh/newuser` 向导；不得用创建 `~/.zshrc` 的方式绕过。
- Vim 默认配置必须放 `/etc/vim/vimrc.local`，amix/vimrc 安装到 `/opt/vim_runtime`；个人覆盖层是 `~/.vimrc.local`。
- `DEV_PASSWORD` 必须由运行环境显式提供；入口脚本每次启动重置密码，不提供默认密码。
- SSH 同时允许密码和公钥登录；公钥只从持久化 Home 的 `~/.ssh/authorized_keys` 读取，不提供额外的 secrets 挂载。
- Home 中存在 `~/.pm2/dump.pm2` 且用户已安装 PM2 时，启动流程执行 `pm2 resurrect`；PM2 不进入镜像。
- 镜像构建时创建 `/home/ubuntu/projects` 并归 `ubuntu` 所有；运行期不修改已挂载 `/home/ubuntu/projects` 的属主或权限，宿主机需允许 UID 1000 写入。
- 固定路径优先通过 Dockerfile `ENV` 或 Compose YAML anchor 声明，避免跨文件散落。
- 不把测试框架、AI 工具或语言运行时重新加回基础镜像。
- 用户字体与字体缓存放持久化 Home；`fontconfig` 是系统字体发现依赖，保留在 Dockerfile。

## 验证

```bash
DEV_PASSWORD=test docker compose config
docker build --platform linux/amd64 -t dev-container:latest .
```
