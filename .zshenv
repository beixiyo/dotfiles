[[ -d /opt/homebrew/bin ]] && export PATH="/opt/homebrew/bin:$PATH"

typeset -U path PATH
path+=("$HOME/.local/bin")

[[ -d "$HOME/.kiri/bin" ]] && path+=("$HOME/.kiri/bin")
[[ -d "${XDG_DATA_HOME:-$HOME/.local/share}/nvim/mason/bin" ]] && path+=("${XDG_DATA_HOME:-$HOME/.local/share}/nvim/mason/bin")

export PATH
