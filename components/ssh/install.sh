#!/usr/bin/env bash
set -euo pipefail

COMPONENT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly COMPONENT_DIR

install -D -m 0644 "$COMPONENT_DIR/sshd_config" /etc/ssh/sshd_config.d/00-env-build.conf
install -m 0755 "$COMPONENT_DIR/entrypoint.sh" /usr/local/bin/entrypoint.sh

# SSH 从 /etc/environment 取运行期 locale，避免默认值覆盖。
sed -i '/pam_env\.so .*envfile=\/etc\/default\/locale/d' /etc/pam.d/sshd

# 删除 apt 安装 sshd 时生成的 Host Key。
rm -f /etc/ssh/ssh_host_*_key /etc/ssh/ssh_host_*_key.pub
