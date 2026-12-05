# env-build 系统级 zsh 默认配置。挂载任意 Home 都会通过 /etc/zsh/zshrc 加载。
if [[ "${HOME:-}" == "${USER_HOME:-/home/ubuntu}" && "$(id -u)" == 1000 ]]; then
    export ZSH=/opt/oh-my-zsh
    ZSH_THEME=robbyrussell
    plugins=(
        git sudo z
        zsh-autosuggestions zsh-syntax-highlighting zsh-completions
        python golang starship
    )

    export STARSHIP_CONFIG=/etc/starship/starship.toml
    if [[ -z "${ENV_BUILD_OMZ_LOADED:-}" ]]; then
        source "$ZSH/oh-my-zsh.sh"
        export ENV_BUILD_OMZ_LOADED=1
    fi

    case ":$PATH:" in
        *":$HOME/.local/bin:$HOME/go/bin:"*) ;;
        *) export PATH="$HOME/.local/bin:$HOME/go/bin:$PATH" ;;
    esac

    if [[ -z "${ENV_BUILD_MISE_ACTIVATED:-}" ]] && command -v mise >/dev/null 2>&1; then
        eval "$(mise activate zsh)"
        export ENV_BUILD_MISE_ACTIVATED=1
    fi

    if [[ -f "$HOME/.zshrc.local" ]]; then
        source "$HOME/.zshrc.local"
    fi
fi
