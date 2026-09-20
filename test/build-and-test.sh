#!/bin/bash
set -eo pipefail

# 本地构建测试
IMAGE_NAME="${1:-env-build:local}"

echo "=== Syntax check ==="
for f in scripts/*.sh ai-tools/ai-tools; do
    echo "Checking $f..."
    bash -n "$f"
done

echo ""
echo "=== Building image: $IMAGE_NAME ==="
docker build -t "$IMAGE_NAME" .

echo ""
echo "=== Quick smoke test ==="
CONTAINER_ID=$(docker run -d "$IMAGE_NAME")
sleep 3

# 检查 sshd 运行
docker exec "$CONTAINER_ID" ss -tln | grep -q ':22' && echo "✓ sshd running" || echo "✗ sshd not running"

# 检查 ubuntu 用户
docker exec "$CONTAINER_ID" id ubuntu && echo "✓ ubuntu user exists" || echo "✗ ubuntu user missing"

# 检查 mise
docker exec -u ubuntu "$CONTAINER_ID" bash -c '~/.local/bin/mise --version' && echo "✓ mise installed" || echo "✗ mise missing"

# 检查 rust（系统级 /opt/cargo，PATH 由镜像 ENV 提供）
docker exec -u ubuntu "$CONTAINER_ID" rustc --version && echo "✓ rust installed" || echo "✗ rust missing"

# 检查 Rust Android targets
docker exec -u ubuntu "$CONTAINER_ID" rustup target list --installed | grep -q aarch64-linux-android && echo "✓ rust android targets" || echo "✗ rust android targets missing"

# 检查 starship
docker exec "$CONTAINER_ID" /usr/local/bin/starship --version > /dev/null && echo "✓ starship installed" || echo "✗ starship missing"

# 检查 ncat
docker exec "$CONTAINER_ID" command -v ncat > /dev/null && echo "✓ ncat installed" || echo "✗ ncat missing"

# 检查 JDK
docker exec -u ubuntu "$CONTAINER_ID" bash -c '"$JAVA_HOME/bin/javac" -version' && echo "✓ jdk installed" || echo "✗ jdk missing"

# 检查 Android SDK（NDK_HOME 由镜像 ENV 提供）
docker exec -u ubuntu "$CONTAINER_ID" bash -c '[ -x "$NDK_HOME/ndk-build" ]' && echo "✓ android ndk installed" || echo "✗ android ndk missing"

docker exec -u ubuntu "$CONTAINER_ID" bash -c '[ -x "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" ]' && echo "✓ sdkmanager installed" || echo "✗ sdkmanager missing"

# 检查 Tauri CLI
docker exec -u ubuntu "$CONTAINER_ID" bash -c 'eval "$($HOME/.local/bin/mise activate bash 2>/dev/null)"; tauri --version' && echo "✓ tauri cli installed" || echo "✗ tauri cli missing"

# 检查 Tauri 系统依赖
docker exec "$CONTAINER_ID" pkg-config --exists webkit2gtk-4.1 && echo "✓ webkit2gtk-4.1 dev available" || echo "✗ webkit2gtk-4.1 dev missing"

# 检查 ai-tools 脚本
docker exec -u ubuntu "$CONTAINER_ID" bash -c 'ai-tools list' && echo "✓ ai-tools available" || echo "✗ ai-tools missing"

# 清理
docker stop "$CONTAINER_ID" > /dev/null
docker rm "$CONTAINER_ID" > /dev/null

echo ""
echo "=== Done ==="
