#!/bin/zsh
# Guard: execute only within interactive Zsh
[ -n "${ZSH_VERSION:-}" ] || return 0

bindkey -e

# PATH Basics & Native Deduplication
typeset -U path PATH
path=(
    "$HOME/.local/bin"
    "$HOME/.fzf/bin"
    "$HOME/.atuin/bin"
    /usr/local/bin
    $path
)
export PATH

# Linux - GTK Renderer (Estabilidad y prevención de fugas de texturas en GTK 4.14 / Wayland)
if [[ "$OSTYPE" == linux* ]]; then
    export GSK_RENDERER=gl
fi

# MacOS - Homebrew bootstrap
if [[ "$OSTYPE" == darwin* ]]; then
    if [[ -x "/opt/homebrew/bin/brew" ]]; then
        eval "$(/opt/homebrew/bin/brew shellenv)"
    elif [[ -x "/usr/local/bin/brew" ]]; then
        eval "$(/usr/local/bin/brew shellenv)"
    fi
fi

# EDITOR (Fast in-memory command hashtable lookup)
if (( $+commands[nvim] )); then
    export EDITOR=nvim VISUAL=nvim
elif (( $+commands[code] )); then
    export EDITOR=code VISUAL=code
elif (( $+commands[vim] )); then
    export EDITOR=vim VISUAL=vim
fi

## ls colors
[[ -f ~/.lscolors.sh ]] && source ~/.lscolors.sh

## zsh history
export \
    HISTFILE="$HOME/.zsh_history" \
    HISTFILESIZE=1000000 \
    HISTSIZE=1000000 \
    SAVEHIST=1000000

setopt INC_APPEND_HISTORY \
    SHARE_HISTORY \
    EXTENDED_HISTORY \
    HIST_FIND_NO_DUPS \
    HIST_REDUCE_BLANKS \
    HIST_VERIFY

## utf8
export \
    LC_ALL=en_US.UTF-8 \
    LANG=en_US.UTF-8 \
    LANGUAGE=en_US.UTF-8

# Helper to source the first existing Zsh plugin file from candidate paths.
_anx_source_first_plugin() {
    local candidate
    for candidate in "$@"; do
        if [[ -f "$candidate" ]]; then
            # shellcheck source=/dev/null
            source "$candidate"
            return 0
        fi
    done
    return 1
}

# ==============================================================================
# 1. MOTOR DE COMPLETION (COMPINIT OPTIMIZADO)
# ==============================================================================
setopt EXTENDED_GLOB
[[ -d "${HOME}/.zsh/zsh-completions/src" ]] && fpath=("${HOME}/.zsh/zsh-completions/src" $fpath)
[[ -d "${HOME}/.zsh/completions" ]] && fpath=("${HOME}/.zsh/completions" $fpath)
[[ -d "/usr/local/share/zsh/site-functions" ]] && fpath=("/usr/local/share/zsh/site-functions" $fpath)
[[ -d "/opt/homebrew/share/zsh/site-functions" ]] && fpath=("/opt/homebrew/share/zsh/site-functions" $fpath)

autoload -Uz compinit
_anx_init_compinit() {
    local -a stale
    local dump="${ZDOTDIR:-$HOME}/.zcompdump"
    stale=( "${~dump}"(N.mh+24) )
    if [[ ! -f "$dump" ]] || (( ${#stale} > 0 )); then
        compinit -d "$dump"
    else
        compinit -C -d "$dump"
    fi
}
_anx_init_compinit
unfunction _anx_init_compinit 2>/dev/null || true

# GVM (Go Version Manager) bash completion integration in Zsh
if [[ -s "${GVM_ROOT:-$HOME/.gvm}/scripts/completion" ]]; then
    autoload -U +X bashcompinit 2>/dev/null && bashcompinit 2>/dev/null || true
    # shellcheck source=/dev/null
    source "${GVM_ROOT:-$HOME/.gvm}/scripts/completion" 2>/dev/null || true
fi

# ==============================================================================
# 2. OPCIONES ZLE Y ESTILOS NATIVOS DE ZSH
# ==============================================================================
setopt AUTO_MENU
setopt COMPLETE_IN_WORD
setopt ALWAYS_TO_END
setopt EXTENDED_GLOB
setopt GLOB_COMPLETE
setopt LIST_AMBIGUOUS
unsetopt MENU_COMPLETE

# Estilos de completion nativos
zstyle ':completion:*' menu no
zstyle ':completion:*' insert-tab false
zstyle ':completion:*:descriptions' format '[%d]'
zstyle ':completion:*' list-colors ${(s.:.)LS_COLORS}
zstyle ':completion:*' matcher-list 'm:{a-zA-Z}={A-Za-z}' 'r:|[._-]=* r:|=*' 'l:|=* r:|=*'

# Permitir navegación relativa hacia atrás con '..'
zstyle ':completion:*' special-dirs ..

# Redes
zstyle ':completion:*:(scp|rsync):*' tag-order 'hosts:-ipaddr:ip\ address hosts:-host:host files'
zstyle ':completion:*:(ssh|scp|rsync):*:hosts-host' ignored-patterns '*(.|:)*' loopback ip6-loopback localhost ip6-localhost broadcasthost
zstyle ':completion:*:(ssh|scp|rsync):*:hosts-ipaddr' ignored-patterns '^(<->.<->.<->.<->|(|::)([[:xdigit:].]##:(#c,2))##(|%*))' '127.0.0.<->' '255.255.255.255' '::1' 'fe80::*'

# ==============================================================================
# 3. FZF CORE Y GENERADORES RECURSIVOS (FD)
# ==============================================================================
if (( $+commands[fzf] )); then
    eval "$(fzf --zsh)"

    # Desacoplar fzf de Tab estándar para dar control total a fzf-tab
    bindkey '^I' expand-or-complete

    export FZF_DEFAULT_COMMAND='fd --type f --strip-cwd-prefix --hidden --follow --exclude .git'
    export FZF_CTRL_T_COMMAND="$FZF_DEFAULT_COMMAND"
    export FZF_ALT_C_COMMAND='fd --type d --strip-cwd-prefix --hidden --follow --exclude .git'

    export FZF_DEFAULT_OPTS="--height 45% --layout=reverse --border=rounded --inline-info --cycle \
        --preview 'if [ -d {} ]; then eza --tree --level=2 --color=always {} 2>/dev/null | head -200; else bat --style=numbers --color=always --line-range :300 {} 2>/dev/null || cat {}; fi' \
        --preview-window right:60%:wrap --bind 'ctrl-/:toggle-preview'"
    export FZF_CTRL_T_OPTS="--preview 'bat --style=numbers --color=always --line-range :300 {} 2>/dev/null || cat {}' --preview-window right:60%:wrap --bind 'ctrl-/:toggle-preview'"
    export FZF_ALT_C_OPTS="--preview 'eza --tree --level=2 --icons --color=always {} 2>/dev/null' --preview-window right:60%:wrap --bind 'ctrl-/:toggle-preview'"

    _fzf_compgen_path() { fd --type f --hidden --follow --exclude .git . "$1"; }
    _fzf_compgen_dir()  { fd --type d --hidden --follow --exclude .git . "$1"; }
fi

# ==============================================================================
# 4. FZF-TAB (SINCRONIZACIÓN DE COLOR TOTAL + RESPONSIVE)
# ==============================================================================
if (( $+commands[fzf] )) && _anx_source_first_plugin \
    "${HOME}/.zsh/fzf-tab/fzf-tab.plugin.zsh" \
    "/opt/homebrew/share/fzf-tab/fzf-tab.plugin.zsh" \
    "/usr/local/share/fzf-tab/fzf-tab.plugin.zsh" \
    "/usr/share/zsh/plugins/fzf-tab/fzf-tab.plugin.zsh"; then

    # Paleta canónica sincronizada adaptativa al tema activo (ANSI 16-color)
    local -a ftb_group_palette=(
        $'\033[34m'    # 1: Azul (Main porcelain)
        $'\033[33m'    # 2: Ámbar/Amarillo (Ancillary manipulator)
        $'\033[35m'    # 3: Púrpura / Magenta (Ancillary interrogator)
        $'\033[36m'    # 4: Cyan (Plumbing manipulator)
        $'\033[31m'    # 5: Rojo (Plumbing interrogator)
        $'\033[32m'    # 6: Verde (Plumbing sync)
        $'\033[1;34m'  # 7: Azul bold (Plumbing sync helper / ancillary)
        $'\033[1;35m'  # 8: Púrpura bold (Foreign / interacting)
        $'\033[1;36m'  # 9: Cyan bold
        $'\033[1;31m'  # 10: Rojo bold
    )

    # Inyectar la paleta en fzf-tab para que coloree los resultados de la izquierda
    zstyle ':fzf-tab:*' group-colors $ftb_group_palette

    # Supresión de cabeceras invasivas y prefijos artificiales
    zstyle ':fzf-tab:*' show-group none
    zstyle ':fzf-tab:*' single-group none
    zstyle ':fzf-tab:*' prefix ''
    zstyle ':fzf-tab:*' default-color ''

    # Desvincular '/' para escribir rutas relativas (../) en el buscador.
    # Para descender a una carpeta o subir a '..' sin salir del modal, usa 'Ctrl+Espacio'.
    zstyle ':fzf-tab:*' continuous-trigger 'ctrl-space'

    # Flags FZF adaptativos y delimitador rígido
    zstyle ':fzf-tab:*' fzf-flags \
        '--height=~65%' \
        '--min-height=12' \
        '--layout=reverse' \
        '--border=rounded' \
        '--ignore-case' \
        '--prompt=❯ ' \
        '--info=inline-right' \
        '--cycle' \
        '--bind=tab:down,btab:up' \
        '--preview-window=right,50%,wrap,border-left,<95(down,40%,wrap,border-top),<55(hidden),<18(hidden)' \
        '--bind=ctrl-/:toggle-preview' \
        '--delimiter= +-- +' \
        '--with-nth=1' \
        '--nth=1..'

    # Previews específicos por comando
    zstyle ':fzf-tab:complete:(kill|pkill):*' fzf-preview 'ps --pid=$word -o cmd --no-headers -w -w'
    zstyle ':fzf-tab:complete:(-command-|-parameter-|-brace-parameter-|export|unset|expand):*' fzf-preview 'echo ${(P)word}'

    # Previsualizador contextual con sincronización cromática exacta
    zstyle ':fzf-tab:complete:*:*' fzf-preview \
        'if [[ -n "$realpath" && -e "$realpath" && "$word" != -* ]]; then
            if [[ -d "$realpath" ]]; then
                eza -1 --icons=always --color=always --group-directories-first "$realpath"
            elif [[ -f "$realpath" ]]; then
                if git rev-parse --is-inside-work-tree &>/dev/null && ! git diff --quiet -- "$realpath" 2>/dev/null; then
                    git diff --color=always -- "$realpath" 2>/dev/null | head -200
                else
                    bat --style=numbers --color=always --line-range :200 "$realpath" 2>/dev/null || cat "$realpath"
                fi
            fi
         else
            local clean_desc="${desc#* -- }"
            local cat_name=""
            local cat_color="\033[1;36m"
            local g_idx="${group#__hide__}"

            # Extraer el color EXACTO que fzf-tab asignó al resultado en la izquierda
            if [[ "$g_idx" =~ ^[0-9]+$ ]]; then
                local -a palette=(
                    $"\033[34m"
                    $"\033[33m"
                    $"\033[35m"
                    $"\033[36m"
                    $"\033[31m"
                    $"\033[32m"
                    $"\033[1;34m"
                    $"\033[1;35m"
                    $"\033[1;36m"
                    $"\033[1;31m"
                )
                cat_color="${palette[(( (g_idx - 1) % 10 + 1 ))]}"
            fi

            # Resolver el nombre de la categoría del subcomando en memoria (0 forks)
            case "$word" in
                add|am|archive|bisect|branch|bundle|checkout|cherry-pick|citool|clean|clone|commit|diff|fetch|format-patch|gc|gitk|grep|gui|init|log|maintenance|merge|mv|notes|pull|push|range-diff|rebase|reset|restore|revert|rm|scalar|shortlog|show|sparse-checkout|stash|status|submodule|switch|tag|worktree)
                    cat_name="Main Porcelain" ;;
                config|fast-export|fast-import|filter-branch|mergetool|pack-refs|prune|reflog|remote|repack|replace)
                    cat_name="Ancillary Manipulator" ;;
                annotate|blame|bugreport|count-objects|diagnose|fsck|fsmonitor--daemon|help|instaweb|interpret-trailers|merge-tree|rerere|show-branch|verify-commit|verify-tag|version|whatchanged)
                    cat_name="Ancillary Interrogator" ;;
                apply|checkout-index|commit-graph|commit-tree|hash-object|index-pack|merge-file|merge-index|mktag|mktree|multi-pack-index|pack-objects|prune-packed|read-tree|symbolic-ref|unpack-objects|update-index|update-ref|write-tree)
                    cat_name="Plumbing Manipulator" ;;
                cat-file|check-attr|check-ignore|check-mailmap|check-ref-format|diff-files|diff-index|diff-tree|for-each-ref|for-each-repo|get-tar-commit-id|ls-files|ls-remote|ls-tree|merge-base|name-rev|pack-redundant|rev-list|rev-parse|show-index|show-ref|unpack-file|var|verify-pack)
                    cat_name="Plumbing Interrogator" ;;
                column|fmt-merge-msg|mailinfo|mailsplit|patch-id|stripspace)
                    cat_name="Plumbing Ancillary" ;;
                daemon|fetch-pack|http-backend|send-pack|update-server-info|http-fetch|http-push|receive-pack|shell|upload-archive|upload-pack)
                    cat_name="Plumbing Sync" ;;
                archimport|cvsexportcommit|cvsimport|cvsserver|imap-send|p4|quiltimport|request-pull|send-email|svn)
                    cat_name="Foreign / Interacting" ;;
                *)
                    if [[ -n "$group" && "$group" != *__hide__* && "$group" != \[*\] ]]; then
                        cat_name="$group"
                    fi
                    ;;
            esac

            local cat_badge=""
            if [[ -n "$cat_name" ]]; then
                cat_badge="${cat_color}[${cat_name}]\033[0m"
            fi

            if [[ -n "$clean_desc" && "$clean_desc" != "$word" ]]; then
                if [[ -n "$cat_badge" ]]; then
                    printf "\033[1;36m❯ %s\033[0m  %b\n\n\033[0;37m%s\033[0m\n" "$word" "$cat_badge" "$clean_desc"
                else
                    printf "\033[1;36m❯ %s\033[0m\n\n\033[0;37m%s\033[0m\n" "$word" "$clean_desc"
                fi
            elif [[ -n "$cat_badge" ]]; then
                printf "\033[1;36m❯ %s\033[0m  %b\n" "$word" "$cat_badge"
            fi
         fi'
fi

# ==============================================================================
# 5. ATUIN, PLUGINS WRAPPERS Y PROMPT (ORDEN FINAL ESTRICTO)
# ==============================================================================
if (( $+commands[atuin] )); then
    eval "$(atuin init zsh)"
fi

[[ -f /etc/zsh_command_not_found ]] && source /etc/zsh_command_not_found
# Subtle theme-aware autosuggestion placeholder (tracks active terminal ANSI color 8)
export ZSH_AUTOSUGGEST_HIGHLIGHT_STYLE='fg=8'
_anx_source_first_plugin \
    "${HOME}/.zsh/zsh-autosuggestions/zsh-autosuggestions.zsh" \
    "/opt/homebrew/share/zsh-autosuggestions/zsh-autosuggestions.zsh" \
    "/usr/local/share/zsh-autosuggestions/zsh-autosuggestions.zsh" \
    "/usr/share/zsh/plugins/zsh-autosuggestions/zsh-autosuggestions.zsh" \
    "/usr/share/zsh-autosuggestions/zsh-autosuggestions.zsh" || true
_anx_source_first_plugin \
    "${HOME}/.zsh/fast-syntax-highlighting/fast-syntax-highlighting.plugin.zsh" \
    "/opt/homebrew/share/zsh-fast-syntax-highlighting/fast-syntax-highlighting.plugin.zsh" \
    "/usr/local/share/zsh-fast-syntax-highlighting/fast-syntax-highlighting.plugin.zsh" \
    "/usr/share/zsh/plugins/fast-syntax-highlighting/fast-syntax-highlighting.plugin.zsh" \
    "${HOME}/.zsh/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh" \
    "/opt/homebrew/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh" \
    "/usr/local/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh" \
    "/usr/share/zsh/plugins/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh" \
    "/usr/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh" || true

# Starship Prompt (Invocación única)
(( $+commands[starship] )) && eval "$(starship init zsh)"

# Load alias
[[ -f ~/.alias ]] && source ~/.alias
[[ -f ~/.zsh_alias ]] && source ~/.zsh_alias
[[ -f ~/.zsh.alias ]] && source ~/.zsh.alias

# Toggle transparency
function transparent() {
    if [[ -f "$HOME/.config/ghostty/config" ]]; then
        local ghostty_conf="$HOME/.config/ghostty/config"
        local sed_cmd=(sed -i)
        [[ "$OSTYPE" == darwin* ]] && sed_cmd=(sed -i '')

        if grep -q "^background-opacity = 1" "$ghostty_conf"; then
            "${sed_cmd[@]}" 's/^background-opacity = .*/background-opacity = 0.97/' "$ghostty_conf"
            echo "Ghostty transparency enabled (opacity: 0.97)"
        else
            "${sed_cmd[@]}" 's/^background-opacity = .*/background-opacity = 1.0/' "$ghostty_conf"
            echo "Ghostty transparency disabled (opacity: 1.0)"
        fi
    fi
}


# Abrir archivos o carpetas visualmente en segundo plano y en silencio (Linux only; preserva /usr/bin/open en macOS)
if [[ "$OSTYPE" != darwin* ]] && (( $+commands[xdg-open] )); then
    function open() {
        (xdg-open "${1:-.}" >/dev/null 2>&1 &)
    }
fi

# Clear swap and cache
function cleanup() {
    if [[ "$OSTYPE" == linux* ]]; then
        sudo sync
        echo 3 | sudo tee /proc/sys/vm/drop_caches >/dev/null
        sudo swapoff -a
        sudo swapon -a
    elif [[ "$OSTYPE" == darwin* ]]; then
        # Swap memory and caches in macOS are managed by Darwin kernel; purge releases inactive pages
        sudo purge
    fi
}

# Reload env files
function reloadenv() {
    [[ -f /etc/environment ]] && source /etc/environment
    [[ -f ~/.base.zsh ]] && source ~/.base.zsh
    [[ -f ~/.zshrc ]] && source ~/.zshrc
}

function update-go() {
    local script_path="${REPO_ROOT:-$HOME/repos/github.com/arturonavax/env}/scripts/install_golang.sh"
    if [[ -f "$script_path" ]]; then
        bash "$script_path" "$@"
    elif command -v gvm >/dev/null 2>&1; then
        gvm update
    elif command -v anx >/dev/null 2>&1; then
        anx rebuild go
    else
        echo "No Go update provider found (scripts/install_golang.sh, gvm, or anx)" >&2
        return 1
    fi
}

function update-python() {
    if command -v pyenv >/dev/null 2>&1; then
        if command -v pyenv-update >/dev/null 2>&1; then
            pyenv update
        elif [[ -d "$(pyenv root 2>/dev/null)/.git" ]]; then
            git -C "$(pyenv root)" pull --quiet 2>/dev/null || true
        fi
    fi
    if command -v pipx >/dev/null 2>&1; then
        pipx upgrade-all
    elif command -v anx >/dev/null 2>&1; then
        anx rebuild python
    fi
}

function rebuild-tools() {
    if command -v anx >/dev/null 2>&1; then
        anx rebuild "$@"
    else
        echo "anx command not found" >&2
        return 1
    fi
}

## Safe Suspend & Power Management (macOS & Linux, Xfce/Kepler-aware)
function safe-suspend() {
    if command -v anx >/dev/null 2>&1; then
        anx sleep "$@"
    elif command -v safe-suspend >/dev/null 2>&1; then
        command safe-suspend "$@"
    else
        local script_path="${REPO_ROOT:-$HOME/repos/github.com/arturonavax/env}/scripts/safe_suspend.sh"
        if [[ -f "$script_path" ]]; then
            bash "$script_path" "$@"
        else
            echo "safe-suspend command not found" >&2
            return 1
        fi
    fi
}

# Update
function update() {
    local c_cyan="\033[38;5;75m"
    local c_green="\033[38;5;114m"
    local c_yellow="\033[38;5;221m"
    local c_magenta="\033[38;5;176m"
    local c_bold="\033[1m"
    local c_dim="\033[2m"
    local c_reset="\033[0m"

    function usage_update(){
        echo -e "${c_bold}${c_cyan}[anx::updater]${c_reset} List of update options:"
        echo -e "  ${c_bold}system${c_reset}  / ${c_yellow}s${c_reset}    - Upgrades detected OS package managers (apt/dnf/pacman/aur/zypper/flatpak/snap/brew/mas/softwareupdate)."
        echo -e "  ${c_bold}tools${c_reset}   / ${c_yellow}t${c_reset}    - Updates detected toolchains and CLI tools (anx, rustup, cargo, pnpm, npm, bun, pipx, uv, herdr, hc, gh, go, pyenv)."
        echo -e "  ${c_bold}rebuild${c_reset} / ${c_yellow}r${c_reset}    - Recompiles/reinstalls global tools with active language runtimes."
        echo -e "  ${c_bold}prune${c_reset}   / ${c_yellow}p${c_reset}    - Safely reviews and cleans orphaned packages/caches."
        echo -e "  ${c_bold}all${c_reset}     / ${c_yellow}a${c_reset}    - Runs end-to-end upgrade (anx upgrade + all detected tools + all detected OS package managers)."
        echo -e "  ${c_bold}help${c_reset}    / ${c_yellow}h${c_reset}    - Displays this helpful explanation."
    }

    local update_tools=0
    local update_system=0
    local update_rebuild=0
    local update_all=0
    local update_prune=0

    for arg in "$@"; do
        case "$arg" in
            tools | t) update_tools=1 ;;
            system | s) update_system=1 ;;
            rebuild | r) update_rebuild=1 ;;
            prune | p) update_prune=1 ;;
            all | a) update_all=1 ;;
            --rebuild) update_rebuild=1 ;;
            h | help | -h | --help)
                usage_update
                return 0
                ;;
            *)
                usage_update
                return 1
                ;;
        esac
    done

    [[ "$#" -eq 0 ]] && update_system=1

    if [[ "$update_all" -eq 1 ]]; then
        update_tools=1
        update_system=1
    fi

    # 1. End-to-end environment & repository synchronization
    if [[ "$update_all" -eq 1 ]] && command -v anx >/dev/null 2>&1; then
        echo -e "\n${c_bold}${c_cyan}── [1/3] ANX Environment & Dotfiles Synchronization ──${c_reset}"
        anx upgrade || echo -e "  ${c_yellow}!${c_reset} anx upgrade reported an error; continuing with toolchains and OS packages."
    fi

    # 2. Toolchain managers & decoupled tools
    if [[ "$update_tools" -eq 1 ]]; then
        echo -e "\n${c_bold}${c_magenta}── [2/3] Toolchain Managers & Personal Tools ──${c_reset}"

        if command -v anx >/dev/null 2>&1; then
            echo -e "  ${c_cyan}•${c_reset} Updating personal CLI tools (anx)..."
            anx tools upgrade || echo -e "  ${c_yellow}!${c_reset} anx tools upgrade skipped/failed."
        fi

        if command -v rustup >/dev/null 2>&1; then
            echo -e "  ${c_cyan}•${c_reset} Updating Rust toolchains (rustup)..."
            rustup update || echo -e "  ${c_yellow}!${c_reset} rustup update skipped/failed."
        fi

        if command -v cargo >/dev/null 2>&1 && cargo install-update --version >/dev/null 2>&1; then
            echo -e "  ${c_cyan}•${c_reset} Updating Cargo binaries (cargo-install-update)..."
            cargo install-update -a || echo -e "  ${c_yellow}!${c_reset} cargo install-update skipped/failed."
        fi

        if command -v pnpm >/dev/null 2>&1; then
            echo -e "  ${c_cyan}•${c_reset} Updating Node.js package manager (pnpm)..."
            pnpm self-update 2>/dev/null || true
            pnpm --global update --loglevel error 2>/dev/null || true
            [[ -f "$HOME/package.json" ]] && pnpm --dir "$HOME" update --loglevel error 2>/dev/null || true
        fi

        if command -v npm >/dev/null 2>&1; then
            echo -e "  ${c_cyan}•${c_reset} Updating global npm packages..."
            npm update -g || echo -e "  ${c_yellow}!${c_reset} npm update -g skipped/failed."
        fi

        if command -v bun >/dev/null 2>&1; then
            echo -e "  ${c_cyan}•${c_reset} Updating Bun..."
            bun upgrade || echo -e "  ${c_yellow}!${c_reset} bun upgrade skipped/failed."
        fi

        if command -v pipx >/dev/null 2>&1; then
            echo -e "  ${c_cyan}•${c_reset} Updating Python CLI applications (pipx)..."
            pipx upgrade-all || echo -e "  ${c_yellow}!${c_reset} pipx upgrade-all skipped/failed."
        fi

        if command -v uv >/dev/null 2>&1; then
            echo -e "  ${c_cyan}•${c_reset} Updating uv & uv tools..."
            uv self update 2>/dev/null || true
            uv tool upgrade --all || echo -e "  ${c_yellow}!${c_reset} uv tool upgrade skipped/failed."
        fi

        if command -v herdr >/dev/null 2>&1; then
            echo -e "  ${c_cyan}•${c_reset} Updating Herdr TUI (herdr)..."
            herdr update || echo -e "  ${c_yellow}!${c_reset} herdr update skipped/failed."
        fi

        if command -v hc >/dev/null 2>&1; then
            echo -e "  ${c_cyan}•${c_reset} Updating Herdr Core (hc)..."
            hc update || echo -e "  ${c_yellow}!${c_reset} hc update skipped/failed."
        fi

        if command -v gh >/dev/null 2>&1; then
            echo -e "  ${c_cyan}•${c_reset} Updating GitHub CLI extensions (gh)..."
            gh extension upgrade --all 2>/dev/null || true
        fi

        update-go || true
        update-python || true
    fi

    # 3. Operating System package managers
    if [[ "$update_system" -eq 1 ]]; then
        echo -e "\n${c_bold}${c_green}── [3/3] Operating System Package Managers ──${c_reset}"

        if [[ "$OSTYPE" == linux* ]]; then
            if (( $+commands[apt] )); then
                echo -e "  ${c_cyan}•${c_reset} Updating APT packages..."
                if systemctl is-enabled packagekit.service 2>/dev/null | grep -q "masked"; then
                    sudo systemctl unmask packagekit.service 2>/dev/null || true
                fi
                sudo apt update && sudo apt upgrade -y && sudo apt autoclean -y 2>/dev/null || true
            fi

            if (( $+commands[dnf] )); then
                echo -e "  ${c_cyan}•${c_reset} Updating DNF packages..."
                sudo dnf upgrade -y || echo -e "  ${c_yellow}!${c_reset} dnf upgrade failed."
            fi

            if (( $+commands[pacman] )); then
                echo -e "  ${c_cyan}•${c_reset} Updating Pacman packages..."
                sudo pacman -Syu --noconfirm || echo -e "  ${c_yellow}!${c_reset} pacman -Syu failed."
            fi

            if (( $+commands[paru] )); then
                echo -e "  ${c_cyan}•${c_reset} Updating AUR packages (paru)..."
                paru -Sua --noconfirm || echo -e "  ${c_yellow}!${c_reset} paru update failed."
            elif (( $+commands[yay] )); then
                echo -e "  ${c_cyan}•${c_reset} Updating AUR packages (yay)..."
                yay -Sua --noconfirm || echo -e "  ${c_yellow}!${c_reset} yay update failed."
            fi

            if (( $+commands[zypper] )); then
                echo -e "  ${c_cyan}•${c_reset} Updating Zypper packages..."
                sudo zypper refresh && sudo zypper update -y || echo -e "  ${c_yellow}!${c_reset} zypper update failed."
            fi

            if (( $+commands[flatpak] )); then
                echo -e "  ${c_cyan}•${c_reset} Updating Flatpak packages..."
                flatpak update -y || echo -e "  ${c_yellow}!${c_reset} flatpak update failed."
            fi

            if (( $+commands[snap] )); then
                echo -e "  ${c_cyan}•${c_reset} Refreshing Snap packages..."
                sudo snap refresh || echo -e "  ${c_yellow}!${c_reset} snap refresh failed."
            fi

            if (( $+commands[brew] )); then
                echo -e "  ${c_cyan}•${c_reset} Updating Linuxbrew packages..."
                brew update && brew upgrade && brew cleanup || echo -e "  ${c_yellow}!${c_reset} brew update failed."
            fi

        elif [[ "$OSTYPE" == darwin* ]]; then
            if (( $+commands[brew] )); then
                echo -e "  ${c_cyan}•${c_reset} Updating Homebrew packages..."
                brew update && brew upgrade && brew cleanup
            fi
            if (( $+commands[mas] )); then
                echo -e "  ${c_cyan}•${c_reset} Updating Mac App Store apps (mas)..."
                mas upgrade || true
            fi
            echo -e "  ${c_cyan}•${c_reset} Checking macOS software updates..."
            sudo softwareupdate -i -a
        fi
    fi

    # 4. Optional Tool Recompilation (only when explicitly requested)
    if [[ "$update_rebuild" -eq 1 ]]; then
        echo -e "\n${c_bold}${c_yellow}── Rebuilding Developer Tools Across Active Runtimes ──${c_reset}"
        rebuild-tools
    fi

    # 5. Optional Prune / Cleanup
    if [[ "$update_prune" -eq 1 ]]; then
        echo -e "\n${c_bold}${c_yellow}── Pruning Orphaned Packages & Caches ──${c_reset}"
        if command -v anx >/dev/null 2>&1; then
            anx prune
        elif (( $+commands[apt] )); then
            sudo apt autoremove
        fi
    fi

    echo -e "\n${c_bold}${c_green}✓ Update completed successfully.${c_reset}\n"
}
# Load theme mode and adaptive CLI color hints
[[ -f ~/.theme_mode ]] && export THEME_MODE=$(cat ~/.theme_mode)
export BAT_THEME="ansi"
if [[ "${THEME_MODE:-dark}" == "light" ]]; then
    export COLORFGBG="0;15"
else
    export COLORFGBG="15;0"
fi

# Linux desktop theme helpers (XFCE xsettings/xfwm4/panel + GNOME/GTK gsettings + GTK3/4 ini)
function _anx_pick_theme() {
    local subdir="$1"
    shift
    local cand dir
    for cand in "$@"; do
        for dir in "$HOME/.themes" "$HOME/.local/share/themes" "/usr/share/themes"; do
            if [[ -d "$dir/$cand/$subdir" ]]; then
                print -r -- "$cand"
                return 0
            fi
        done
    done
    print -r -- "$1"
}

function _anx_pick_icon_theme() {
    local cand dir
    for cand in "$@"; do
        for dir in "$HOME/.icons" "$HOME/.local/share/icons" "/usr/share/icons"; do
            if [[ -d "$dir/$cand" ]]; then
                print -r -- "$cand"
                return 0
            fi
        done
    done
    print -r -- "$1"
}

function _anx_update_gtk_ini() {
    local ini_file="$1"
    local theme_name="$2"
    local prefer_dark="$3"
    local dir="${ini_file:h}"
    [[ -d "$dir" ]] || mkdir -p "$dir" 2>/dev/null || return 0
    if [[ ! -f "$ini_file" ]]; then
        printf '[Settings]\ngtk-theme-name=%s\ngtk-application-prefer-dark-theme=%s\n' "$theme_name" "$prefer_dark" > "$ini_file"
        return 0
    fi
    local tmp_file="${ini_file}.tmp.$$"
    awk -v theme="$theme_name" -v dark="$prefer_dark" '
        BEGIN { has_settings=0; saw_theme=0; saw_dark=0 }
        /^\[Settings\]/ { has_settings=1 }
        /^gtk-theme-name=/ { $0="gtk-theme-name=" theme; saw_theme=1 }
        /^gtk-application-prefer-dark-theme=/ { $0="gtk-application-prefer-dark-theme=" dark; saw_dark=1 }
        { print }
        END {
            if (!has_settings) print "[Settings]"
            if (!saw_theme) print "gtk-theme-name=" theme
            if (!saw_dark) print "gtk-application-prefer-dark-theme=" dark
        }
    ' "$ini_file" > "$tmp_file" && mv -f "$tmp_file" "$ini_file" || rm -f "$tmp_file" 2>/dev/null
}

function _anx_apply_linux_theme() {
    local mode="$1"
    local gtk_theme wm_theme icon_theme color_scheme prefer_dark_bool prefer_dark_int

    if [[ "$mode" == "light" ]]; then
        gtk_theme="$(_anx_pick_theme "gtk-3.0" "Yaru-red" "Yaru" "Greybird" "Adwaita")"
        wm_theme="$(_anx_pick_theme "xfwm4" "Yaru" "Greybird" "Default")"
        icon_theme="$(_anx_pick_icon_theme "Tela-circle-light" "Tela-circle" "Yaru-red" "Yaru" "Adwaita")"
        color_scheme="prefer-light"
        prefer_dark_bool="false"
        prefer_dark_int="0"
    else
        gtk_theme="$(_anx_pick_theme "gtk-3.0" "Yaru-red-dark" "Yaru-dark" "Orchis-Dark" "Greybird-dark" "Adwaita-dark")"
        wm_theme="$(_anx_pick_theme "xfwm4" "Yaru-dark" "Orchis-Dark" "Greybird-dark" "Default")"
        icon_theme="$(_anx_pick_icon_theme "Tela-circle-dark" "Yaru-red-dark" "Yaru-dark" "Adwaita")"
        color_scheme="prefer-dark"
        prefer_dark_bool="true"
        prefer_dark_int="1"
    fi

    if (( $+commands[gsettings] )); then
        gsettings set org.gnome.desktop.interface color-scheme "$color_scheme" 2>/dev/null || true
        gsettings set org.gnome.desktop.interface gtk-theme "$gtk_theme" 2>/dev/null || true
        gsettings set org.gnome.desktop.interface icon-theme "$icon_theme" 2>/dev/null || true
    fi

    if (( $+commands[xfconf-query] )); then
        xfconf-query -c xsettings -p /Net/ThemeName -n -t string -s "$gtk_theme" 2>/dev/null || true
        xfconf-query -c xsettings -p /Net/IconThemeName -n -t string -s "$icon_theme" 2>/dev/null || true
        xfconf-query -c xsettings -p /Gtk/PreferDark -n -t bool -s "$prefer_dark_bool" 2>/dev/null || true
        xfconf-query -c xfwm4 -p /general/theme -n -t string -s "$wm_theme" 2>/dev/null || true
        xfconf-query -c xfce4-panel -p /panels/dark-mode -n -t bool -s "$prefer_dark_bool" 2>/dev/null || true
    fi

    _anx_update_gtk_ini "$HOME/.config/gtk-3.0/settings.ini" "$gtk_theme" "$prefer_dark_int"
    _anx_update_gtk_ini "$HOME/.config/gtk-4.0/settings.ini" "$gtk_theme" "$prefer_dark_int"
}

# Light theme mode
function lighttheme() {
    if [[ "$OSTYPE" == linux* ]]; then
        _anx_apply_linux_theme "light"
    elif [[ "$OSTYPE" == darwin* ]]; then
        osascript -e 'tell app "System Events" to tell appearance preferences to set dark mode to false' &>/dev/null
    fi

    echo "light" > ~/.theme_mode
    export THEME_MODE=light
    export COLORFGBG="0;15"

    if [[ -f ~/.config/ghostty/auto/theme.ghostty ]]; then
        echo "theme = TokyoNight Day" > ~/.config/ghostty/auto/theme.ghostty
    fi

    if command -v herdr-app >/dev/null 2>&1; then
        herdr-app do app.theme --name tokyo-night-day >/dev/null 2>&1 || true
    fi
}


# Dark mode
function darktheme() {
    if [[ "$OSTYPE" == linux* ]]; then
        _anx_apply_linux_theme "dark"
    elif [[ "$OSTYPE" == darwin* ]]; then
        osascript -e 'tell app "System Events" to tell appearance preferences to set dark mode to true' &>/dev/null
    fi

    echo "dark" > ~/.theme_mode
    export THEME_MODE=dark
    export COLORFGBG="15;0"

    if [[ -f ~/.config/ghostty/auto/theme.ghostty ]]; then
        echo "theme = TokyoNight Night" > ~/.config/ghostty/auto/theme.ghostty
    fi

    if command -v herdr-app >/dev/null 2>&1; then
        herdr-app do app.theme --name tokyo-night >/dev/null 2>&1 || true
    fi
}


# Copy current path
function cpath() {
    pwd | tr -d '\n' | clip
}

# Flush the DNS Cache
function flushdns() {
    if [[ "$OSTYPE" == linux* ]]; then
        sudo systemd-resolve --flush-caches 2>/dev/null || sudo resolvectl flush-caches 2>/dev/null || true

    elif [[ "$OSTYPE" == darwin* ]]; then
        sudo dscacheutil -flushcache
        sudo killall -HUP mDNSResponder
        sudo killall mDNSResponderHelper
    fi
}


# Get Public IP Geolocation
function geoip() {
    local fgcolor_reset='\033[0m'
    local fgcolor_white_bold='\033[1;37m'
    local fgcolor_blue_bold='\033[1;34m'
    local fgcolor_green_bold='\033[1;32m'

    _geoip_format() {
        if (( $+commands[jq] )); then
            jq .
        elif (( $+commands[json_pp] )); then
            json_pp
        else
            cat
        fi
    }

    if [[ "$#" == 0 ]]; then
        echo "${fgcolor_white_bold}My GeoIP:${fgcolor_reset}"
        local my_ip
        my_ip="$(curl --proto '=https' --tlsv1.2 --silent https://ipinfo.io/ip)"
        curl --proto '=https' --tlsv1.2 --silent "https://ipinfo.io/${my_ip}" | _geoip_format
    else
        for arg in "$@"; do
            echo "${fgcolor_white_bold}GeoIP ${fgcolor_green_bold}$arg$fgcolor_white_bold:${fgcolor_reset}"
            curl --proto '=https' --tlsv1.2 --silent "https://ipinfo.io/${arg}" | _geoip_format
            echo "${fgcolor_blue_bold}---${fgcolor_reset}"
        done
    fi
}

# Create a new project in Go
function gonew() {
    local project_name="${1:-sandbox}"

    mkdir -p "$project_name" || return 1
    cd "$project_name" || return 1

    go mod init "$project_name"

    cat <<'EOF' > main.go
package main

import "fmt"

func main() {
	fmt.Println("Hello world!")
}
EOF
}

## zoxide
if (( $+commands[zoxide] )); then
    eval "$(zoxide init zsh)"
fi

## direnv
if (( $+commands[direnv] )); then
    eval "$(direnv hook zsh)"
fi

## GPG TTY
export GPG_TTY=$(tty 2>/dev/null || echo "")

## Notificaciones automáticas de comandos largos (> 4s) en segundo plano (Ghostty, Herdr, Xfce, tmux)
zmodload zsh/datetime 2>/dev/null || :
autoload -Uz add-zsh-hook 2>/dev/null || :

export NOTIFY_THRESHOLD=4

__is_interactive_cmd() {
    local raw_cmd="$1"
    local first_cmd="${raw_cmd%% *}"
    first_cmd="${first_cmd##*/}"

    # Desenvolver invocaciones a través de sudo, doas, env o nohup
    if [[ "$first_cmd" == "sudo" || "$first_cmd" == "doas" || "$first_cmd" == "env" || "$first_cmd" == "nohup" ]]; then
        local rest="${raw_cmd#* }"
        first_cmd="${rest%% *}"
        first_cmd="${first_cmd##*/}"
    fi

    # Editores, paginadores, visores interactivos y multiplexores
    case "$first_cmd" in
        nvim|vim|vi|nano|emacs|helix|hx|pico|joe|micro|kak) return 0 ;;
        less|more|most|bat|batcat|man|info) return 0 ;;
        top|htop|btop|glances|nvtop|gotop|iftop|iotop) return 0 ;;
        lazygit|tig|gitui) return 0 ;;
        ssh|mosh|telnet|ftp|sftp) return 0 ;;
        ranger|vifm|yazi|nnn|mc) return 0 ;;
        herdr|tmux|screen|zellij) return 0 ;;
        fzf|peco|fzy) return 0 ;;
        agy|claude|chatgpt) return 0 ;;
    esac

    # Subcomandos interactivos de git
    if [[ "$first_cmd" == "git" ]]; then
        local sub="${raw_cmd#*git }"
        sub="${sub%% *}"
        case "$sub" in
            commit|log|diff|show|rebase) return 0 ;;
        esac
    fi

    return 1
}

__notify_preexec() {
    __cmd_start=$EPOCHSECONDS
    __cmd_name="$1"
}

__notify_precmd() {
    local exit_code=$?

    if [[ -n "$__cmd_start" ]]; then
        local elapsed=$(( EPOCHSECONDS - __cmd_start ))
        local cmd="$__cmd_name"

        unset __cmd_start __cmd_name

        # Omitir editores y herramientas interactivas
        if __is_interactive_cmd "$cmd"; then
            return
        fi

        if (( elapsed >= ${NOTIFY_THRESHOLD:-4} )); then
            local should_notify=0
            local is_focused=1

            # 1. Comprobar foco del pane en Herdr si se está dentro de herdr
            if [[ -n "$HERDR_PANE_ID" ]] && command -v herdr &>/dev/null; then
                if ! herdr pane get "$HERDR_PANE_ID" 2>/dev/null | grep -q '"focused":true'; then
                    is_focused=0
                fi
            fi

            # 2. Comprobar foco del pane en Tmux si se está dentro de tmux
            if [[ -n "$TMUX" ]] && command -v tmux &>/dev/null; then
                local pane_target="${TMUX_PANE:-}"
                local tmux_focused
                if [[ -n "$pane_target" ]]; then
                    tmux_focused=$(tmux display-message -p -t "$pane_target" '#{&&:#{session_attached},#{&&:#{m:*focused*,#{client_flags}},#{&&:#{pane_active},#{window_active}}}}' 2>/dev/null)
                else
                    tmux_focused=$(tmux display-message -p '#{&&:#{session_attached},#{&&:#{m:*focused*,#{client_flags}},#{&&:#{pane_active},#{window_active}}}}' 2>/dev/null)
                fi
                [[ "$tmux_focused" != "1" ]] && is_focused=0
            fi

            # 3. Comprobar foco de ventana a nivel de escritorio X11
            if command -v xdotool &>/dev/null; then
                local active_win
                active_win=$(xdotool getactivewindow 2>/dev/null)
                if [[ -n "$active_win" ]]; then
                    if [[ -n "$WINDOWID" ]]; then
                        [[ "$active_win" != "$WINDOWID" ]] && is_focused=0
                    else
                        local active_class
                        active_class=$(xprop -id "$active_win" WM_CLASS 2>/dev/null)
                        [[ "$active_class" != *"ghostty"* && "$active_class" != *"terminal"* ]] && is_focused=0
                    fi
                fi
            fi

            # Notificar si la ventana o el panel están en segundo plano (o si se fuerza siempre)
            if [[ "${NOTIFY_UNFOCUSED_ONLY:-1}" == "0" ]] || (( ! is_focused )); then
                should_notify=1
            fi

            if (( should_notify )) && command -v notify-send &>/dev/null; then
                local title="Comando finalizado (${elapsed}s)"
                local urgency="normal"

                if (( exit_code != 0 )); then
                    title="Comando fallido (código $exit_code) (${elapsed}s)"
                    urgency="critical"
                fi

                # Truncar comandos extensos para evitar desbordes visuales
                if (( ${#cmd} > 80 )); then
                    cmd="${cmd[1,77]}..."
                fi

                notify-send -u "$urgency" -i utilities-terminal -a "Terminal" "$title" "$cmd" >/dev/null 2>&1 || true
            fi
        fi
    fi
}

add-zsh-hook preexec __notify_preexec 2>/dev/null || :
add-zsh-hook precmd __notify_precmd 2>/dev/null || :

# Force blinking block cursor (DECSCUSR 1) across Ghostty, Herdr App, and remote sessions
__cursor_blinking_block() {
    [[ -t 1 ]] && printf '\e[1 q'
}
add-zsh-hook precmd __cursor_blinking_block 2>/dev/null || :
autoload -Uz add-zle-hook-widget 2>/dev/null && add-zle-hook-widget line-init __cursor_blinking_block 2>/dev/null || :

## Compile Zsh startup files to word-code (.zwc) for ultra-fast startup
zcompile-all() {
    local file
    for file in "${ZDOTDIR:-$HOME}"/.zshrc "${ZDOTDIR:-$HOME}"/.base.zsh "${ZDOTDIR:-$HOME}"/.tools.sh "${ZDOTDIR:-$HOME}"/.alias.sh "${ZDOTDIR:-$HOME}"/.lscolors.sh "${ZDOTDIR:-$HOME}"/.zcompdump; do
        if [[ -f "$file" ]]; then
            if [[ ! -f "${file}.zwc" || "$file" -nt "${file}.zwc" ]]; then
                zcompile "$file" 2>/dev/null && echo "Compiled: ${file}.zwc"
            fi
        fi
    done
}


## Bun completions
if [[ -d "$HOME/.bun" && -s "$HOME/.bun/_bun" ]]; then
    source "$HOME/.bun/_bun"
fi
:
