#!/bin/sh
# Installer for github.com/iamstuba/dotfiles. On a fresh Mac:
#   /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/iamstuba/dotfiles/main/install.sh)"
# From the clone: sh install.sh. A few attended minutes, then unattended until
# "Restart now". Rerunnable: what exists is skipped, nothing is pulled.
# --dry-run prints every mutating command.
# Environment: DOTFILES, DOTFILES_WORK, GIT_NAME, GIT_EMAIL, GIT_PROFILES.
set -eu
# Bootstrap links the manifest late, and until then mise runs on its
# defaults. It reports every install and ignores the 7-day release age.
# Env outranks config, so these hold for the whole run. The age matches the
# manifest's.
export MISE_USE_VERSIONS_HOST_TRACK=false MISE_DISABLE_UPDATE_WARNING=1 MISE_MINIMUM_RELEASE_AGE=7d
# Stops aube's warm-up request to npm.jsr.io. No mise config can, and .zshenv
# says why. The installer runs under sh, which never reads .zshenv.
export AUBE_DISABLE_SPECULATIVE_TLS=1
# The brews bin/brew-packages picks from, by the same env vars, which the
# smoke test points at stubs. Either one installs under Homebrew's prefix.
workbrew=${DOTFILES_WORKBREW_BREW:-/opt/workbrew/bin/brew}
homebrew=${DOTFILES_HOMEBREW_BREW:-/opt/homebrew/bin/brew}
prefix=${homebrew%/bin/brew}
# The installer runs under sh, which never reads .zprofile, so this is the
# line that puts brew's tools on PATH. The GitHub login calls gh, and
# bootstrap's task calls bat, jq and claude, which the shared Brewfile installs.
export PATH="$prefix/bin:$prefix/sbin:$PATH"

die() { echo "install: $*" >&2; exit 1; }
case "${1:-}" in "") ;; --dry-run) DRY_RUN=1 ;; *) die "unknown argument $1" ;; esac
DOTFILES=${DOTFILES:-$HOME/projects/iamstuba/dotfiles}


# Names a Claude Code that mise x fetches on its own, so the hint works even
# when brew is what failed. Before the clone exists there is nothing to cd
# into.
on_exit() {
  status=$?
  if [ "$status" != 0 ]; then
    cd_clone=
    [ -d "$DOTFILES/.git" ] && cd_clone="cd '$DOTFILES' && "
    echo "install: failed. To debug, open a second tab and run ${cd_clone}~/.local/bin/mise x claude -- claude" >&2
  fi
  exit "$status"
}
trap on_exit EXIT

mise=$HOME/.local/bin/mise
repo=https://github.com/iamstuba/dotfiles.git
scratch=git@github.com:iamstuba/dotfiles-scratch.git
key=$HOME/.ssh/id_ed25519_github
gitlab_key=$HOME/.ssh/id_ed25519_gitlab
scopes=admin:public_key,admin:ssh_signing_key
clt=/Library/Developer/CommandLineTools

bold=$(printf '\033[1m')
reset=$(printf '\033[0m')
if [ -n "${NO_COLOR:-}" ] || [ ! -t 1 ]; then bold= reset=; fi
say() { printf '%s==> %s%s\n' "$bold" "$*" "$reset"; }
run() { if [ "${DRY_RUN:-}" ]; then printf '+ %s\n' "$*"; else "$@"; fi; }
# The overlay's [env] never reaches the installer, so glab's is set here, the
# same three as setup-git sets.
glab() {
  GLAB_CONFIG_DIR=$HOME/.config/glab-cli GLAB_SEND_TELEMETRY=0 GITLAB_HOST=gitlab.com command glab "$@"
}
ask() {
  eval "val=\${$1:-}"
  if [ -z "$val" ]; then
    [ -t 0 ] || die "$1 is unset and there is no terminal to ask"
    printf '%s: ' "$2"
    read -r val
  fi
  eval "$1=\$val"
}

say "Attended phase: a few prompts, then you can leave."

# miserc is the one answer to which Mac this is: mise loads the overlay it
# names, setup-git reads it, and so do the GitLab steps below. The work
# question, or DOTFILES_WORK, only seeds it on a Mac whose miserc sets no env.
# Settled first, so a contradiction stops before the password prompt.
case "${DOTFILES_WORK:-}" in "" | 0 | 1) ;; *) die "DOTFILES_WORK must be 1 or 0, not $DOTFILES_WORK" ;; esac
miserc=$HOME/.config/mise/miserc.toml
if grep -qs '^env *=.*"work"' "$miserc" && grep -qs '^env *=.*"personal"' "$miserc"; then
  die "$miserc names both work and personal; keep one"
elif grep -qs '^env *=.*"work"' "$miserc"; then
  machine_env=work
elif grep -qs '^env *=.*"personal"' "$miserc"; then
  machine_env=personal
elif grep -qs '^env *=' "$miserc"; then
  die "$miserc sets env to neither work nor personal; fix it by hand"
else
  machine_env=
fi
if [ -n "$machine_env" ]; then
  case "${DOTFILES_WORK:-}:$machine_env" in
    1:personal | 0:work) die "DOTFILES_WORK=$DOTFILES_WORK, but $miserc says $machine_env; fix one of them" ;;
  esac
else
  if [ -z "${DOTFILES_WORK:-}" ]; then
    [ -t 0 ] || die "DOTFILES_WORK is unset and there is no terminal to ask"
    printf 'Is this a work Mac (loads the work overlay)? [y/N] '
    read -r answer
    case "$answer" in y | Y | yes) DOTFILES_WORK=1 ;; *) DOTFILES_WORK=0 ;; esac
  fi
  # Every Mac gets exactly one env: mise.personal.toml carries what a work Mac
  # must not get, since mise cannot switch off an entry mise.toml declares.
  if [ "$DOTFILES_WORK" = 1 ]; then machine_env=work; else machine_env=personal; fi
  if [ "${DRY_RUN:-}" ]; then
    echo "+ write env = [\"$machine_env\"] to $miserc"
  else
    mkdir -p "$HOME/.config/mise"
    printf 'env = ["%s"]\n' "$machine_env" >>"$miserc"
  fi
fi

# One password covers the CLT, Homebrew's installer when no brew exists and, on
# a personal Mac, the GarageBand loops.
run sudo -v
if [ -z "${DRY_RUN:-}" ]; then
  while kill -0 "$$" 2>/dev/null; do sudo -n true 2>/dev/null || true; sleep 60; done &
fi

# Never reinstalled: mise.run would replace a self-updated binary with its pinned one.
if [ ! -x "$mise" ]; then
  if [ "${DRY_RUN:-}" ]; then echo "+ curl -fsSL https://mise.run | sh"; else curl -fsSL https://mise.run | sh; fi
fi

# bin/brew-packages's rule, since the clone that holds it doesn't exist yet.
# Under Workbrew, Homebrew's own brew refuses to run, so Workbrew's brew comes
# first. Homebrew's installer runs only when neither brew exists, and the
# password above covers its sudo.
if [ -x "$workbrew" ]; then
  brew=$workbrew
elif [ -x "$homebrew" ]; then
  brew=$homebrew
else
  # shellcheck disable=SC2016  # the eval below expands it
  installer='NONINTERACTIVE=1 /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"'
  if [ "${DRY_RUN:-}" ]; then printf '+ %s\n' "$installer"; else eval "$installer"; fi
  brew=$homebrew
fi
if [ "${DRY_RUN:-}" ]; then printf '+ (brew is %s)\n' "$brew"; fi
# The shared Brewfile lists gh too, but the GitHub login below needs it now.
[ -x "$prefix/bin/gh" ] || run "$brew" install gh

# Before the clone and the CLT exist. -p ssh keeps gh out of git's credential
# config; key upload is setup-git's job.
if [ "${DRY_RUN:-}" ]; then
  echo "+ gh auth status || gh auth login -w -p ssh --skip-ssh-key -s $scopes"
elif ! gh auth status >/dev/null 2>&1; then
  gh auth login -w -p ssh --skip-ssh-key -s "$scopes"
fi

if [ ! -f "$HOME/.gitconfig-local" ]; then
  ask GIT_NAME "Git name"
  ask GIT_EMAIL "Git email"
  if [ -z "${GIT_PROFILES+set}" ] && [ -t 0 ]; then
    printf 'Git profiles as dir=email[=github|gitlab], comma separated, or empty: '
    read -r GIT_PROFILES
  fi
fi
GIT_PROFILES=${GIT_PROFILES:-}
export GIT_NAME GIT_EMAIL GIT_PROFILES

# Work only, by miserc, so a personal Mac never logs into GitLab. A
# login on a host with credentials always asks to re-authenticate, so check first.
if [ "$machine_env" = work ]; then
  # Brewfile.work lists glab too, but the GitLab login needs it now.
  [ -x "$prefix/bin/glab" ] || run "$brew" install glab
  if [ "${DRY_RUN:-}" ]; then
    echo "+ glab config get user --host gitlab.com || glab auth login --hostname gitlab.com --web -g ssh"
  elif [ -z "$(glab config get user --host gitlab.com 2>/dev/null || true)" ]; then
    glab auth login --hostname gitlab.com --web -g ssh
  fi
fi

# Here so the passphrase prompts are early; setup-git only generates when missing.
make_key() {
  [ ! -L "$1" ] && [ ! -e "$1.pub" ] && [ ! -L "$1.pub" ] || die "repair the key pair at $1 by hand"
  run mkdir -p "$HOME/.ssh"
  run ssh-keygen -t ed25519 -C "${GIT_EMAIL:-}" -f "$1"
  run ssh-add --apple-use-keychain "$1"
}
[ -f "$key" ] || make_key "$key"
if [ "$machine_env" = work ] && [ ! -f "$gitlab_key" ]; then
  make_key "$gitlab_key"
fi

say "Unattended from here. Come back later, approve the dialogs on screen, then restart."

# The shim fools `command -v git`, so test the real file. Homebrew's
# placeholder trick makes softwareupdate list the CLT and install it blocking.
if [ ! -e "$clt/usr/bin/git" ]; then
  say "Installing the Xcode Command Line Tools"
  placeholder=/tmp/.com.apple.dt.CommandLineTools.installondemand.in-progress
  run touch "$placeholder"
  if [ "${DRY_RUN:-}" ]; then
    label="<label from softwareupdate -l>"
  else
    label=$(softwareupdate -l 2>/dev/null \
      | sed -n 's/^\* Label: \(Command Line Tools.*\)$/\1/p' | sort -V | tail -n 1 || true)
  fi
  if [ -n "$label" ]; then
    run sudo softwareupdate -i "$label"
    run sudo xcode-select --switch "$clt"
  elif [ -t 0 ]; then
    run xcode-select --install
    printf 'Press return when the Command Line Tools have finished installing. '
    read -r _
  else
    die "no Command Line Tools label found and no terminal to wait on; install them and rerun"
  fi
  run rm -f "$placeholder"
fi

# HTTPS because no key is registered yet; setup-git flips it to SSH.
if [ ! -d "$DOTFILES/.git" ]; then
  run git clone "$repo" "$DOTFILES"
fi

# Config with hooks and dotfiles needs trust. --yes because mise marks bootstrap destructive.
for f in mise.toml mise.work.toml mise.personal.toml config/mise/config.toml config/mise/config.work.toml config/mise/config.personal.toml; do
  run "$mise" trust "$DOTFILES/$f"
done
# Colima reads COLIMA_HOME only when the directory exists. The export must
# precede the tools phase, so the first JDK install gets the keychain's CAs,
# and must precede the VM's first start, which needs Lima's override.
if [ "$machine_env" = work ]; then
  run mkdir -p "$HOME/.local/share/colima"
  run env COLIMA_HOME="$HOME/.local/share/colima" sh "$DOTFILES/bin/keychain-ca" export
fi
run "$mise" -C "$DOTFILES" bootstrap --yes

run "$mise" -C "$DOTFILES" run setup-git

# After setup-git: the key is registered and GitHub's host keys are trusted.
# Owner-only, so a failure is a note. BatchMode stops ssh from asking anything.
if [ ! -d "$DOTFILES/.scratch/.git" ]; then
  if ! run env GIT_SSH_COMMAND="ssh -o BatchMode=yes" git clone "$scratch" "$DOTFILES/.scratch"; then
    echo "install: could not clone dotfiles-scratch (owner-only), continuing"
  fi
fi

say "Done. Restart now, then follow \"After the restart\" in the README."
