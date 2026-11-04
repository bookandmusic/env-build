# ============ 开发容器镜像 ============
# 拉取 → 运行 → SSH → 直接干活。
# 三套语言运行时、JDK 25、Android SDK、Docker 客户端三件套全部内置；
# 构建工具（Gradle）由项目 wrapper 自带，镜像不管。
FROM ubuntu:24.04

LABEL org.opencontainers.image.source="https://github.com/bookandmusic/env-build"
LABEL org.opencontainers.image.description="Ubuntu 24.04 development container: node/go/python, JDK 25, Android SDK, Docker CLI, sshd"

# ---------- 版本声明：改版本只改这一段 ----------
# 语言运行时写完整版本号，构建结果可复现。
ARG NODE_VERSION=24.18.0
ARG GO_VERSION=1.25.11
ARG PYTHON_VERSION=3.13.14
ARG UV_VERSION=0.13.7
ARG PNPM_VERSION=12.14.0
# Adoptium：release tag 形如 jdk-25.0.5+8，压缩包名把 + 写成 _
ARG JDK_VERSION=25.0.5+8
# Google 的下载地址里嵌了 build 号，升级时到
# https://dl.google.com/android/repository/repository2-3.xml 搜 cmdline-tools;latest
ARG ANDROID_CMDLINE_TOOLS_BUILD=16111833
# android CLI 的包名用斜杠分隔（platforms/android-36）
ARG ANDROID_PLATFORM_VERSIONS="android-36 android-37.0"
ARG ANDROID_BUILD_TOOLS=36.0.0
# 与 CI workflow 的 SHELLCHECK_VERSION 保持一致：它同时是镜像内与 CI
# 静态检查的门槛，版本不同会出现「本地过关、CI 拦下」的假绿灯
ARG SHELLCHECK_VERSION=0.11.0

# ---------- 系统级环境变量：唯一真源 ----------
# build.sh 的 base 段把它投影到 /etc/environment（PAM 读取，SSH 会话可见）；
# 这里的 ENV 覆盖 docker exec / docker run 这类不走 PAM 的入口。
ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    TZ=Asia/Shanghai \
    JAVA_HOME=/usr/local/jdk \
    ANDROID_HOME=/usr/local/android-sdk \
    ANDROID_SDK_ROOT=/usr/local/android-sdk \
    GOROOT=/usr/local/go \
    GOPATH=/home/ubuntu/go \
    NPM_CONFIG_PREFIX=/home/ubuntu/.local

SHELL ["/bin/bash", "-c"]

# ---------- 分层构建 ----------
# 配置分两批 COPY：base 阶段需要的先拷，改动最频繁的 shell 模板放最后，
# 这样调 zshrc 只重跑 shell 层，不会连累 Android SDK 重新下载。
# 不用 COPY --chmod（BuildKit 专属），chmod 放在 RUN 里，传统构建器同样可用。
COPY scripts/build.sh /tmp/build.sh
COPY config/apt-packages.txt config/sshd_config /tmp/config/

RUN chmod 0755 /tmp/build.sh && /tmp/build.sh base
RUN /tmp/build.sh runtimes
RUN /tmp/build.sh android

COPY config/zshrc config/vimrc config/zshrc.local.example /tmp/config/
RUN /tmp/build.sh shell

RUN rm -rf /tmp/config

# ---------- 运行期 ----------
COPY scripts/entrypoint.sh /usr/local/bin/entrypoint.sh
COPY scripts/doctor.sh scripts/ai-tools.sh /usr/local/sbin/
RUN chmod 0755 /usr/local/bin/entrypoint.sh /usr/local/sbin/*.sh

EXPOSE 22

HEALTHCHECK --interval=30s --timeout=3s \
    CMD ss -tln | grep -q ':22 ' || exit 1

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["/usr/sbin/sshd", "-D"]
