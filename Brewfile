# brew taps these on its own for the qualified names below. The lines name
# each tap anyway, so every third-party source is listed here.
tap "FelixKratz/formulae"
tap "nikitabobko/tap"

# Keep Vault pinned where installed. A fresh install needs approval for
# both the tap and the release.
# tap "hashicorp/tap"

brew "bash"                             # bar plugins need bash 4+
brew "eza"                              # aqua entry is Linux-only
brew "btop"                             # aqua entry is Linux-only
brew "zsh-autosuggestions"
brew "zsh-syntax-highlighting"
brew "fzf-tab"

brew "pnpm"
brew "fzf"
brew "fd"
brew "ripgrep"
brew "zoxide"
brew "bat"
brew "jq"
brew "yq"
brew "yazi"
brew "starship"
brew "glow"
brew "shellcheck"
brew "tuicr"
brew "git-delta"
brew "lazygit"
brew "gh"                               # install.sh installs it first, for the GitHub login
brew "herdr"

# Neovim and its language servers. marksman stays on mise. The npm servers
# pull in Homebrew's node, which mise's node stays ahead of on PATH.
# TypeScript, Oxlint and oxfmt are not here: each repo pins its own, and a
# global one on PATH runs instead wherever the command is typed bare.
brew "neovim"
brew "stylua"
brew "lua-language-server"
brew "vscode-langservers-extracted"
brew "yaml-language-server"
brew "bash-language-server"

# Source builds, no bottles, so these two are the slow part of a fresh Mac.
brew "FelixKratz/formulae/sketchybar"
brew "FelixKratz/formulae/borders"

cask "nikitabobko/tap/aerospace"
cask "ghostty"
cask "karabiner-elements"
cask "vorssaint"
cask "font-monaspace"
cask "font-symbols-only-nerd-font"
cask "font-sketchybar-app-font"
cask "claude-code@latest"                # plain claude-code is the stable channel, releases behind

# Homebrew builds the docker CLI from source, and mise's docker-cli takes its
# first download on trust.
brew "docker"
# mise's aws-cli unpacks a .pkg that has no checksum, and mise never checks
# its signature. A codesign check after the install would cover one
# executable, not the Python files beside it. Homebrew pins the bottle's
# sha256. The cost is a Homebrew Python, and update:apps upgrades it, not
# update:tools.
brew "awscli"
brew "glab"
# Colima runs the docker engine in a Lima VM. The user starts and stops it by
# hand, so it runs only when asked. Lima on its own is the fallback runtime.
brew "colima"
brew "lima"
# docker loads both only from ~/.docker/cli-plugins, which `mise.toml`'s
# `setup-docker` links to their opt paths.
brew "docker-compose"
brew "docker-buildx"
# On PATH, its osxkeychain helper makes docker login set credsStore and keep
# the token in the login keychain, not base64 in ~/.docker/config.json.
brew "docker-credential-helper"
brew "kubernetes-cli"
# Work repos render their charts locally with helm template. A repo's own mise
# pin wins inside it wherever mise is active.
brew "helm"
# The user and agents read test executions with it.
brew "testkube"
brew "k6"
# prost-build finds protoc on PATH, so the manifest leaves `PROTOC` unset.
brew "protobuf"
# Cursor CLI's own updater stays off because cli-config.work.json sets
# "channel": "static", so update:apps is the only thing that upgrades it. The
# cask has no auto_updates, so it needs no greedy.
cask "cursor-cli"
# brew "hashicorp/tap/vault"
