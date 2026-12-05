# shellcheck shell=sh
# zshenv、Bash 配置和 BASH_ENV 共享 mise shims 路径。
if [ "$HOME" = "${USER_HOME:-/home/ubuntu}" ] && [ "$(id -u)" = 1000 ]; then
    case ":$PATH:" in
        *":$HOME/.local/bin:"*) ;;
        *) PATH="$HOME/.local/bin:$PATH" ;;
    esac
    mise_shims="${MISE_DATA_DIR:-$HOME/.local/share/mise}/shims"
    case ":$PATH:" in
        *":$mise_shims:"*) ;;
        *) PATH="$mise_shims:$PATH" ;;
    esac
    unset mise_shims
    export PATH
fi
