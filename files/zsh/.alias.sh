# Default shell aliases managed by arturonavax/env.
# User-defined aliases placed below the managed block always take precedence.

# Theme & appearance toggles
alias li='lighttheme'
alias da='darktheme'
alias tt='transparent'

# Tooling & power management
alias rbt='rebuild-tools'
alias suspend-safe='safe-suspend'
alias sleep-safe='safe-suspend'

# Network & shell utilities
alias publicip='curl --proto "=https" --tlsv1.2 --silent https://ipinfo.io/ip'
alias clear="printf '\33c\e[3J'"
alias path='echo "${PATH//:/\n}" | sort'

# Search & inspection (non-destructive: never alias grep, find, cat, less)
command -v rg >/dev/null 2>&1 && alias rgh='rg --hidden'

if command -v fdfind >/dev/null 2>&1 && ! command -v fd >/dev/null 2>&1; then
    alias fd='fdfind'
fi
if command -v fd >/dev/null 2>&1 || command -v fdfind >/dev/null 2>&1; then
    alias fdh='fd --hidden'
fi

if command -v batcat >/dev/null 2>&1 && ! command -v bat >/dev/null 2>&1; then
    alias bat='batcat'
fi
if command -v bat >/dev/null 2>&1 || command -v batcat >/dev/null 2>&1; then
    alias preview='bat'
fi

command -v difft >/dev/null 2>&1 && alias dft='difft'

# Universal clipboard manager
alias cb='clip'
alias copy='clip'
alias paste='clip-paste'

# aitools suite (prefixed with ai- to avoid Git/GitHub alias conflicts)
if command -v aitools >/dev/null 2>&1; then
    alias ait='aitools'
    alias ai-commit='aitools commit'
    alias ai-commit-task='aitools commit --template task'
    alias ai-commit-repo='aitools commit --template repo'
    alias ai-commit-detailed='aitools commit --template detailed'
    alias ai-cm='aitools commit'
    alias ai-cmk='aitools commit --template task'
    alias ai-cmr='aitools commit --template repo'
    alias ai-cmd='aitools commit --template detailed'
    alias ai-pr='aitools pr'
    alias ai-pr-task='aitools pr --template task'
    alias ai-pr-repo='aitools pr --template repo'
    alias ai-pr-detailed='aitools pr --template detailed'
    alias ai-prk='aitools pr --template task'
    alias ai-prr='aitools pr --template repo'
    alias ai-prd='aitools pr --template detailed'
    alias ai-wake='aitools wake'
    alias ai-quota='aitools quota'
    alias ai-llm='aitools llm'
    alias ai-optimize='aitools optimize'
    alias ai-opt='aitools optimize'
    alias sysopt='aitools optimize'
fi

# Modern directory listing (eza with colorized ls fallback)
if command -v eza >/dev/null 2>&1; then
    alias l='eza --icons --classify=always'
    alias ll='eza --icons --classify=always -lh'
    alias la='eza --icons --classify=always -lha'
    alias lt='eza --icons --classify=always --tree'
    alias llt='eza --icons --classify=always --tree -lh'
    alias ls='eza --icons --classify=always'
else
    alias ls='ls --color=auto'
    alias ll='ls --color=auto -l'
    alias la='ls --color=auto -la'
fi

# Cursor IDE AppImage fallback
if ! command -v cursor >/dev/null 2>&1 && [[ -d "$HOME/Applications" ]]; then
    _anx_cursor_appimage=$(find "$HOME/Applications" -maxdepth 1 -name "Cursor-*.AppImage" 2>/dev/null | head -n 1)
    [[ -n "$_anx_cursor_appimage" ]] && alias cursor="$_anx_cursor_appimage --no-sandbox"
    unset _anx_cursor_appimage
fi
