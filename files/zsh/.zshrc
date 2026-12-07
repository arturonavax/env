# load base configuration
[[ -f ~/.base.zsh ]] && source ~/.base.zsh

# load tools
[[ -f ~/.tools.sh ]] && source ~/.tools.sh

# load default & custom aliases
[[ -f ~/.alias.sh ]] && source ~/.alias.sh

# load local private secrets (never tracked in git or captured by anx)
[[ -f ~/.secrets.sh ]] && source ~/.secrets.sh