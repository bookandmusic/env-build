#!/usr/bin/env bash
set -euo pipefail

COMPONENT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly COMPONENT_DIR
: "${MISE_VERSION:?由 Dockerfile ARG 提供}"
: "${MISE_SHA256:?由 Dockerfile ARG 提供}"
: "${MISE_DOWNLOAD_BASE:?由 Dockerfile ARG 提供}"
: "${SKEL_DIR:?由 Dockerfile ENV 提供}"

readonly DOWNLOAD_BASE="${MISE_DOWNLOAD_BASE%/}"
readonly VERSION="v${MISE_VERSION}"
TMP_DIR="$(mktemp -d)"
readonly TMP_DIR
trap 'rm -rf "$TMP_DIR"' EXIT

curl --fail --silent --show-error --location --ipv4 --retry 4 --retry-delay 3 \
    --retry-all-errors --continue-at - --connect-timeout 15 --max-time 900 \
    --speed-limit 8192 --speed-time 120 --user-agent "mise/$MISE_VERSION" \
    -o "$TMP_DIR/mise.tar.xz" "$DOWNLOAD_BASE/$VERSION/mise-$VERSION-linux-x64.tar.xz"

printf '%s  %s\n' "$MISE_SHA256" "$TMP_DIR/mise.tar.xz" | sha256sum --check
tar -xJf "$TMP_DIR/mise.tar.xz" -C "$TMP_DIR" mise/bin/mise
install -m 0755 "$TMP_DIR/mise/bin/mise" /usr/local/bin/mise

mkdir -p "$TMP_DIR/home"
HOME="$TMP_DIR/home" MISE_DATA_DIR="$TMP_DIR/data" MISE_CACHE_DIR="$TMP_DIR/cache" mise --version

install -D -m 0644 "$COMPONENT_DIR/config.toml" /etc/mise/config.toml
install -m 0644 "$COMPONENT_DIR/env.sh" /etc/profile.d/mise.sh
install -D -m 0644 "$COMPONENT_DIR/cargo-config.toml" "$SKEL_DIR/.cargo/config.toml"
