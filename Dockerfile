# ============ 基础阶段 ============
FROM ubuntu:24.04 AS base

LABEL org.opencontainers.image.source="https://github.com/bookandmusic/env-build"
LABEL org.opencontainers.image.description="Ubuntu 24.04 development environment with Node/Python/Go/Rust/Tauri/Android toolchain"

# 构建时代理（不传则无代理，直接连接）
ARG HTTP_PROXY
ARG HTTPS_PROXY
ARG ALL_PROXY
ENV HTTP_PROXY=${HTTP_PROXY} \
    HTTPS_PROXY=${HTTPS_PROXY} \
    ALL_PROXY=${ALL_PROXY} \
    http_proxy=${HTTP_PROXY} \
    https_proxy=${HTTPS_PROXY} \
    all_proxy=${ALL_PROXY}

ENV DEBIAN_FRONTEND=noninteractive \
    TZ=Asia/Shanghai

# ---- 系统级工具链（JDK/Rust/Android，root 阶段装到 /opt，不受家目录挂卷影响）----
ARG ANDROID_CMDLINE_TOOLS=13114758
ARG ANDROID_NDK_VERSION=27.3.13750724
ARG ANDROID_API_LEVEL=36
ARG ANDROID_BUILD_TOOLS=36.0.0

ENV JAVA_HOME=/opt/jdk-17 \
    RUSTUP_HOME=/opt/rustup \
    CARGO_HOME=/opt/cargo \
    ANDROID_HOME=/opt/android-sdk \
    ANDROID_SDK_ROOT=/opt/android-sdk \
    NDK_HOME=/opt/android-sdk/ndk/${ANDROID_NDK_VERSION} \
    ANDROID_NDK_HOME=/opt/android-sdk/ndk/${ANDROID_NDK_VERSION} \
    PATH=/opt/cargo/bin:/opt/android-sdk/cmdline-tools/latest/bin:/opt/android-sdk/platform-tools:${PATH}

SHELL ["/bin/bash", "-c"]

# 复制脚本（利用层缓存：脚本不变则不重建）
COPY --chmod=755 scripts/ /tmp/scripts/

# ============ Root 阶段 ============
# 系统依赖 → 用户创建 → Rust → Android SDK → Docker CLI → 额外工具 → 服务脚本
RUN /tmp/scripts/setup.sh

# ============ User 阶段 ============
USER ubuntu
WORKDIR /home/ubuntu

# Shell 环境 → 用户级工具链（mise/tauri CLI）
RUN ["/bin/bash", "/tmp/scripts/setup.sh"]

# ============ AI 工具（只放文件，不安装） ============
COPY --chown=ubuntu:ubuntu --chmod=755 ai-tools/ai-tools /home/ubuntu/.local/bin/ai-tools
COPY --chown=ubuntu:ubuntu ai-tools/ai-tools.yaml /home/ubuntu/.config/ai-tools/ai-tools.yaml

# ============ 收尾 ============
USER root
RUN rm -rf /tmp/scripts \
    && mkdir -p /run/sshd

EXPOSE 22

HEALTHCHECK --interval=30s --timeout=3s \
    CMD ss -tln | grep -q ':22 ' || exit 1

CMD ["/usr/sbin/sshd", "-D"]
