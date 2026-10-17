# ============ 基础开发镜像 ============
# 职责：拉取 → 运行 → SSH → 项目里 mise install。
# 语言链单一真源 = mise：镜像只装 mise 本体，不预装运行时；
# 运行时由项目 mise.toml 声明，装进 $HOME/.local/share/mise。
# Tauri/Android 产物不在本地构建。
FROM ubuntu:24.04

LABEL org.opencontainers.image.source="https://github.com/bookandmusic/env-build"
LABEL org.opencontainers.image.description="Ubuntu 24.04 development environment: mise + SSH, runtimes declared per project"

# 构建时镜像内不处理代理：CI 直连；需要代理时由用户在容器内配置
# （代理变量写 ~/.zshrc.local，镜像不自动注入）

ENV DEBIAN_FRONTEND=noninteractive \
    TZ=Asia/Shanghai

SHELL ["/bin/bash", "-c"]

# 复制构建期资源（脚本不变则命中层缓存）
COPY --chmod=755 docker/ /tmp/docker/

# ============ 系统层 ============
# apt 依赖 → 用户 → sshd → OMZ → mise → shell 基线 → starship → 环境固化
# 不执行 mise install：运行时由项目在运行期声明（见 README）
RUN /tmp/docker/build.sh

# ============ 运行期 ============
COPY --chmod=755 docker/entrypoint.sh /usr/local/bin/entrypoint.sh
COPY --chmod=755 scripts/ /usr/local/sbin/

EXPOSE 22

HEALTHCHECK --interval=30s --timeout=3s \
    CMD ss -tln | grep -q ':22 ' || exit 1

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["/usr/sbin/sshd", "-D"]
