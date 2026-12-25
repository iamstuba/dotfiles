# Read by every zsh, interactive or not, login or not, so it holds only exports
# and PATH. Nothing here prints or assumes a tty. History and the interactive
# options live in `.zshrc`.

export XDG_CONFIG_HOME="$HOME/.config"
# Moves `.zshrc` into `config/zsh`, and makes `glow` read `~/.config` on
# macOS instead of inventing its own path.
export ZDOTDIR="$XDG_CONFIG_HOME/zsh"
# Terminal.app, used only during bootstrap, writes session files under ZDOTDIR,
# which is the repo, and its path cannot be redirected the way HISTFILE can.
export SHELL_SESSIONS_DISABLE=1

# ${(%):-%N} is the path of the file being sourced, which is the ~/.zshenv
# symlink. Resolving it and stepping up out of home/ finds the clone wherever
# it sits, so nothing here names ~/projects.
export DOTFILES="$(dirname "$(dirname "$(readlink -f "${(%):-%N}")")")"

export EDITOR='nvim'
export GIT_EDITOR='nvim'

export RIPGREP_CONFIG_PATH="$XDG_CONFIG_HOME/ripgrep/config"
# Both bat and delta read `BAT_THEME` from here, so neither needs a tracked config file.
export BAT_THEME='Catppuccin Mocha'
# aube is mise's npm installer. On every npm: install it sends a warm-up
# request to npm.jsr.io, and this stops it. aube runs inside the mise process
# and reads only that process's env, so a value in mise's [env] never reaches
# it. aube's advisory check stays on.
export AUBE_DISABLE_SPECULATIVE_TLS=1

# -U collapses duplicates, so re-sourcing this file cannot grow PATH.
typeset -aU path
# ~/.local/bin is on before anything calls mise, which installs itself there.
path=("$DOTFILES/bin" "$HOME/.local/bin" $path)
