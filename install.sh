#!/bin/sh
# Installer for github.com/iamstuba/dotfiles. On a fresh Mac:
#   /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/iamstuba/dotfiles/main/install.sh)"
# From the clone: `sh install.sh`. A rerun never pulls either checkout.
# `--dry-run` prints the steps without applying them.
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

die() { echo "install: $*" >&2; exit 1; }
if [ -z "${DOTFILES:-}" ] && [ "${0##*/}" = install.sh ] && [ -d "$(dirname "$0")/.git" ]; then
  DOTFILES=$(cd "$(dirname "$0")" && pwd)
fi
DOTFILES=${DOTFILES:-$HOME/projects/iamstuba/dotfiles}
export DOTFILES
step="installer arguments"
keepalive=
placeholder=
on_exit() {
  result=$?
  if [ -n "$keepalive" ]; then
    kill "$keepalive" 2>/dev/null || true
    wait "$keepalive" 2>/dev/null || true
  fi
  if [ -n "$placeholder" ]; then rm -f "$placeholder" || true; fi
  if [ "$result" != 0 ]; then
    printf 'install: %s failed.\n' "$step" >&2
    if [ -d "$DOTFILES/.git" ] && [ -f "$DOTFILES/install.sh" ] && [ -x "$DOTFILES/bin/setup-git" ]; then
      printf 'Retry in %s:\nsh install.sh\n' "$DOTFILES" >&2
    else
      project=${repo#https://github.com/}
      printf "Retry with:\n/bin/bash -c \"\$(curl -fsSL https://raw.githubusercontent.com/%s/main/install.sh)\"\n" "${project%.git}" >&2
    fi
  fi
  exit "$result"
}
trap on_exit EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
mise=$HOME/.local/bin/mise
repo=https://github.com/iamstuba/dotfiles.git
scratch=git@github.com:iamstuba/dotfiles-scratch.git
clt=/Library/Developer/CommandLineTools
case "$#:${1:-}" in 0:) ;; 1:--dry-run) DRY_RUN=1 ;; *) die "expected only --dry-run or no arguments" ;; esac

bold=$(printf '\033[1m')
reset=$(printf '\033[0m')
if [ -n "${NO_COLOR:-}" ] || [ ! -t 1 ]; then bold=''; reset=''; fi
say() { printf '%s==> %s%s\n' "$bold" "$*" "$reset"; }
run() { if [ "${DRY_RUN:-}" ]; then printf '+ %s\n' "$*"; else "$@"; fi; }

step="Mac selection"
say "Stay for the developer tools and Git setup."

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

step="sudo approval"
run sudo -v
if [ -z "${DRY_RUN:-}" ]; then
  (
    trap 'kill "${timer:-}" 2>/dev/null || true; exit 0' TERM
    while kill -0 "$$" 2>/dev/null; do
      sleep 60 &
      timer=$!
      wait "$timer"
      sudo -n -v 2>/dev/null || true
    done
  ) &
  keepalive=$!
fi

# The system Git shim exists even before the Command Line Tools do.
step="Xcode Command Line Tools"
if [ ! -x "$clt/usr/bin/git" ]; then
  say "Installing the $step"
  marker=/tmp/.com.apple.dt.CommandLineTools.installondemand.in-progress
  if [ "${DRY_RUN:-}" ]; then
    echo "+ touch $marker"
    label="<label from softwareupdate -l>"
  else
    if [ ! -e "$marker" ]; then
      (set -C; : >"$marker")
      placeholder=$marker
    fi
    label=$(softwareupdate -l 2>/dev/null \
      | sed -n 's/^\* Label: \(Command Line Tools.*\)$/\1/p' | sort -V | tail -n 1)
  fi
  if [ -n "$label" ]; then
    run sudo softwareupdate -i "$label"
    run sudo xcode-select --switch "$clt"
  else
    [ -t 0 ] || die "no Command Line Tools label found and no terminal to wait on"
    xcode-select --install
    printf 'Press Return when the Command Line Tools have finished installing. '
    read -r answer
  fi
  [ "${DRY_RUN:-}" ] || [ -x "$clt/usr/bin/git" ] || die "missing $clt/usr/bin/git"
  if [ -n "$placeholder" ]; then rm -f "$placeholder"; placeholder=; fi
fi

# Never reinstalled: mise.run would replace a self-updated binary with its pinned one.
step="standalone mise install"
if [ ! -x "$mise" ]; then
  if [ "${DRY_RUN:-}" ]; then
    echo "+ curl -fsSL https://mise.run | sh"
  else
    installer=$(curl -fsSL https://mise.run)
    sh -c "$installer"
    [ -x "$mise" ] || die "missing $mise"
  fi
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
  step="Homebrew install"
  url=https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh
  if [ "${DRY_RUN:-}" ]; then
    echo "+ NONINTERACTIVE=1 /bin/bash -c \"\$(curl -fsSL $url)\""
  else
    installer=$(curl -fsSL "$url")
    NONINTERACTIVE=1 /bin/bash -c "$installer"
  fi
  brew=$homebrew
fi
if [ "${DRY_RUN:-}" ]; then printf '+ (brew is %s)\n' "$brew"; fi
# Both brews install formulae under Homebrew. Bare `brew` must still use the selected one.
export PATH="${brew%/*}:$prefix/bin:$prefix/sbin:$HOME/.local/bin:$PATH"
step="gh install"
[ -x "$prefix/bin/gh" ] || run "$brew" install gh
if [ "$machine_env" = work ]; then
  step="glab install"
  [ -x "$prefix/bin/glab" ] || run "$brew" install glab
fi

# HTTPS because no key is registered yet; setup-git flips it to SSH.
step="dotfiles clone"
if [ ! -d "$DOTFILES/.git" ]; then
  run git clone "$repo" "$DOTFILES"
fi
step="bin/setup-git"
run "$DOTFILES/bin/setup-git"

# Homebrew can reset the sudo timestamp. Refresh it here and make a later
# cask password request fail through `sudo -A` instead of opening the terminal.
step="sudo approval for bootstrap"
run sudo -v
export HOMEBREW_SUDO_CHECKED=1 SUDO_ASKPASS=/usr/bin/false GIT_TERMINAL_PROMPT=0
exec </dev/null
say "Unattended phase. Approve the app dialogs when you return."

step="mise trust"
for f in mise.toml mise.work.toml mise.personal.toml config/mise/config.toml config/mise/config.work.toml config/mise/config.personal.toml; do
  run "$mise" trust "$DOTFILES/$f"
done
# Colima reads COLIMA_HOME only when the directory exists. The export must
# precede the tools phase, so the first JDK install gets the keychain's CAs,
# and must precede the VM's first start, which needs Lima's override.
if [ "$machine_env" = work ]; then
  step="certificate export"
  run mkdir -p "$HOME/.local/share/colima"
  run env COLIMA_HOME="$HOME/.local/share/colima" sh "$DOTFILES/bin/keychain-ca" export
fi
step="mise bootstrap"
run "$mise" -C "$DOTFILES" bootstrap --yes

tracker=$DOTFILES/.scratch
if [ ! -d "$tracker/.git" ]; then
  if [ -e "$tracker" ] || [ -L "$tracker" ]; then
    echo "install: $tracker is occupied. Inspect it before retrying." >&2
  elif [ -z "${DRY_RUN:-}" ] && { [ ! -L "$HOME/.ssh/config" ] || [ ! -f "$HOME/.ssh/config" ]; }; then
    echo "install: skipping .scratch without the SSH config link. Rerun sh install.sh to retry." >&2
  elif ! run env GIT_SSH_COMMAND="ssh -o BatchMode=yes" git clone "$scratch" "$tracker"; then
    echo "install: could not clone .scratch. Rerun sh install.sh to retry." >&2
  fi
fi

say "Done. Restart now, then follow \"After the restart\" in the README."
