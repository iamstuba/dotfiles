# dotfiles

Configuration and setup for my Macs, reproducible from a fresh install. Heavily
inspired by [nicknisi/dotfiles](https://github.com/nicknisi/dotfiles).

## Bootstrap

1. In Setup Assistant: sign in to the Apple Account, decline Apple Intelligence, choose the Finnish keyboard and nothing else, skip Siri.
2. Open Terminal and run the line below. Stay until the installer announces the unattended phase. Finish the Command Line Tools install if prompted, then follow the Git login and SSH key prompts.

   ```sh
   /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/iamstuba/dotfiles/main/install.sh)"
   ```

3. Approve the AeroSpace, Karabiner-Elements and Vorssaint dialogs when you return.
4. Restart when the installer says it finished. If a step failed, fix the reported problem and run the retry command it printed.

## After the restart

System Settings

- Menu Bar: hide the Siri icon.
- Focus: build one mode that allows only Slack notifications.
- Desktop & Dock: leave "Displays have separate Spaces" on. SketchyBar needs it.
- Never sign in to Game Center.
- Keyboard: in Keyboard Shortcuts > Input Sources, untick both shortcuts. The first takes Ctrl+Space, which accepts a zsh suggestion.
- The native menu bar is hidden under the bar. For its icons and the Wi-Fi name, press Option+Shift+Ö, then B, and hover the top edge. The same two keys bring the bar back.

Vorssaint

- In the first-run picker, skip the ready setups and tick only these features: Command Bar, Clipboard, Clean URL, Cut & paste, Quit & close protection, Smooth scrolling, Invert mouse scrolling, Disable mouse acceleration, Music app blocker, Audio device priority. Leave the rest uninstalled: AeroSpace owns windows, Karabiner owns keys, Homebrew and mise own installs (so not Vorssaint's own Homebrew, App updates or Uninstaller features), and bootstrap already sets the wallpaper and keeps Spaces in a fixed order.

AeroSpace

- To pause tiling for screen sharing, press Option+Shift+Ö then Q. Run `aerospace enable on` to resume.

Mail, on a personal Mac only

- Proton Mail Bridge: log in, turn on start at login.
- Thunderbird: add the Proton account from Bridge's settings, accept the certificate exceptions; add Gmail directly.
- Thunderbird quiet: `user_pref("mail.biff.show_alert", false);` in the profile's `user.js`. After the first alert, turn off "Badge app icon" for Thunderbird in System Settings > Notifications.

LibreWolf, on a personal Mac only

- Set it as the default browser in System Settings > Desktop & Dock. It never asks, and no script can set it without a confirmation dialog.
- Sign in to Proton Pass. Proton Pass and Refined GitHub install themselves on first launch.
- Cookies and site storage clear on every quit. History, downloads and form data stay. Allow each site you want to stay logged in to as you go. The allow list lives in the profile and is not tracked.
- Sites show UTC time and the window opens at 1600x900. That is fingerprinting resistance, on purpose.
- Netflix and Spotify do not play. DRM is off on purpose.

GitLab, on the work Mac only

- The first `git clone` from gitlab.com asks to confirm its host key. Compare it with the [SSH fingerprints GitLab publishes for gitlab.com](https://docs.gitlab.com/user/gitlab_com/#ssh-host-keys-fingerprints) before you answer yes.
- Run `glab auth configure-docker` once, so `docker` pulls from GitLab's container registry through glab. glab writes its credential helper to `~/.local/bin`.

Containers, on the work Mac only

- Run `colima start` before you need Docker and `colima stop` after. Nothing starts the VM at login, and a running VM holds up to 8 GiB of RAM.

Cursor CLI, on the work Mac only

- Run `cursor-agent login` from a terminal and pick the team in the browser. Then run `mise run setup-cursor`, which checks the privacy mode the sign-in recorded.
- Run `cursor-agent mcp list`, then `cursor-agent mcp login <server>` for each of `linear`, `grafana`, `notion` and `wiz` that it says needs sign-in. Leave Wiz's write scope unticked. A sign-in holds for one repo or worktree and its subfolders, or for one folder outside any repo, so repeat this step in each new one.
- Rerun `mise run setup-agents` from a terminal, not from an agent session.

Slack

- Preferences > Appearance > Custom theme, paste `#1a1b26,#16161e,#bb9af7,#283457`.

Extra GitHub accounts

- Register `~/.ssh/id_ed25519_github.pub` once per account, as an authentication key and as a signing key.

## Keeping it current

```sh
mise run update:all
```

Runs, in order: `update:dotfiles` (fast-forward this repo when on main), `update:tools`
(mise and every tool mise installs, a list of outdated herdr integrations, and on a
personal Mac pi's extensions), `update:apps` (every Homebrew package), `update:plugins` (Neovim), `update:unslop` (the unslop rules in the shared agent
instructions, with their diff), then every global `post-update:*` task, such as
one another repo adds in `~/.config/mise/conf.d`. Run `mise upgrade --dry-run`
and `bin/brew-packages upgrade --dry-run` first on a new Mac.

A failed task doesn't stop the ones after it. `update:all` runs them all, then
exits non-zero and names each task that failed. A failed `update:dotfiles` is
the exception and stops it at once, because `update:plugins` and
`update:unslop` write tracked files and must not write onto a stale checkout.

A tool set to `latest` stays on the version it first installed. Bootstrap and
`mise install` keep that version, even one a repo's pin installed, and only
`update:tools` moves it.

After a CA rotation, run `mise run ca:refresh` on the work Mac.
`update:tools` also runs it. It exports the System keychain's CAs and
updates every mise JDK, including project versions. If an import fails,
it still tries the other JDKs and reports the failure.

The installer and `ca:refresh` stop before updating certificates if
`$COLIMA_HOME/_lima/_config/override.yaml` is a link or differs from the
generated file. Inspect it and move it aside before retrying. Keep local
settings outside the generated file.

On the work Mac, `update:all` also runs `post-update:claude-denies`, which
fails when a connector deny in `home/.claude/settings.work.json` matches no
tool Claude Code loads, such as after a connector renames its tools. It makes
one short model call and fails too when Claude Code is offline or signed out.

On the work Mac, `update:all` also runs `post-update:cursor`. It prints a line
when `cursor-agent --version` differs from the version the last passing model
check recorded, or when no passing run is recorded, and that line never fails
the task. It then runs `bin/check-cursor`, which fails when a self-update
shadows the Homebrew cask or the privacy mode is not 1 or 2.

Run `colima restart` when the certificate export requests it, even if a
later JDK import fails. A change to the tracked Colima template reaches an existing VM only
after `colima delete` and a fresh `colima start`.

On a personal Mac, LibreWolf quits during `update:apps` and reopens after it.
The first run asks to let the terminal control LibreWolf; allow it.

`update:apps` also restarts AeroSpace when the running AeroSpace's version
differs from the installed one's. The first restart may ask to let the terminal
control AeroSpace; allow it.

What no task can do:

- Karabiner-Elements, Ghostty and Vorssaint update through their own updaters. `update:apps` skips them: it doesn't pass `--greedy`, and it sets `HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS`.
- AeroSpace may lose its Accessibility grant when an update replaces it. Re-grant it. After an update from outside `update:apps`, quit and reopen AeroSpace or run `update:apps`.

## Rerunning

Run `sh install.sh` in the clone to retry the installer. It reuses the
existing Git setup and runs bootstrap again. It retries a missing private
`.scratch` clone after bootstrap links the SSH config. A failed private
clone only prints a warning. The installer never pulls either checkout.

Run `mise bootstrap` in a prepared clone to apply the current checkout
without the installer logins. It clears both Dock pin lists and repeats
app setup. If you skipped Apple Account sign-in in Setup Assistant, sign
in and rerun bootstrap to write the Apple Intelligence setting.

Every Homebrew package this repo installs is in a Brewfile: `Brewfile` on
every Mac, plus `Brewfile.work` or `Brewfile.personal`. `bin/brew-packages` installs them from
the pre-packages hook and upgrades them from `update:apps`, through Workbrew's
brew where it exists and Homebrew's otherwise. A failed Brewfile install
stops bootstrap before links, defaults and app setup. If brew requires
consent for a package, review it before retrying. `--yes` does not grant
tap trust. SketchyBar and Borders build from source.

Git reads `~/.config/git/config` before `~/.gitconfig`. Later single values
can override the identity or signing key. Run `git config --show-origin --list`
in the affected repo before editing the local files by hand. Avoid
`git config --global`. It can write through the link into this checkout.

To add a directory profile, run `mise run setup-git` in the clone. Enter
`dir=email[=github|gitlab]` with an absolute or `~/` path. Separate profiles
with commas. The provider defaults to GitHub. Setup reuses the default in
`~/.gitconfig-local` and stops if a profile conflicts with an existing file.

`mise run check` parses the manifest and runs every script, dry or, for the installer and setup-git, for real in a temp HOME against stub forge CLIs.

## Layout

- `mise.toml`: symlink map, macOS defaults, hooks, repo-bound tasks.
- `Brewfile`: every Homebrew package for every Mac. `Brewfile.work` and `Brewfile.personal` add the packages only that kind of Mac gets. `bin/brew-packages` installs and upgrades them.
- `config/mise/config.toml`: tools, settings, update tasks. Symlinked to `~/.config/mise/`.
- `config/mise/config.work.toml`: loaded when `MISE_ENV` includes `work`. It holds java and rust, the work env and settings, the JDK CA postinstall and `ca:refresh`. glab, the container tools, kubectl, k6 and protoc are in `Brewfile.work`. Its vault lines are commented out until the HashiCorp update hold lifts.
- `config/mise/config.personal.toml`: pi and its tasks, loaded when `MISE_ENV` includes `personal`. herdr runs on both Macs, so its setup task is in `config/mise/config.toml`.
- `mise.work.toml`: the work-only links such as the Colima template, the task that merges the work Claude Code settings, `setup-docker`, which bootstrap runs to link brew's compose and buildx into `~/.docker/cli-plugins`, and `setup-cursor`, which bootstrap runs after it to merge Cursor CLI's config and check its install. `mise.personal.toml`: the dotfiles, pi's among them, the bundled app removal and the LibreWolf policies a work Mac must not get. Each links its own global overlay. The installer sets `MISE_ENV` to exactly one of `work` and `personal`.
- `config/`: mirrors `~/.config`. `home/`: mirrors `$HOME` for everything outside `~/.config`. `bin/`: scripts on PATH.
- `install.sh`, `tests/smoke.sh`, `assets/`.

Planning lives in a private repo cloned at `.scratch/`, ignored here. See
`docs/agents/` for how agents work in this repo and `CONTEXT.md` for the
vocabulary.
